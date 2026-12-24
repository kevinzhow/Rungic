package com.rungic.helper.gateway

import java.io.IOException
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.Principal
import java.security.PrivateKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager

/** A TLS connection to the gateway over [route], with the gateway's id (SHA-256 of its certificate's DER). */
class TlsConnection(val socket: SSLSocket, val route: Route, val gatewayId: String) {
    fun close() {
        runCatching { socket.close() }
    }
}

/**
 * TLS 1.3 to a Rungic gateway (docs/129 §2, §3). 登记 (rl-phone-pair/1) takes any certificate and
 * shows no client certificate; every other connection shows the helper's certificate and takes
 * only the registered gateway's ([pinned]). The gateway's CertificateRequest names no CA, so the
 * key manager gives the helper's certificate whatever it is asked.
 *
 * One SSLContext per (certificate shown, gateway pinned), so data connections resume TLS sessions.
 * [socket] makes the plain sockets TLS runs over (tests stand in Android's refusal of network IO on
 * its main thread there).
 */
class GatewayTls(
    private val identity: GatewayIdentity,
    private val socket: () -> Socket = ::Socket,
    private val resolve: (String) -> Array<InetAddress> = { InetAddress.getAllByName(it) },
) {
    /** What the trust manager saw on this thread's handshake: to tell why it failed. */
    private class Seen {
        var gatewayId: String? = null
        var mismatch = false
    }

    private val seen = ThreadLocal<Seen>()
    private val contexts = HashMap<Pair<Boolean, String?>, SSLContext>()

    private inner class Pin(private val pinned: String?) : X509ExtendedTrustManager() {
        private fun check(chain: Array<out X509Certificate>?) {
            val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
            val id = sha256Hex(leaf.encoded)
            val record = seen.get()
            record?.gatewayId = id
            if (pinned != null && id != pinned) {
                record?.mismatch = true
                throw CertificateException("not the registered gateway")
            }
        }

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw CertificateException("client only")
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = throw CertificateException("client only")
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = throw CertificateException("client only")
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    /** The helper's certificate for every CertificateRequest, whatever issuers it names (none). */
    private inner class Mine : X509ExtendedKeyManager() {
        override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?) = arrayOf(ALIAS)
        override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?) = ALIAS
        override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, engine: SSLEngine?) = ALIAS
        override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? = null
        override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?): String? = null
        override fun getCertificateChain(alias: String?): Array<X509Certificate>? =
            if (alias == ALIAS) arrayOf(identity.certificate) else null
        override fun getPrivateKey(alias: String?): PrivateKey? = if (alias == ALIAS) identity.privateKey else null
    }

    @Synchronized
    private fun context(showCertificate: Boolean, pinned: String?): SSLContext =
        contexts.getOrPut(showCertificate to pinned) {
            SSLContext.getInstance("TLS").apply {
                init(if (showCertificate) arrayOf(Mine()) else null, arrayOf(Pin(pinned)), null)
            }
        }

    /**
     * TCP within [connectTimeoutMs] (10 s: 没回应), then TLS 1.3 offering only [alpn]. 登记 is
     * [alpn] = rl-phone-pair/1 (no certificate shown, [pinned] null); otherwise [pinned] is the
     * registered gateway's id. Throws GatewayException with the design's reason.
     */
    fun connect(route: Route, alpn: String, pinned: String?, connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
                handshakeTimeoutMs: Int = HANDSHAKE_TIMEOUT_MS): TlsConnection {
        val raw = tcp(route, connectTimeoutMs)
        val record = Seen()
        seen.set(record)
        val ssl = try {
            val ssl = context(alpn != ALPN_PAIR, pinned).socketFactory.createSocket(raw, route.host, route.port, true) as SSLSocket
            ssl.sslParameters = ssl.sslParameters.apply {
                protocols = arrayOf("TLSv1.3")
                applicationProtocols = arrayOf(alpn)
            }
            ssl.soTimeout = handshakeTimeoutMs
            ssl.startHandshake()
            ssl
        } catch (e: IOException) {
            runCatching { raw.close() }
            throw GatewayException(handshakeProblem(route, alpn, record), e)
        } finally {
            seen.remove()
        }
        try {
            if (ssl.applicationProtocol != alpn) throw GatewayException(Problem.NotPhoneGateway(route.host, route.port))
            val leaf = ssl.session.peerCertificates.firstOrNull()
                ?: throw GatewayException(Problem.NotPhoneGateway(route.host, route.port))
            val id = sha256Hex(leaf.encoded)
            if (pinned != null && id != pinned) throw GatewayException(Problem.Mismatch)
            return TlsConnection(ssl, route, id)
        } catch (e: IOException) {
            runCatching { ssl.close() }
            throw e as? GatewayException ?: GatewayException(Problem.NotPhoneGateway(route.host, route.port), e)
        }
    }

    private fun handshakeProblem(route: Route, alpn: String, record: Seen): Problem = when {
        record.mismatch -> Problem.Mismatch
        // TLS (or the ALPN) never got as far as the gateway's certificate: not a gateway for phones.
        record.gatewayId == null || alpn == ALPN_PAIR -> Problem.NotPhoneGateway(route.host, route.port)
        // The gateway's certificate was fine and it turned the helper's down.
        else -> Problem.NotRecognized
    }

    private fun tcp(route: Route, timeoutMs: Int): Socket {
        val addresses = try {
            resolve(route.host)
        } catch (e: UnknownHostException) {
            throw GatewayException(Problem.NameNotFound(route.host), e)
        } catch (e: SecurityException) {
            throw GatewayException(Problem.NameNotFound(route.host), e)
        }
        if (addresses.isEmpty()) throw GatewayException(Problem.NameNotFound(route.host))
        val until = System.currentTimeMillis() + timeoutMs
        var refused: IOException? = null
        var last: IOException? = null
        for (address in addresses) {
            val left = (until - System.currentTimeMillis()).toInt()
            if (left <= 0) break
            val plain = socket()
            try {
                plain.tcpNoDelay = true
                plain.connect(InetSocketAddress(address, route.port), left)
                return plain
            } catch (e: IOException) {
                runCatching { plain.close() }
                if (refusedConnection(e)) refused = e else last = e
            }
        }
        if (refused != null) throw GatewayException(Problem.Refused(route.host, route.port), refused)
        throw GatewayException(Problem.NoAnswer(route.host), last)
    }

    companion object {
        const val ALIAS = "rungic-helper"
        const val CONNECT_TIMEOUT_MS = 10_000
        const val HANDSHAKE_TIMEOUT_MS = 15_000

        fun refusedConnection(e: IOException): Boolean = when (e) {
            is SocketTimeoutException, is NoRouteToHostException -> false
            is ConnectException -> e.message.orEmpty().contains("refused", ignoreCase = true)
            else -> false
        }
    }
}
