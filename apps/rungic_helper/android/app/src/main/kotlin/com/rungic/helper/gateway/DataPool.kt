package com.rungic.helper.gateway

import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * The data connections (rl-phone-data/1, docs/129 §3.3): [KEEP] idle ones dialled ahead; the
 * gateway takes one with `{"open":name}`, the helper connects 127.0.0.1's port for that name (only
 * the four of SERVICE_PORTS), answers `{"ok":true}` and from then on relays raw bytes both ways;
 * either side closing closes both. Each used one is replaced, `streams` asks for more, and an idle
 * one is closed and dialled again after [idleMs].
 *
 * [dial] makes one TLS connection on the control connection's route (it throws on failure). The
 * pool dials only between [start] and [stop]; [stop] closes the idle ones, streams in use go on.
 */
class DataPool(
    private val dial: () -> TlsConnection,
    private val services: Map<String, Int> = SERVICE_PORTS,
    private val local: InetAddress = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)),
    private val idleMs: Int = IDLE_MS,
    private val localConnectMs: Int = LOCAL_CONNECT_MS,
    private val log: (String) -> Unit = {},
) {
    private val threads: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r, "rungic-gateway-data").apply { isDaemon = true }
    }
    private val lock = Any()
    private val idle = HashSet<TlsConnection>()
    private var dialling = 0
    private var running = false
    /** Dial failures in a row: the pool waits a little before the next one. */
    private var failures = 0
    private val streams = AtomicInteger()

    /** Streams relaying now. */
    val active: Int get() = streams.get()

    val idleCount: Int get() = synchronized(lock) { idle.size }

    fun start() {
        synchronized(lock) {
            running = true
            failures = 0
        }
        fill()
    }

    /** The control connection went: no more dialling, the idle ones closed; streams in use go on. */
    fun stop() {
        val closing = synchronized(lock) {
            running = false
            idle.toList().also { idle.clear() }
        }
        closing.forEach { it.close() }
    }

    fun shutdown() {
        stop()
        threads.shutdown()
    }

    /** `{"event":"streams","want":n}`: n more on top of the idle ones. */
    fun want(n: Int) {
        val count = n.coerceIn(0, MAX_WANT)
        synchronized(lock) {
            if (!running) return
            dialling += count
        }
        repeat(count) { threads.execute { dialOne() } }
    }

    /** Dials until KEEP are idle or on their way. */
    private fun fill() {
        val missing = synchronized(lock) {
            if (!running) return
            (KEEP - idle.size - dialling).coerceAtLeast(0).also { dialling += it }
        }
        repeat(missing) { threads.execute { dialOne() } }
    }

    private fun dialOne() {
        val pause = synchronized(lock) { if (failures == 0) 0L else (500L shl (failures - 1).coerceAtMost(6)) }
        if (pause > 0) Thread.sleep(pause)
        val connection = try {
            if (!synchronized(lock) { running }) null else dial()
        } catch (e: IOException) {
            log("data connection: ${(e as? GatewayException)?.problem ?: e}")
            synchronized(lock) {
                dialling--
                failures++
            }
            fill()
            return
        }
        val keep = synchronized(lock) {
            dialling--
            if (connection != null && running) {
                failures = 0
                idle += connection
                true
            } else false
        }
        if (connection == null) return
        if (!keep) {
            connection.close()
            return
        }
        waitForOpen(connection)
    }

    /** On this connection's thread: wait for `{"open":…}`, then serve it as a stream. */
    private fun waitForOpen(connection: TlsConnection) {
        val socket = connection.socket
        val since = System.currentTimeMillis()
        var timedOut = false
        val line = try {
            socket.soTimeout = idleMs
            LineChannel.readRaw(socket.inputStream, OPEN_LINE_MAX)
        } catch (e: SocketTimeoutException) {
            log("data connection idle for ${idleMs / 1000} s: dialled again")
            timedOut = true
            null
        } catch (e: IOException) {
            null
        }
        val taken = synchronized(lock) { idle.remove(connection) }
        // Not an open: the gateway turned the connection down (`not_paired`), or it closed at once.
        val opens = line != null && runCatching { JSONObject(line).has("open") }.getOrDefault(false)
        if (!opens || !taken) {
            if (taken && !timedOut && (line != null || System.currentTimeMillis() - since < QUICK_CLOSE_MS)) {
                log("data connection turned down: ${line?.take(120) ?: "closed at once"}")
                synchronized(lock) { failures++ }
            }
            connection.close()
            fill()
            return
        }
        fill() // a used one is replaced at once
        serve(connection, line!!)
    }

    private fun serve(connection: TlsConnection, line: String) {
        val socket = connection.socket
        val out = socket.outputStream
        val name = runCatching { JSONObject(line).optString("open") }.getOrNull().orEmpty()
        val port = services[name]
        if (port == null) {
            log("data connection: refused to open ${name.take(80)}")
            reply(out, false, "unknown_service")
            connection.close()
            return
        }
        val target = Socket()
        try {
            target.tcpNoDelay = true
            target.connect(InetSocketAddress(local, port), localConnectMs)
        } catch (e: IOException) {
            runCatching { target.close() }
            log("data connection: $name on $port is not running")
            reply(out, false, "not_running")
            connection.close()
            return
        }
        if (!reply(out, true, null)) {
            runCatching { target.close() }
            connection.close()
            return
        }
        runCatching { socket.soTimeout = 0 }
        streams.incrementAndGet()
        val closer = Closer(listOf(socket, target)) { streams.decrementAndGet() }
        threads.execute { pump(target.getInputStream(), out, closer) }
        pump(socket.inputStream, target.getOutputStream(), closer)
    }

    private fun reply(out: OutputStream, ok: Boolean, error: String?): Boolean = try {
        val frame = JSONObject().put("ok", ok)
        if (error != null) frame.put("error", error)
        out.write((frame.toString() + "\n").toByteArray(Charsets.UTF_8))
        out.flush()
        true
    } catch (e: IOException) {
        false
    }

    /** Closes both sockets once, when either direction ends. */
    private class Closer(private val sockets: List<Socket>, private val done: () -> Unit) {
        private var closed = false

        fun close() {
            synchronized(this) {
                if (closed) return
                closed = true
            }
            sockets.forEach { runCatching { it.close() } }
            done()
        }
    }

    private fun pump(from: InputStream, to: OutputStream, closer: Closer) {
        val buffer = ByteArray(BUFFER)
        try {
            while (true) {
                val n = from.read(buffer)
                if (n < 0) break
                to.write(buffer, 0, n)
                to.flush()
            }
        } catch (_: IOException) {
        } finally {
            closer.close()
        }
    }

    companion object {
        const val KEEP = 2
        const val IDLE_MS = 5 * 60 * 1000
        const val LOCAL_CONNECT_MS = 3_000
        private const val OPEN_LINE_MAX = 4096
        private const val QUICK_CLOSE_MS = 2_000L
        private const val MAX_WANT = 16
        private const val BUFFER = 16 * 1024
    }
}
