package com.rungic.helper.gateway

import org.json.JSONObject
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.random.Random

/** Where the 网关连接 is, for the 网关 row, 登记好了 and the notification. */
enum class LinkPhase { OFF, CONNECTING, CONNECTED, RETRYING, MISMATCH, NOT_RECOGNIZED }

/** Whether the gateway holds the 本机服务's token the helper holds (hello's sendToken). */
enum class TokenState { UNKNOWN, MATCHES, SENT, NONE }

data class LinkStatus(
    val phase: LinkPhase = LinkPhase.OFF,
    val via: Via? = null,
    /** CONNECTED: connected since; RETRYING: disconnected since (or trying since). */
    val since: Long? = null,
    val problem: Problem? = null,
    /** The name the gateway goes by in Rungic Link (hello's `name`): since 登记 the phone's own. */
    val gatewayName: String? = null,
    /** The gateway host's own name (hello's `host`, "host-a"): what the pages call the gateway. */
    val host: String? = null,
    val token: TokenState = TokenState.UNKNOWN,
    /** RETRYING: when the next try starts. */
    val retryAt: Long? = null,
)

/** What the link needs from the phone (GatewayService on Android, fakes in tests). */
interface GatewayEnv {
    val phone: PhoneInfo
    /** The 本机服务's token, if the helper has one (never logged). */
    fun token(): String?
    /** False when the system says there is no network at all. */
    fun networkAvailable(): Boolean = true
    /** Plugged by USB into a computer with USB debugging on: the cable route may be there. */
    fun usbPlugged(): Boolean = false
    fun now(): Long = System.currentTimeMillis()
}

interface LinkListener {
    fun status(status: LinkStatus)
    /**
     * Events the link does not handle itself: pairing, confirm, paired, failed, … Each new control
     * connection starts with hello's `pairing` as a `pairing` event with `"hello": true`.
     */
    fun event(frame: JSONObject) {}
    fun log(message: String) {}
}

/** 1, 2, 4, 8, 15, 30, 60 s (the cap), each with up to ±20 % jitter; [reset] after 60 s healthy. */
class Backoff(private val random: Random = Random.Default) {
    private var attempt = 0

    fun next(): Long {
        val base = STEPS_MS[attempt.coerceAtMost(STEPS_MS.size - 1)]
        attempt++
        val jittered = (base * (0.8 + 0.4 * random.nextDouble())).toLong()
        return jittered.coerceAtMost(STEPS_MS.last())
    }

    fun reset() {
        attempt = 0
    }

    companion object {
        val STEPS_MS = longArrayOf(1_000, 2_000, 4_000, 8_000, 15_000, 30_000, 60_000)
    }
}

data class LinkTiming(
    /** Ping once nothing went either way for this long. */
    val pingIdleMs: Long = 15_000,
    /** Nothing received for this long: the connection is dead. */
    val deadMs: Long = 45_000,
    /** Connected this long: the backoff starts again from 1 s. */
    val healthyMs: Long = 60_000,
    val helloTimeoutMs: Int = 15_000,
    val tickMs: Long = 1_000,
    /** No network: look again this often (a network callback wakes it sooner). */
    val noNetworkMs: Long = 60_000,
    /** After a network change while connected: the ping's answer must come within this. */
    val probeMs: Long = 5_000,
    /** An idle data connection is closed and dialled again after this. */
    val dataIdleMs: Int = DataPool.IDLE_MS,
    /** Plugged in while on Wi-Fi: the cable route is tried this often (CableRetry). */
    val cableRetryMs: Long = CableRetry.EVERY_MS,
    /** A cable connection taking over: how long the loop waits for its hello once Wi-Fi's ended. */
    val handoverWaitMs: Long = 20_000,
)

/**
 * The cable while the link runs over Wi-Fi (Kevin 2026-12-23, C): the adb reverse may appear after
 * the phone was plugged in (the X70 stayed on Wi-Fi then), so while plugged in the cable route is
 * tried again every [EVERY_MS]; once it answers, the link moves over to it. Not when unplugged.
 */
