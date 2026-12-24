package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.FilterOutputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

// The 网关连接 against a fake gateway: hello with the token's hash and the token only when asked,
// the identity check, the data pool (two idle, only the four services, relaying, replacing),
// reconnecting (a new control connection replaces the old one, streams in use go on), when it
// gives up; hello's host and pairing; nothing on the caller's thread (bug 1); the cable while on
// Wi-Fi (bug 3, Kevin 2026-12-23 C).
class GatewayLinkTest {
    private val identity = GatewayIdentity.generate()
    private val tls = GatewayTls(identity)
    private val closers = mutableListOf<AutoCloseable>()
    private val token = "s3cret-token-value"

    @After
    fun tearDown() = closers.reversed().forEach { runCatching { it.close() } }

    private class Env(@Volatile var tokenValue: String?) : GatewayEnv {
        override val phone = PhoneInfo("X70", "motorola X70", "0.1.0")
        @Volatile var plugged = false
        override fun token() = tokenValue
        override fun usbPlugged() = plugged
    }

    private class Recorder : LinkListener {
        val statuses = CopyOnWriteArrayList<LinkStatus>()
        val events = CopyOnWriteArrayList<JSONObject>()
        override fun status(status: LinkStatus) { statuses += status }
        override fun event(frame: JSONObject) { events += frame }
        override fun log(message: String) { println("link: $message") }
        fun last() = statuses.lastOrNull()
    }

    /** What the control connections of a fake gateway received, frame by frame. */
    private class Control {
        val frames = LinkedBlockingQueue<JSONObject>()
        val hellos = CopyOnWriteArrayList<JSONObject>()
        val connections = CopyOnWriteArrayList<FakeGateway.Conn>()
        val ended = CopyOnWriteArrayList<FakeGateway.Conn>()
        /** The phone's control connection as the gateway sees it (supersede). */
        val current = AtomicReference<FakeGateway.Conn?>(null)
    }

    /** [supersede]: a newer hello replaces the older control connection, as the real gateway does. */
    private fun gateway(control: Control, sendToken: Boolean = false, pong: Boolean = true, rejectClients: Boolean = false,
                        supersede: Boolean = false) =
        FakeGateway(rejectClients = rejectClients) { conn ->
            if (conn.alpn != ALPN_CONTROL) return@FakeGateway
            control.connections += conn
            try {
                while (true) {
                    val frame = conn.read() ?: break
                    control.frames += frame
                    when (frame.optString("op")) {
                        "hello" -> {
                            control.hellos += frame
                            if (supersede) control.current.getAndSet(conn)?.takeIf { it !== conn }?.close()
                            conn.write(JSONObject().put("id", 1).put("ok", true).put("name", "host-a").put("sendToken", sendToken))
                        }
                        "token" -> conn.write(JSONObject().put("id", frame.getInt("id")).put("ok", true))
                        "ping" -> if (pong) conn.write("""{"op":"pong"}""")
                        "link.status" -> conn.write(JSONObject().put("id", frame.getInt("id")).put("ok", true).put("pairing", false))
                    }
                }
            } catch (_: Exception) {
            } finally {
                control.ended += conn
            }
        }.also { closers += it }

    private fun link(gw: FakeGateway, recorder: Recorder, env: Env = Env(token), pinned: String = gw.id,
                     timing: LinkTiming = LinkTiming(), services: Map<String, Int> = SERVICE_PORTS,
                     routes: List<Route> = listOf(gw.route), tls: GatewayTls = this.tls): GatewayLink {
        val registered = Registered(gw.address, pinned, "host-a", 1)
        return GatewayLink(tls, registered, env, recorder, routes = routes, timing = timing, services = services)
            .also { closers += AutoCloseable { it.stop() }; it.start() }
    }

    private fun connected(recorder: Recorder) = eventually { recorder.last()?.phase == LinkPhase.CONNECTED }

