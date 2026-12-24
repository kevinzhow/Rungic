package com.rungic.helper.gateway

import org.json.JSONObject
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Collections
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedTrustManager

/**
 * A TLS 1.3 server standing in for the Python gateway in the JVM tests: its own self-signed
 * identity, the ALPNs it offers, whether it takes client certificates, and one handler per
 * accepted connection (on its own thread), told the ALPN and the client certificate's id.
 */
class FakeGateway(
    alpns: List<String> = listOf(ALPN_PAIR, ALPN_CONTROL, ALPN_DATA),
    /** Turns every client certificate down (a forgotten phone). */
    rejectClients: Boolean = false,
    private val handler: FakeGateway.(Conn) -> Unit,
) : Closeable {
    class Conn(val socket: SSLSocket, val alpn: String, val clientId: String?) {
        val channel = LineChannel(socket)
        fun read(): JSONObject? = channel.read()
        fun write(frame: JSONObject) = channel.write(frame)
        fun write(json: String) = channel.write(JSONObject(json))
        fun close() = runCatching { socket.close() }
    }

    val identity = GatewayIdentity.generate()
    val id: String get() = identity.id
    private val server: SSLServerSocket
    val port: Int get() = server.localPort
    val route: Route get() = Route(Via.WIFI, "127.0.0.1", port)
    val address: GatewayAddress get() = GatewayAddress("127.0.0.1", port)
    /** Every accepted connection, in order. */
    val accepted: MutableList<Conn> = Collections.synchronizedList(ArrayList())
    val connections = LinkedBlockingQueue<Conn>()
    @Volatile private var open = true

    init {
        val store = KeyStore.getInstance("PKCS12").apply {
            load(null)
            setKeyEntry("gw", identity.privateKey, PASSWORD, arrayOf(identity.certificate))
        }
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, PASSWORD) }
        val trust = object : X509ExtendedTrustManager() {
            fun check() { if (rejectClients) throw CertificateException("not this phone") }
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = check()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check()
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val context = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, arrayOf(trust), null) }
        server = context.serverSocketFactory.createServerSocket(0, 50, InetAddress.getLoopbackAddress()) as SSLServerSocket
        server.sslParameters = server.sslParameters.apply {
            protocols = arrayOf("TLSv1.3")
            applicationProtocols = alpns.toTypedArray()
            if (rejectClients) needClientAuth = true else wantClientAuth = true
        }
        Thread({
            while (open) {
                val socket = try {
                    server.accept() as SSLSocket
                } catch (e: Exception) {
                    break
                }
                Thread({ serve(socket) }, "fake-gateway-conn").apply { isDaemon = true }.start()
            }
        }, "fake-gateway").apply { isDaemon = true }.start()
    }

    private fun serve(socket: SSLSocket) {
        try {
            socket.startHandshake()
            val clientId = try {
                sha256Hex(socket.session.peerCertificates.first().encoded)
            } catch (e: SSLPeerUnverifiedException) {
                null
            }
            val conn = Conn(socket, socket.applicationProtocol.orEmpty(), clientId)
            accepted += conn
            connections += conn
            handler(conn)
        } catch (e: Exception) {
            runCatching { socket.close() }
        }
    }

    /** The next connection with [alpn] within [ms]. */
    fun next(alpn: String, ms: Long = 5_000): Conn? {
        val until = System.currentTimeMillis() + ms
        while (true) {
            val left = until - System.currentTimeMillis()
            if (left <= 0) return null
            val conn = connections.poll(left, TimeUnit.MILLISECONDS) ?: return null
            if (conn.alpn == alpn) return conn
        }
    }

    fun count(alpn: String): Int = synchronized(accepted) { accepted.count { it.alpn == alpn } }

    override fun close() {
        open = false
        runCatching { server.close() }
        synchronized(accepted) { accepted.forEach { it.close() } }
    }

    companion object {
        private val PASSWORD = "test".toCharArray()
    }
}

/** Waits up to [ms] for [condition]. */
fun eventually(ms: Long = 5_000, condition: () -> Boolean): Boolean {
    val until = System.currentTimeMillis() + ms
    while (System.currentTimeMillis() < until) {
        if (condition()) return true
        Thread.sleep(20)
    }
    return condition()
}