object CableRetry {
    const val EVERY_MS = 10_000L

    /** [via]: the live control connection's route, null while not connected (the loop then tries the cable first anyway). */
    fun due(via: Via?, plugged: Boolean, lastTry: Long?, now: Long, every: Long = EVERY_MS): Boolean =
        via == Via.WIFI && plugged && (lastTry == null || now - lastTry >= every)
}

/**
 * The 网关连接 (rl-phone/1, docs/129 §3.2): one control connection to the registered gateway, kept
 * up: the cable first, then the address, each time checking the gateway's certificate against the
 * registered id; hello with the token's hash, the token itself only when the gateway asks; ping
 * and pong; the data pool while connected; the link.* and phone.leave requests for the pages.
 *
 * It stops trying on its own only when the gateway's identity is not the registered one (身份对不上)
 * or the gateway said `forgotten` (不认这台手机了); otherwise it backs off and tries again. While
 * plugged in on Wi-Fi it tries the cable every 10 s (CableRetry) and moves over when that says hello
 * (the gateway replaces the Wi-Fi connection on it).
 *
 * Nothing the callers ask for (requests, 重试, a route change, stop) touches a socket on the
 * caller's thread: Android refuses network IO on its main thread (NetworkOnMainThreadException),
 * which is where the pages' requests come from (X70 2026-12-23: link.pair never left the phone).
 */