    @Test
    fun helloCarriesTheTokensHashAndTheTokenGoesOnlyWhenAsked() {
        val control = Control()
        val recorder = Recorder()
        link(gateway(control, sendToken = false), recorder)
        assertTrue(connected(recorder))
        val hello = control.hellos.first()
        assertEquals(sha256Hex(token.toByteArray()), hello.getString("tokenHash"))
        assertEquals("wifi", hello.getString("via"))
        assertEquals("X70", hello.getString("name"))
        assertFalse(hello.toString().contains(token))
        Thread.sleep(300)
        assertTrue("no token op", control.frames.none { it.optString("op") == "token" })
        assertEquals(TokenState.MATCHES, recorder.last()!!.token)
        assertEquals(Via.WIFI, recorder.last()!!.via)
        assertEquals("host-a", recorder.last()!!.gatewayName)
    }

    @Test
    fun theTokenGoesWhenTheGatewayAsksForIt() {
        val control = Control()
        val recorder = Recorder()
        link(gateway(control, sendToken = true), recorder)
        assertTrue(eventually { control.frames.any { it.optString("op") == "token" } })
        assertEquals(token, control.frames.first { it.optString("op") == "token" }.getString("token"))
        assertTrue(eventually { recorder.last()?.token == TokenState.SENT })
    }

    @Test
    fun withoutATokenHelloSaysNullAndNothingIsSent() {
        val control = Control()
        val recorder = Recorder()
        link(gateway(control, sendToken = true), recorder, env = Env(null))
        assertTrue(connected(recorder))
        assertTrue(control.hellos.first().isNull("tokenHash"))
        Thread.sleep(300)
        assertTrue(control.frames.none { it.optString("op") == "token" })
        assertEquals(TokenState.NONE, recorder.last()!!.token)
    }