class GatewayLink(
    private val tls: GatewayTls,
    private val registered: Registered,
    private val env: GatewayEnv,
    private val listener: LinkListener,
    private val routes: List<Route> = Route.all(registered.address),
    private val timing: LinkTiming = LinkTiming(),
    random: Random = Random.Default,
    services: Map<String, Int> = SERVICE_PORTS,
) {
    private val backoff = Backoff(random)
    private val wakeLock = Object()
    private var woken = false
    @Volatile private var stopped = false
    private var thread: Thread? = null
    private val ticker: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "rungic-gateway-tick").apply { isDaemon = true }
    }
    /** What callers ask for, one at a time, never on their own thread (see above). */
    private val io: ExecutorService = Executors.newSingleThreadExecutor { r -> Thread(r, "rungic-gateway-io").apply { isDaemon = true } }
    private val cable: ExecutorService = Executors.newSingleThreadExecutor { r -> Thread(r, "rungic-gateway-cable").apply { isDaemon = true } }
    @Volatile private var session: Session? = null
    @Volatile var status = LinkStatus()
        private set
    private var disconnectedSince: Long? = null
    @Volatile private var route: Route? = null
    private val usbRoute: Route? = routes.firstOrNull { it.via == Via.USB }
    /** A control connection through hello on the cable, for the loop to carry on with. */
    private val handover = AtomicReference<Hello?>(null)
    @Volatile private var lastCableTry: Long? = null
    @Volatile private var cableBusy = false
    @Volatile private var cableNoted: String? = null

    private val pool = DataPool(
        dial = { tls.connect(route ?: throw GatewayException(Problem.Lost), ALPN_DATA, registered.gatewayId) },
        services = services,
        idleMs = timing.dataIdleMs,
        log = { listener.log(it) },
    )

    /** Streams relaying now (for the log and tests). */
    val activeStreams: Int get() = pool.active
    val idleDataConnections: Int get() = pool.idleCount

    fun start() {
        check(thread == null) { "started twice" }
        thread = Thread(::loop, "rungic-gateway-link").apply {
            isDaemon = true
            start()
        }
    }

    /** Hangs up and stops for good (停用, 换一个网关, the service going away). Streams in use go on. */
    fun stop() {
        stopped = true
        onIo {
            session?.close()
            handover.getAndSet(null)?.channel?.close()
            pool.shutdown()
        }
        io.shutdown()
        cable.shutdown()
        ticker.shutdownNow()
        wake()
    }

    /** 重试, a network came or went: try now rather than after the backoff; a live connection is
     * checked with a ping and replaced if it does not answer. */
    fun networkChanged() {
        onIo {
            val current = session
            if (current != null && current.connected) current.probe() else wake()
        }
    }

    /** A new services token (hello carries its hash): connect again now. */
    fun routeChanged() {
        onIo {
            val current = session
            if (current != null) {
                current.immediate = true
                current.close()
            } else {
                wake()
            }
        }
    }

    /**
     * The cable was plugged in ([plugged]) or pulled. Plugged in on Wi-Fi: the cable is tried at the
     * next tick and Wi-Fi stays until the cable's hello; pulled while on the cable: connect again now;
     * not connected: try now.
     */
    fun usbChanged(plugged: Boolean) {
        onIo {
            val current = session
            when {
                current == null || !current.connected -> wake()
                plugged -> lastCableTry = null
                current.via == Via.USB -> {
                    current.immediate = true
                    current.close()
                }
            }
        }
    }

    /**
     * A request on the control connection; [done] gets the answer (also an error answer), or null
     * when not connected or no answer came within [timeoutMs]. Sent from the link's own thread.
     */
    fun request(op: String, fields: Map<String, Any?> = emptyMap(), timeoutMs: Long = 10_000, done: (JSONObject?) -> Unit) {
        val queued = onIo {
            val current = session
            if (current == null || !current.connected) done(null) else current.request(op, fields, timeoutMs, done)
        }
        if (!queued) done(null)
    }

    private fun onIo(block: () -> Unit): Boolean = try {
        io.execute(block)
        true
    } catch (e: RejectedExecutionException) {
        false
    }

    private fun publish(next: LinkStatus) {
        // After stop() only the final OFF: a late status must not cover a newer link's.
        if (stopped && next.phase != LinkPhase.OFF) return
        status = next
        listener.status(next)
    }

    private fun wake() {
        synchronized(wakeLock) {
            woken = true
            wakeLock.notifyAll()
        }
    }

    private fun sleep(ms: Long) {
        synchronized(wakeLock) {
            val until = System.currentTimeMillis() + ms
            while (!woken && !stopped) {
                val left = until - System.currentTimeMillis()
                if (left <= 0) break
                wakeLock.wait(left)
            }
            woken = false
        }
    }

    private fun loop() {
        var gatewayName: String? = registered.name
        var host: String? = registered.host
        var token = TokenState.UNKNOWN
        while (!stopped) {
            // The cable's connection, through hello already: straight on, no 正在连 in between.
            val ready = handover.getAndSet(null)
            if (ready == null) {
                if (!env.networkAvailable()) {
                    publish(LinkStatus(LinkPhase.RETRYING, since = disconnectedSince ?: env.now().also { disconnectedSince = it },
                        problem = Problem.NoNetwork, gatewayName = gatewayName, host = host, token = token))
                    sleep(timing.noNetworkMs)
                    continue
                }
                publish(LinkStatus(LinkPhase.CONNECTING, since = disconnectedSince, gatewayName = gatewayName, host = host,
                    token = token, problem = status.problem))
            }
            val s = Session(ready)
            session = s
            val problem = try {
                s.run()
            } catch (e: GatewayException) {
                e.problem
            } catch (e: Exception) {
                Problem.Other(e.message ?: e.javaClass.simpleName)
            } finally {
                session = null
                s.close()
                pool.stop()
            }
            s.gatewayName?.let { gatewayName = it }
            s.host?.let { host = it }
            token = s.token
            awaitHandover(s)
            if (stopped) break
            if (handover.get() != null) continue
            val now = env.now()
            if (s.connectedAt != null) disconnectedSince = now
            if (disconnectedSince == null) disconnectedSince = now
            listener.log("gateway link ended: $problem")
            when {
                problem == Problem.Mismatch -> {
                    publish(LinkStatus(LinkPhase.MISMATCH, problem = problem, since = disconnectedSince, gatewayName = gatewayName,
                        host = host))
                    return
                }
                s.forgotten -> {
                    publish(LinkStatus(LinkPhase.NOT_RECOGNIZED, problem = Problem.NotRecognized, since = disconnectedSince,
                        gatewayName = gatewayName, host = host))
                    return
                }
            }
            val connectedAt = s.connectedAt
            if (connectedAt != null && now - connectedAt >= timing.healthyMs) backoff.reset()
            if (s.immediate) continue
            val delay = backoff.next()
            publish(LinkStatus(LinkPhase.RETRYING, since = disconnectedSince, problem = problem, gatewayName = gatewayName,
                host = host, token = token, retryAt = now + delay))
            sleep(delay)
        }
        handover.getAndSet(null)?.channel?.close()
        publish(LinkStatus(LinkPhase.OFF))
    }

    /** The cable's hello under way when [s] ended (the gateway drops Wi-Fi on it): wait for it. */
    private fun awaitHandover(s: Session) {
        val until = System.currentTimeMillis() + timing.handoverWaitMs
        while (s.handingOver && handover.get() == null && !stopped && System.currentTimeMillis() < until) Thread.sleep(20)
    }

    /** A control connection through hello: its connection, line channel, hello's answer and the token it hashed. */
    private class Hello(val connection: TlsConnection, val channel: LineChannel, val answer: JSONObject, val tokenNow: String?)

    /** hello on a fresh control connection (docs/129 §3.2); on failure it is closed and the Problem thrown. */
    private fun hello(connection: TlsConnection): Hello {
        val ch = LineChannel(connection.socket)
        val tokenNow = env.token()
        val frame = requestFrame(1, "hello", mapOf(
            "name" to env.phone.name,
            "model" to env.phone.model,
            "via" to connection.route.via.wire,
            "tokenHash" to tokenNow?.let { sha256Hex(it.toByteArray(Charsets.UTF_8)) },
            "helper" to env.phone.helperVersion,
        ))
        val answer = try {
            ch.write(frame)
            connection.socket.soTimeout = timing.helloTimeoutMs
            firstAnswer(ch).also { connection.socket.soTimeout = 0 }
        } catch (e: SocketTimeoutException) {
            ch.close()
            throw GatewayException(Problem.Lost, e)
        } catch (e: IOException) {
            ch.close()
            // TLS 1.3: a refused client certificate shows as an alert (or a hang-up) at the first read.
            throw GatewayException(Problem.NotRecognized, e)
        }
        answer.errorCode()?.let {
            ch.close()
            throw GatewayException(GatewayRegistration.problemOf(it, answer))
        }
        return Hello(connection, ch, answer, tokenNow)
    }

    /** hello's answer: the first line with id 1 or without an id (a refusal such as not_paired). */
    private fun firstAnswer(ch: LineChannel): JSONObject {
        while (true) {
            val frame = ch.read() ?: throw IOException("closed before hello's answer")
            if (frame.optString("op") == "ping") {
                ch.write(JSONObject().put("op", "pong"))
                continue
            }
            if (frame.has("event")) continue
            if (frame.optInt("id", -1) == 1 || !frame.has("id") || frame.isNull("id")) return frame
        }
    }

    /** hello's `pairing` as the `pairing` event a new control connection starts with (open when absent). */
    private fun pairingOf(answer: JSONObject): JSONObject {
        val p = answer.optJSONObject("pairing")
        val event = JSONObject().put("event", "pairing").put("hello", true).put("state", p?.stringOrNull("state") ?: "open")
        p?.optLong("until", 0)?.takeIf { it > 0 }?.let { event.put("until", it) }
        return event
    }

    /** From a session's tick: on Wi-Fi and plugged in, try the cable now and then (CableRetry). */
    private fun maybeTryCable(s: Session, now: Long) {
        val usb = usbRoute ?: return
        if (cableBusy || stopped || !CableRetry.due(s.via.takeIf { s.connected }, env.usbPlugged(), lastCableTry, now, timing.cableRetryMs)) return
        lastCableTry = now
        cableBusy = true
        try {
            cable.execute {
                try {
                    tryCable(s, usb)
                } finally {
                    cableBusy = false
                }
            }
        } catch (e: RejectedExecutionException) {
            cableBusy = false
        }
    }

    /**
     * On the cable thread: the cable route with the same pinning, then hello there. The gateway takes
     * that hello as this phone's control connection and drops the Wi-Fi one; the loop carries on
     * with this connection (handover), so the pages see no 正在连 in between.
     */
    private fun tryCable(s: Session, usb: Route) {
        val connection = try {
            tls.connect(usb, ALPN_CONTROL, registered.gatewayId)
        } catch (e: GatewayException) {
            noteCable(e.problem.code)
            return
        }
        if (stopped || s.closed) {
            connection.close()
            return
        }
        s.handingOver = true
        try {
            handover.set(hello(connection))
            cableNoted = null
            listener.log("the cable route answers: over to it from Wi-Fi")
            if (stopped) handover.getAndSet(null)?.channel?.close()
        } catch (e: GatewayException) {
            noteCable("${e.problem.code} at hello")
        } finally {
            if (handover.get() != null) s.close() else s.handingOver = false
        }
    }

    private fun noteCable(why: String) {
        if (cableNoted == why) return
        cableNoted = why
        listener.log("plugged in, the cable route does not answer yet ($why): trying it every ${timing.cableRetryMs / 1000} s")
    }

    /** One control connection, from hello to its end; [ready]: the cable's, through hello already. */
    private inner class Session(private val ready: Hello?) {
        @Volatile var channel: LineChannel? = null
        @Volatile private var dialled: TlsConnection? = null
        @Volatile var connected = false
        @Volatile var connectedAt: Long? = null
        @Volatile var via: Via? = null
        @Volatile var forgotten = false
        @Volatile var immediate = false
        /** The cable's hello is under way to take over from this connection. */
        @Volatile var handingOver = false
        @Volatile var gatewayName: String? = null
        @Volatile var host: String? = null
        @Volatile var token = TokenState.UNKNOWN
        @Volatile var closed = false
            private set
        @Volatile private var lastReceived = 0L
        @Volatile private var lastSent = 0L
        @Volatile private var probeUntil: Long? = null
        private val pending = ConcurrentHashMap<Int, Pair<Long, (JSONObject?) -> Unit>>()
        private var nextId = 2
        private val idLock = Any()

        /** Returns why it ended (Lost when it simply went away). */
        fun run(): Problem {
            val said = ready ?: run {
                val connection = connect()
                dialled = connection
                if (closed) return Problem.Lost
                hello(connection)
            }
            val connection = said.connection
            val ch = said.channel
            dialled = connection
            channel = ch
            if (closed) return Problem.Lost
            val answer = said.answer
            val tokenNow = said.tokenNow
            gatewayName = answer.stringOrNull("name")
            host = answer.stringOrNull("host")
            token = when {
                tokenNow == null -> TokenState.NONE
                answer.optBoolean("sendToken", false) -> TokenState.UNKNOWN
                else -> TokenState.MATCHES
            }
            val now = env.now()
            connected = true
            connectedAt = now
            lastReceived = now
            lastSent = now
            via = connection.route.via
            disconnectedSince = null
            route = connection.route
            publish(LinkStatus(LinkPhase.CONNECTED, via = connection.route.via, since = now, gatewayName = gatewayName ?: registered.name,
                host = host ?: registered.host, token = token))
            listener.log("gateway link up via ${connection.route.via.wire}")
            listener.event(pairingOf(answer))
            if (answer.optBoolean("sendToken", false) && tokenNow != null) sendToken(tokenNow)
            pool.start()
            val tick = ticker.scheduleWithFixedDelay(::tick, timing.tickMs, timing.tickMs, TimeUnit.MILLISECONDS)
            try {
                while (!closed) {
                    val frame = try {
                        ch.read()
                    } catch (e: IOException) {
                        null
                    } ?: break
                    lastReceived = env.now()
                    probeUntil = null
                    handle(frame)
                }
            } finally {
                tick.cancel(false)
                connected = false
                pending.values.forEach { it.second(null) }
                pending.clear()
            }
            return if (forgotten) Problem.NotRecognized else Problem.Lost
        }

        private fun sendToken(value: String) {
            request("token", mapOf("token" to value), 10_000) { reply ->
                if (reply != null && reply.errorCode() == null) {
                    token = TokenState.SENT
                    publish(status.copy(token = TokenState.SENT))
                    listener.log("services token handed to the gateway")
                } else {
                    listener.log("the gateway did not take the services token: ${reply?.errorCode() ?: "no answer"}")
                }
            }
        }

        private fun connect(): TlsConnection {
            var failure: GatewayException? = null
            for (r in routes) {
                try {
                    return tls.connect(r, ALPN_CONTROL, registered.gatewayId)
                } catch (e: GatewayException) {
                    listener.log("route ${r.via.wire}: ${e.problem}")
                    failure = e
                }
            }
            throw failure ?: GatewayException(Problem.NoAnswer(registered.address.host))
        }

        private fun handle(frame: JSONObject) {
            when {
                frame.has("event") -> when (frame.optString("event")) {
                    "streams" -> pool.want(frame.optInt("want", 1))
                    "forgotten" -> {
                        listener.log("the gateway forgot this phone")
                        forgotten = true
                    }
                    else -> listener.event(frame)
                }
                frame.optString("op") == "ping" -> send(JSONObject().put("op", "pong"))
                frame.optString("op") == "pong" -> {}
                frame.has("id") && !frame.isNull("id") -> pending.remove(frame.optInt("id"))?.second?.invoke(frame)
                // A refusal without an id (not_paired): the gateway closes next.
                frame.errorCode() != null -> listener.log("the gateway refused: ${frame.errorCode()}")
            }
        }

        fun request(op: String, fields: Map<String, Any?>, timeoutMs: Long, done: (JSONObject?) -> Unit) {
            val id = synchronized(idLock) { nextId++ }
            pending[id] = (env.now() + timeoutMs) to done
            if (!send(requestFrame(id, op, fields))) pending.remove(id)?.second?.invoke(null)
        }

        private fun send(frame: JSONObject): Boolean {
            val ch = channel ?: return false
            return try {
                ch.write(frame)
                lastSent = env.now()
                true
            } catch (e: IOException) {
                close()
                false
            } catch (e: RuntimeException) {
                // Not an IO failure of the connection (Android's NetworkOnMainThreadException, were this
                // ever reached on the main thread): the request fails, the connection stays.
                listener.log("could not send ${frame.optString("op")}: $e")
                false
            }
        }

        fun probe() {
            probeUntil = env.now() + timing.probeMs
            send(JSONObject().put("op", "ping"))
        }

        private fun tick() {
            val now = env.now()
            if (now - lastReceived >= timing.deadMs) {
                listener.log("nothing from the gateway for ${timing.deadMs / 1000} s")
                close()
                return
            }
            probeUntil?.let {
                if (now >= it) {
                    listener.log("no answer to the ping after a network change: connecting again")
                    immediate = true
                    close()
                    return
                }
            }
            if (now - maxOf(lastReceived, lastSent) >= timing.pingIdleMs) send(JSONObject().put("op", "ping"))
            for ((id, entry) in pending) {
                if (now >= entry.first) pending.remove(id)?.second?.invoke(null)
            }
            maybeTryCable(this, now)
        }

        fun close() {
            closed = true
            channel?.close()
            dialled?.close()
        }
    }
}