    @Test
    fun anotherGatewayOnTheAddressStopsTheLinkForGood() {
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control)
        link(gw, recorder, pinned = "ab".repeat(32))
        assertTrue(eventually { recorder.last()?.phase == LinkPhase.MISMATCH })
        assertEquals(Problem.Mismatch, recorder.last()!!.problem)
        Thread.sleep(2_500) // longer than the first two backoff steps
        assertEquals(LinkPhase.MISMATCH, recorder.last()!!.phase)
        assertTrue("no hello to a gateway that is not the registered one", control.hellos.isEmpty())
    }

    @Test
    fun aGatewayRefusingThePhonesCertificateIsNotRecognized() {
        val control = Control()
        val recorder = Recorder()
        link(gateway(control, rejectClients = true), recorder)
        assertTrue(eventually { recorder.last()?.phase == LinkPhase.RETRYING })
        assertEquals(Problem.NotRecognized, recorder.last()!!.problem)
    }

    @Test
    fun forgottenStopsReconnecting() {
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control)
        link(gw, recorder)
        assertTrue(connected(recorder))
        val conn = control.connections.first()
        conn.write("""{"event":"forgotten"}""")
        conn.close()
        assertTrue(eventually { recorder.last()?.phase == LinkPhase.NOT_RECOGNIZED })
        Thread.sleep(2_500)
        assertEquals(1, control.hellos.size)
    }

    @Test
    fun silenceFor45SecondsCountsAsLostAndItConnectsAgain() {
        val control = Control()
        val recorder = Recorder()
        // Scaled down: dead after 1.5 s without anything, a ping after 0.5 s idle.
        link(gateway(control, pong = false), recorder, timing = LinkTiming(pingIdleMs = 500, deadMs = 1_500, tickMs = 100))
        assertTrue(connected(recorder))
        assertTrue(eventually(4_000) { recorder.statuses.any { it.phase == LinkPhase.RETRYING && it.problem == Problem.Lost } })
        assertTrue("it pinged while idle", control.frames.any { it.optString("op") == "ping" })
        assertTrue("a second hello after the backoff", eventually(5_000) { control.hellos.size >= 2 })
        val retrying = recorder.statuses.first { it.phase == LinkPhase.RETRYING }
        assertNotNull("disconnected since", retrying.since)
    }

    @Test
    fun aRouteChangeConnectsAgainAndTheNewControlConnectionReplacesTheOld() {
        val control = Control()
        val recorder = Recorder()
        val echo = EchoService().also { closers += it }
        val gw = gateway(control)
        val link = link(gw, recorder, services = mapOf("com.rungic.calls.v1" to echo.port))
        assertTrue(connected(recorder))
        // A stream in use before the reconnect.
        val data = gw.next(ALPN_DATA)!!
        data.write("""{"open":"com.rungic.calls.v1"}""")
        assertEquals("""{"ok":true}""", LineChannel.readRaw(data.socket.inputStream, 100))
        link.routeChanged()
        assertTrue(eventually { control.hellos.size == 2 })
        val first = control.connections.first()
        assertTrue("the old control connection is closed", eventually { first in control.ended })
        assertTrue(connected(recorder))
        // The stream goes on.
        data.socket.outputStream.write("still here\n".toByteArray())
        assertEquals("still here", LineChannel.readRaw(data.socket.inputStream, 100))
        assertEquals(1, link.activeStreams)
    }

    @Test
    fun twoIdleDataConnectionsEachUsedOneReplacedAndStreamsAsksForMore() {
        val control = Control()
        val recorder = Recorder()
        val echo = EchoService().also { closers += it }
        val gw = gateway(control)
        val link = link(gw, recorder, services = mapOf("com.rungic.calls.v1" to echo.port))
        assertTrue(connected(recorder))
        assertTrue(eventually { gw.count(ALPN_DATA) == 2 })
        Thread.sleep(300)
        assertEquals(2, gw.count(ALPN_DATA))
        val data = gw.next(ALPN_DATA)!!
        assertEquals(identity.id, data.clientId)
        data.write("""{"open":"com.rungic.calls.v1"}""")
        assertEquals("""{"ok":true}""", LineChannel.readRaw(data.socket.inputStream, 100))
        data.socket.outputStream.write("hello service\n".toByteArray())
        assertEquals("hello service", LineChannel.readRaw(data.socket.inputStream, 100))
        assertTrue("the used one is replaced", eventually { gw.count(ALPN_DATA) == 3 })
        control.connections.first().write("""{"event":"streams","want":2}""")
        assertTrue(eventually { gw.count(ALPN_DATA) == 5 })
        // The service closing closes the stream on the gateway's side too.
        echo.closeAll()
        assertNull(LineChannel.readRaw(data.socket.inputStream, 100))
        assertTrue(eventually { link.activeStreams == 0 })
    }

    @Test
    fun onlyTheFourServicesAreOpenedAndAStoppedOneIsNotRunning() {
        val control = Control()
        val recorder = Recorder()
        val closed = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }
        val gw = gateway(control)
        link(gw, recorder, services = SERVICE_PORTS + ("com.rungic.calls.v1" to closed))
        assertTrue(connected(recorder))
        for (name in listOf("adbd", "com.rungic.calls.v2", "../24860", "")) {
            val data = gw.next(ALPN_DATA)!!
            data.write(JSONObject().put("open", name))
            assertEquals("""{"ok":false,"error":"unknown_service"}""", LineChannel.readRaw(data.socket.inputStream, 200))
            assertNull("closed after the refusal", LineChannel.readRaw(data.socket.inputStream, 200))
        }
        val data = gw.next(ALPN_DATA)!!
        data.write("""{"open":"com.rungic.calls.v1"}""")
        assertEquals("""{"ok":false,"error":"not_running"}""", LineChannel.readRaw(data.socket.inputStream, 200))
        assertEquals(setOf("com.rungic.calls.v1", "com.rungic.device.v1", "com.rungic.clipboard.v1", "scrcpy_72756e67"), SERVICE_PORTS.keys)
        assertEquals(listOf(24860, 24861, 24862, 24863), SERVICE_PORTS.values.toList())
    }

    @Test
    fun anIdleDataConnectionIsClosedAndDialledAgain() {
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control)
        val link = link(gw, recorder, timing = LinkTiming(dataIdleMs = 400))
        assertTrue(connected(recorder))
        val first = gw.next(ALPN_DATA)!!
        assertNull("closed by the helper once idle", LineChannel.readRaw(first.socket.inputStream, 100))
        assertTrue("dialled again", eventually { gw.count(ALPN_DATA) >= 4 })
        assertTrue(eventually { link.idleDataConnections == 2 })
    }

    @Test
    fun sixtySecondsHealthyStartsTheBackoffAgain() {
        val control = Control()
        val recorder = Recorder()
        // Each control connection is dropped by the gateway 300 ms after hello; healthy after 200 ms.
        val gw = FakeGateway { conn ->
            if (conn.alpn != ALPN_CONTROL) return@FakeGateway
            val hello = conn.read() ?: return@FakeGateway
            control.hellos += hello
            conn.write(JSONObject().put("id", 1).put("ok", true).put("name", "host-a").put("sendToken", false))
            Thread.sleep(300)
            conn.close()
        }.also { closers += it }
        link(gw, recorder, timing = LinkTiming(healthyMs = 200))
        assertTrue(eventually(10_000) { recorder.statuses.count { it.phase == LinkPhase.RETRYING } >= 3 })
        val delays = recorder.statuses.filter { it.phase == LinkPhase.RETRYING }.take(3).map { it.retryAt!! - it.since!! }
        assertTrue("every retry starts at 1 s (±20 %): $delays", delays.all { it in 700..1_300 })
    }

    @Test
    fun withoutHealthyTimeTheBackoffGrows() {
        val control = Control()
        val recorder = Recorder()
        val gw = FakeGateway { conn ->
            if (conn.alpn != ALPN_CONTROL) return@FakeGateway
            control.hellos += conn.read() ?: return@FakeGateway
            conn.close() // refused right after the handshake: never connected
        }.also { closers += it }
        link(gw, recorder)
        assertTrue(eventually(10_000) { recorder.statuses.count { it.phase == LinkPhase.RETRYING } >= 3 })
        val retries = recorder.statuses.filter { it.phase == LinkPhase.RETRYING }
        val gaps = retries.zipWithNext { a, b -> b.retryAt!! - a.retryAt!! }
        assertTrue("1 s, then 2 s, then 4 s: $gaps", gaps[0] in 1_400..3_000 && gaps[1] in 2_500..5_500)
    }

    @Test
    fun requestsGoOverTheControlConnection() {
        val control = Control()
        val recorder = Recorder()
        val link = link(gateway(control), recorder)
        assertTrue(connected(recorder))
        val answer = LinkedBlockingQueue<Any>()
        link.request("link.status") { answer += it ?: "none" }
        val got = answer.poll(5, TimeUnit.SECONDS) as JSONObject
        assertTrue(got.getBoolean("ok"))
        control.connections.first().write("""{"event":"confirm","request":1,"name":"我的 MacBook","code":"615027","grants":["sms","calls","android"]}""")
        assertTrue(eventually { recorder.events.any { it.optString("event") == "confirm" } })
    }

    @Test
    fun helloNamesTheGatewayHostAndItsPairingStartsTheEvents() {
        // The real gateway's hello since 82ddf68e: name is what it goes by in Link (since 登记 the
        // phone's own), host its host's name, pairing open or paused.
        val recorder = Recorder()
        val gw = FakeGateway { conn ->
            if (conn.alpn != ALPN_CONTROL) return@FakeGateway
            conn.read() ?: return@FakeGateway
            conn.write("""{"id":1,"ok":true,"name":"moto X70 Air Pro","host":"host-a-pc","sendToken":false,
                |"pairing":{"state":"paused","until":1766500000000}}""".trimMargin().replace("\n", ""))
            while (conn.read() != null) Unit
        }.also { closers += it }
        link(gw, recorder)
        assertTrue(connected(recorder))
        assertEquals("host-a-pc", recorder.last()!!.host)
        assertEquals("moto X70 Air Pro", recorder.last()!!.gatewayName)
        assertEquals("the pages' name for it", "host-a-pc", gatewayHostName(recorder.last()!!.host, null))
        assertTrue(eventually { recorder.events.isNotEmpty() })
        val first = recorder.events.first()
        assertEquals("pairing", first.getString("event"))
        assertTrue(first.getBoolean("hello"))
        assertEquals("paused", first.getString("state"))
        assertEquals(1766500000000L, first.getLong("until"))
        // The desk the pages read takes it as it is.
        val desk = PairingDesk { 1766400000000L }
        desk.event(first)
        assertEquals(PairingDesk.Gate.PAUSED, desk.state().gate)
    }

    @Test
    fun aHelloWithoutPairingCountsAsOpen() {
        val control = Control()
        val recorder = Recorder()
        link(gateway(control), recorder)
        assertTrue(eventually { recorder.events.any { it.optString("event") == "pairing" } })
        assertEquals("open", recorder.events.first { it.optString("event") == "pairing" }.getString("state"))
    }

    /** A plain socket whose output refuses the thread named [forbidden], as Android's main thread refuses network IO. */
    private class GuardedSocket(private val forbidden: String) : Socket() {
        override fun getOutputStream(): OutputStream {
            val out = super.getOutputStream()
            return object : FilterOutputStream(out) {
                private fun check() {
                    if (Thread.currentThread().name == forbidden) throw IllegalStateException("network IO on $forbidden")
                }
                override fun write(b: Int) { check(); out.write(b) }
                override fun write(b: ByteArray, off: Int, len: Int) { check(); out.write(b, off, len) }
                override fun flush() { check(); out.flush() }
            }
        }
    }

    /** Runs [block] on a thread called [name] and returns what it threw. */
    private fun onThread(name: String, block: () -> Unit): Throwable? {
        val thrown = AtomicReference<Throwable?>(null)
        thread(name = name) { try { block() } catch (t: Throwable) { thrown.set(t) } }.join(10_000)
        return thrown.get()
    }

    @Test
    fun requestsFromAThreadThatMayNotTouchTheNetworkStillGoOut() {
        // Bug 1 (X70 2026-12-23): 配对新设备's link.pair was written on Android's main thread, which
        // refuses network IO; it never left the phone and the page said the gateway was out of reach.
        val ui = "ui-thread-stand-in"
        val guarded = GatewayTls(identity, socket = { GuardedSocket(ui) })
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control)
        // The guard works: written straight from that thread, it throws.
        val direct = guarded.connect(gw.route, ALPN_CONTROL, gw.id)
        closers += AutoCloseable { direct.close() }
        val refused = onThread(ui) { LineChannel(direct.socket).write(JSONObject().put("op", "ping")) }
        assertTrue("the guard trips: $refused", refused is IllegalStateException)
        val link = link(gw, recorder, tls = guarded)
        assertTrue(connected(recorder))
        val answers = LinkedBlockingQueue<Any>()
        val thrown = onThread(ui) {
            link.request("link.status") { answers += it ?: "none" }
            link.networkChanged()
        }
        assertNull(thrown)
        val got = answers.poll(5, TimeUnit.SECONDS)
        assertTrue("answered: $got", got is JSONObject && got.getBoolean("ok"))
        assertNull("stop() from there too", onThread(ui) { link.stop() })
        assertTrue(eventually { recorder.last()?.phase == LinkPhase.OFF })
    }

    @Test
    fun cableRetryIsDueOnlyOnWifiWhilePluggedInEveryTenSeconds() {
        assertTrue(CableRetry.due(Via.WIFI, plugged = true, lastTry = null, now = 0))
        assertFalse(CableRetry.due(Via.WIFI, plugged = true, lastTry = 0, now = 9_999))
        assertTrue(CableRetry.due(Via.WIFI, plugged = true, lastTry = 0, now = 10_000))
        assertFalse("unplugged", CableRetry.due(Via.WIFI, plugged = false, lastTry = null, now = 0))
        assertFalse("on the cable already", CableRetry.due(Via.USB, plugged = true, lastTry = null, now = 0))
        assertFalse("not connected: the loop tries the cable first anyway", CableRetry.due(null, plugged = true, lastTry = null, now = 0))
        assertEquals(10_000L, CableRetry.EVERY_MS)
    }

    /** adb reverse's stand-in: 127.0.0.1:[port] to the gateway, only once [open]. */
    private class Reverse(val port: Int, private val target: Int) : AutoCloseable {
        @Volatile private var server: ServerSocket? = null
        private val sockets = Collections.synchronizedList(ArrayList<Socket>())
        val accepted = java.util.concurrent.atomic.AtomicInteger()

        fun open() {
            val s = ServerSocket()
            s.reuseAddress = true
            s.bind(InetSocketAddress(InetAddress.getLoopbackAddress(), port))
            server = s
            thread(isDaemon = true) {
                while (true) {
                    val a = runCatching { s.accept() }.getOrNull() ?: break
                    accepted.incrementAndGet()
                    val b = Socket(InetAddress.getLoopbackAddress(), target)
                    sockets += a
                    sockets += b
                    thread(isDaemon = true) { runCatching { a.getInputStream().copyTo(b.getOutputStream()) }; runCatching { b.shutdownOutput() } }
                    thread(isDaemon = true) { runCatching { b.getInputStream().copyTo(a.getOutputStream()) }; runCatching { a.shutdownOutput() } }
                }
            }
        }

        override fun close() {
            runCatching { server?.close() }
            synchronized(sockets) { sockets.forEach { runCatching { it.close() } } }
        }
    }

    private fun freePort() = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }

    @Test
    fun pluggedInOnWifiTheCableIsTriedAgainAndTakesOverWithoutAGap() {
        // Bug 3 (X70): plugged in first, the adb reverse only later; the link stayed on Wi-Fi.
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control, supersede = true)
        val reverse = Reverse(freePort(), gw.port).also { closers += it }
        val env = Env(token).apply { plugged = true }
        val link = link(gw, recorder, env = env, routes = listOf(Route(Via.USB, "127.0.0.1", reverse.port), gw.route),
            timing = LinkTiming(tickMs = 100, cableRetryMs = 300))
        assertTrue(connected(recorder))
        assertEquals("the cable does not answer yet", Via.WIFI, recorder.last()!!.via)
        Thread.sleep(1_000) // a few tries, refused
        assertEquals(Via.WIFI, recorder.last()!!.via)
        val upAt = recorder.statuses.indexOfFirst { it.phase == LinkPhase.CONNECTED }
        reverse.open()
        assertTrue("over to the cable", eventually { recorder.last()?.via == Via.USB })
        assertEquals(2, control.hellos.size)
        assertEquals("usb", control.hellos[1].getString("via"))
        val since = recorder.statuses.drop(upAt).map { it.phase }
        assertTrue("no 正在连 or 重试 in between: $since", since.all { it == LinkPhase.CONNECTED })
        assertTrue("the Wi-Fi control connection is gone", eventually { control.connections.first() in control.ended })
        assertTrue("data connections over the cable", eventually { link.idleDataConnections == 2 && reverse.accepted.get() >= 3 })
        // On the cable: no more tries.
        val hellos = control.hellos.size
        Thread.sleep(1_000)
        assertEquals(hellos, control.hellos.size)
        // Pulled out: connect again now, the cable's gone (refused), Wi-Fi.
        reverse.close()
        env.plugged = false
        link.usbChanged(plugged = false)
        assertTrue("back on Wi-Fi", eventually { recorder.last()?.phase == LinkPhase.CONNECTED && recorder.last()?.via == Via.WIFI })
    }

    @Test
    fun notPluggedInTheCableIsNotTried() {
        val control = Control()
        val recorder = Recorder()
        val gw = gateway(control, supersede = true)
        val reverse = Reverse(freePort(), gw.port).also { closers += it }
        val env = Env(token)
        val link = link(gw, recorder, env = env, routes = listOf(Route(Via.USB, "127.0.0.1", reverse.port), gw.route),
            timing = LinkTiming(tickMs = 100, cableRetryMs = 300))
        assertTrue(connected(recorder))
        reverse.open()
        Thread.sleep(1_200)
        assertEquals(0, reverse.accepted.get())
        assertEquals(Via.WIFI, recorder.last()!!.via)
        // The USB broadcast: plugged in now; tried at the next tick.
        env.plugged = true
        link.usbChanged(plugged = true)
        assertTrue(eventually { recorder.last()?.via == Via.USB })
    }

    /** A 本机服务 stand-in on 127.0.0.1 that echoes lines. */
    private class EchoService : AutoCloseable {
        private val server = ServerSocket(0, 10, InetAddress.getLoopbackAddress())
        private val sockets = Collections.synchronizedList(ArrayList<java.net.Socket>())
        val port: Int get() = server.localPort

        init {
            thread(isDaemon = true) {
                while (true) {
                    val s = runCatching { server.accept() }.getOrNull() ?: break
                    sockets += s
                    thread(isDaemon = true) { runCatching { s.getInputStream().copyTo(s.getOutputStream(), 1) } }
                }
            }
        }

        fun closeAll() = synchronized(sockets) { sockets.forEach { runCatching { it.close() } } }

        override fun close() {
            closeAll()
            server.close()
        }
    }
}
