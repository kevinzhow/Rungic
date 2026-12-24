package com.rungic.helper

import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import com.rungic.helper.gateway.GatewayAddress
import com.rungic.helper.gateway.GatewayEnv
import com.rungic.helper.gateway.GatewayException
import com.rungic.helper.gateway.GatewayIdentityStore
import com.rungic.helper.gateway.GatewayLink
import com.rungic.helper.gateway.GatewayRegistration
import com.rungic.helper.gateway.GatewayTls
import com.rungic.helper.gateway.LinkListener
import com.rungic.helper.gateway.LinkPhase
import com.rungic.helper.gateway.LinkStatus
import com.rungic.helper.gateway.PairingDesk
import com.rungic.helper.gateway.PhoneInfo
import com.rungic.helper.gateway.Problem
import com.rungic.helper.gateway.Registered
import com.rungic.helper.gateway.TokenState
import com.rungic.helper.gateway.gatewayHostName
import com.rungic.helper.gateway.pairedPeer
import com.rungic.helper.gateway.stringOrNull
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/**
 * 网关模式's settings in app-private storage: the registered gateway's address, id, Link name and
 * host name. No address, nothing dials (网关模式 is off by default).
 */
class GatewaySettings(context: Context) {
    private val prefs = context.getSharedPreferences("gateway", Context.MODE_PRIVATE)

    val registered: Registered?
        get() {
            val address = prefs.getString(ADDRESS, null)?.let(GatewayAddress::parse) ?: return null
            val id = prefs.getString(GATEWAY_ID, null) ?: return null
            return Registered(address, id, prefs.getString(NAME, null) ?: address.host, prefs.getLong(AT, 0), prefs.getString(HOST, null))
        }

    val configured: Boolean get() = registered != null

    /** The address last typed, for the field (also after a failed 登记). */
    var lastTyped: String?
        get() = prefs.getString(TYPED, null)
        set(value) = check(prefs.edit().putString(TYPED, value).commit())

    fun save(registered: Registered) = check(prefs.edit()
        .putString(ADDRESS, registered.address.full)
        .putString(GATEWAY_ID, registered.gatewayId)
        .putString(NAME, registered.name)
        .putString(HOST, registered.host)
        .putLong(AT, registered.at)
        .putString(TYPED, registered.address.shown)
        .commit())

    fun rename(name: String) = check(prefs.edit().putString(NAME, name).commit())

    /** hello's `host`: the gateway host's own name, what the pages call it. */
    fun rememberHost(host: String) = check(prefs.edit().putString(HOST, host).commit())

    fun clear() = check(prefs.edit().remove(ADDRESS).remove(GATEWAY_ID).remove(NAME).remove(HOST).remove(AT).commit())

    private companion object {
        const val ADDRESS = "address"
        const val GATEWAY_ID = "gateway_id"
        const val NAME = "name"
        const val HOST = "host"
        const val AT = "registered_at"
        const val TYPED = "typed"
    }
}

/**
 * 网关模式 in this process: the 网关连接 (run by GatewayService while a gateway is registered), 登记,
 * a Link computer's pairing (always open, PairingDesk) and the 配对连接 list, as one status for the
 * pages (HelperChannel's "gateway" and "pairing") and the notifications. Blocking work runs on one
 * worker thread; the link's requests on its own (GatewayLink).
 */
object GatewayHub : PairingSource {
    private const val TAG = "RungicGateway"
    private const val FRONT_GAP_MS = 500L
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "rungic-gateway-hub").apply { isDaemon = true } }
    private val listeners = CopyOnWriteArraySet<() -> Unit>()

    @Volatile private var link: GatewayLink? = null
    @Volatile var linkStatus = LinkStatus()
        private set
    @Volatile private var registration: Map<String, Any?> = mapOf("state" to "idle")
    @Volatile private var pending: GatewayRegistration.Pending? = null
    @Volatile private var peerList: List<Map<String, Any?>> = emptyList()
    @Volatile private var leaving = false
    @Volatile private var app: Context? = null
    /** The helper's own page is in front (MainActivity resumed): it shows a request itself. */
    @Volatile private var inFront = false
    /** USB_STATE's connected and adb, as GatewayService last heard (the link reads it every tick). */
    @Volatile var usbPlugged = false
        private set
    override val desk = PairingDesk()
    private val expiry = object : Runnable {
        override fun run() {
            if (desk.expire()) pairingChanged()
            if (desk.state().request != null) main.postDelayed(this, 1_000)
        }
    }

    fun observe(listener: () -> Unit) {
        listeners += listener
    }

    fun stopObserving(listener: () -> Unit) {
        listeners -= listener
    }

    private fun changed() = main.post { listeners.forEach { it() } }

    private fun identityStore(context: Context) = GatewayIdentityStore(context.noBackupFilesDir)

    fun phone(context: Context): PhoneInfo {
        val name = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL
        return PhoneInfo(name, "${Build.MANUFACTURER} ${Build.MODEL}".trim(), BuildConfig.VERSION_NAME)
    }

    private fun env(context: Context): GatewayEnv {
        val app = context.applicationContext
        val info = phone(app)
        return object : GatewayEnv {
            override val phone = info
            override fun token(): String? = ServicesToken(app).token()
            override fun networkAvailable(): Boolean = app.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null
            override fun usbPlugged(): Boolean = GatewayHub.usbPlugged
        }
    }

    // ------------------------------------------------------------------ the 网关连接 (GatewayService)

    /** Starts the link to the registered gateway, unless it runs already. */
    @Synchronized
    fun startLink(context: Context) {
        if (link != null) return
        val app = context.applicationContext
        this.app = app
        val registered = GatewaySettings(app).registered ?: return
        val identity = identityStore(app).load() ?: run {
            Log.w(TAG, "a gateway is registered but the identity is gone")
            linkStatus = LinkStatus(LinkPhase.NOT_RECOGNIZED, problem = Problem.NotRecognized)
            changed()
            return
        }
        var owner: GatewayLink? = null
        val listener = object : LinkListener {
            override fun status(status: LinkStatus) {
                if (link !== owner) return // a link stopped since (换, 重新登记): its last words do not count
                val was = linkStatus.phase
                linkStatus = status
                val settings = GatewaySettings(app)
                status.gatewayName?.let { name -> if (name != settings.registered?.name) settings.rename(name) }
                status.host?.let { host -> if (host != settings.registered?.host) settings.rememberHost(host) }
                if (status.phase == LinkPhase.CONNECTED && was != LinkPhase.CONNECTED) refreshPeers()
                if (status.phase != LinkPhase.CONNECTED && desk.linkDown()) pairingChanged()
                changed()
            }

            override fun event(frame: JSONObject) {
                if (link !== owner) return
                if (desk.event(frame)) pairingChanged()
                if (frame.optString("event") == "paired") refreshPeers()
            }
            override fun log(message: String) {
                Log.i(TAG, message)
            }
        }
        val created = GatewayLink(GatewayTls(identity), registered, env(app), listener)
        owner = created
        link = created
        created.start()
        Log.i(TAG, "gateway link started (${registered.address.full})")
    }

    @Synchronized
    fun stopLink() {
        link?.stop()
        link = null
        linkStatus = LinkStatus()
        if (desk.linkDown()) pairingChanged()
        changed()
    }

    /** 重试, or a network came or went. */
    fun networkChanged() {
        link?.networkChanged()
    }

    /** A new services token (hello carries its hash): connect again now. */
    fun routeChanged() {
        link?.routeChanged()
    }

    /** USB plugged in or pulled (with USB debugging, so an adb reverse can come): GatewayLink.usbChanged. */
    fun usbChanged(plugged: Boolean) {
        val was = usbPlugged
        usbPlugged = plugged
        if (was != plugged) link?.usbChanged(plugged)
    }

    /** GatewayService's start: the USB state as it is now, without a broadcast. */
    fun usbNow(plugged: Boolean) {
        usbPlugged = plugged
    }

    /** 重试 on the 网关 row: at once, and also after 身份对不上 / 不认 (the link stopped). */
    fun retry(context: Context) {
        val current = link
        if (current != null && (linkStatus.phase == LinkPhase.MISMATCH || linkStatus.phase == LinkPhase.NOT_RECOGNIZED)) {
            stopLink()
            startLink(context)
        } else if (current != null) {
            current.networkChanged()
        } else {
            GatewayService.start(context)
        }
    }

    // ------------------------------------------------------------------ 登记

    fun register(context: Context, typed: String) {
        val app = context.applicationContext
        val address = GatewayAddress.parse(typed)
        GatewaySettings(app).lastTyped = typed.trim()
        if (address == null) {
            registration = mapOf("state" to "failed", "typed" to typed, "problem" to mapOf("code" to "invalid_address"))
            changed()
            return
        }
        hangUp(pending)
        pending = null
        registration = mapOf("state" to "connecting", "typed" to typed, "address" to address.full)
        changed()
        worker.execute {
            if (!env(app).networkAvailable()) {
                registration = mapOf("state" to "failed", "typed" to typed, "address" to address.full, "problem" to Problem.NoNetwork.toMap())
                changed()
                return@execute
            }
            val identity = identityStore(app).loadOrCreate()
            try {
                val p = GatewayRegistration(GatewayTls(identity), identity, phone(app)).begin(address)
                pending = p
                registration = mapOf("state" to "code", "typed" to typed, "address" to address.full, "via" to p.via.wire,
                    "code" to p.code, "host" to (p.gatewayHost ?: address.host))
            } catch (e: GatewayException) {
                Log.w(TAG, "登记 failed: ${e.problem}")
                registration = mapOf("state" to "failed", "typed" to typed, "address" to address.full, "problem" to e.problem.toMap())
            }
            changed()
        }
    }

    /** 一致 on the 登记 page: waits for the gateway's y. */
    fun confirmRegistration(context: Context) {
        val app = context.applicationContext
        val p = pending ?: return
        registration = registration + ("state" to "waiting")
        changed()
        worker.execute {
            try {
                val registered = p.confirm()
                pending = null
                stopLink()
                GatewaySettings(app).save(registered)
                registration = registration + mapOf("state" to "done", "host" to gatewayHostName(null, registered))
                Log.i(TAG, "registered at ${registered.address.full}")
                main.post { GatewayService.start(app) }
            } catch (e: GatewayException) {
                pending = null
                registration = registration + mapOf("state" to "failed", "problem" to e.problem.toMap())
            }
            changed()
        }
    }

    /** 不一致, or the page closed before 一致: hang up (the gateway's question goes away). */
    fun cancelRegistration(differ: Boolean) {
        hangUp(pending)
        pending = null
        registration = if (differ) registration + mapOf("state" to "failed", "problem" to Problem.Declined.toMap())
            else mapOf("state" to "idle")
        changed()
    }

    fun clearRegistration() {
        if (pending != null) return
        registration = mapOf("state" to "idle")
        changed()
    }

    /** Closing 登记's connection (a TLS close writes): on the worker, never on the main thread. */
    private fun hangUp(p: GatewayRegistration.Pending?) {
        if (p != null) worker.execute { p.cancel() }
    }

    /**
     * 停用网关模式 / 换一个网关: phone.leave when the gateway is reachable (it deletes the token
     * and phone.json), then nothing dials any more. [forgetIdentity] for 停用.
     */
    fun leave(context: Context, forgetIdentity: Boolean) {
        val app = context.applicationContext
        leaving = true
        changed()
        worker.execute {
            val current = link
            if (current != null && linkStatus.phase == LinkPhase.CONNECTED) {
                val done = java.util.concurrent.CountDownLatch(1)
                current.request("phone.leave", timeoutMs = 5_000) { reply ->
                    Log.i(TAG, "phone.leave: ${reply?.optBoolean("ok") ?: "no answer"}")
                    done.countDown()
                }
                done.await(6, java.util.concurrent.TimeUnit.SECONDS)
            }
            stopLink()
            GatewaySettings(app).clear()
            if (forgetIdentity) identityStore(app).forget()
            peerList = emptyList()
            registration = mapOf("state" to "idle")
            leaving = false
            main.post { GatewayService.stop(app) }
            changed()
        }
    }

    // ------------------------------------------------------------------ pairing and 配对连接 (PairingSource)

    override fun configured(context: Context): Boolean = GatewaySettings(context).configured

    override val available: Boolean get() = link != null && linkStatus.phase == LinkPhase.CONNECTED

    override fun address(context: Context): String? = GatewaySettings(context).registered?.address?.shown

    override fun host(context: Context): String? = gatewayHostName(linkStatus.host, GatewaySettings(context).registered)

    override val peers: List<Map<String, Any?>> get() = peerList

    override fun confirm(request: Int, accept: Boolean, grants: List<String>) {
        val current = link
        if (accept) {
            if (!desk.accept(request)) return pairingChanged()
            pairingChanged()
            if (current == null) {
                if (desk.refused(request)) pairingChanged()
                return
            }
            current.request("link.confirm", mapOf("request" to request, "accept" to true, "grants" to grants)) { reply ->
                val error = reply?.let(::errorOf) ?: if (reply == null) "no answer" else null
                if (error != null) {
                    Log.w(TAG, "link.confirm $request: $error")
                    if (desk.refused(request)) pairingChanged()
                }
            }
        } else {
            if (desk.decline(request)) pairingChanged()
            current?.request("link.confirm", mapOf("request" to request, "accept" to false, "grants" to emptyList<String>())) { reply ->
                if (reply == null || errorOf(reply) != null) Log.i(TAG, "link.confirm $request (不一致): ${reply?.let(::errorOf) ?: "no answer"}")
            }
        }
    }

    override fun resume() {
        link?.request("link.pair.resume") { reply ->
            val p = reply?.takeIf { errorOf(it) == null }?.optJSONObject("pairing")
            if (p == null) Log.w(TAG, "link.pair.resume: ${reply?.let(::errorOf) ?: "no answer"}")
            else if (desk.pairing(p)) pairingChanged()
        }
    }

    override fun done() {
        if (desk.clearOutcome()) pairingChanged()
    }

    /** MainActivity resumed / paused: in front, it shows a waiting request itself (no notification). */
    fun front(context: Context, shown: Boolean) {
        app = context.applicationContext
        inFront = shown
        main.removeCallbacks(promptNow)
        // Home -> confirm page and back passes through "neither in front" (one pauses before the
        // other resumes): the notification only comes back if that lasts.
        if (shown) updatePrompt() else main.postDelayed(promptNow, FRONT_GAP_MS)
    }

    /** The desk changed: the pages, the notification, the 60 s watch. */
    private fun pairingChanged() {
        changed()
        main.post {
            updatePrompt()
            main.removeCallbacks(expiry)
            if (desk.state().request != null) main.postDelayed(expiry, 1_000)
        }
    }

    private val promptNow = Runnable { updatePrompt() }

    private fun updatePrompt() {
        val context = app ?: return
        main.post { PairingPrompt.update(context, desk.state().request, host(context) ?: context.getString(R.string.gateway_word), inFront) }
    }

    override fun refreshPeers() {
        link?.request("link.peers") { reply ->
            val list = reply?.takeIf { errorOf(it) == null }?.optJSONArray("peers") ?: return@request
            peerList = (0 until list.length()).mapNotNull { i -> list.optJSONObject(i)?.let(::pairedPeer) }
            changed()
        }
    }

    override fun forget(id: String) {
        link?.request("link.forget", mapOf("peer" to id)) { refreshPeers() }
    }

    override fun grant(id: String, grant: String, allow: Boolean) {
        link?.request("link.grant", mapOf("peer" to id, "grant" to grant, "allow" to allow)) { refreshPeers() }
    }

    private fun errorOf(reply: JSONObject): String? = if (reply.optBoolean("ok", false)) null else
        (reply.optJSONObject("error")?.stringOrNull("code") ?: "failed")

    /**
     * The 网关连接 for the ongoing notification (HelperNotifications): "网关连接 · host-a" and how it
     * goes; null while no gateway is registered.
     */
    fun notice(context: Context): Pair<String, String>? {
        val registered = GatewaySettings(context).registered ?: return null
        val status = linkStatus
        val host = gatewayHostName(status.host, registered) ?: context.getString(R.string.gateway_word)
        val text = when (status.phase) {
            LinkPhase.CONNECTED -> context.getString(if (status.via == com.rungic.helper.gateway.Via.USB) R.string.gateway_connected_usb
                else R.string.gateway_connected_wifi)
            LinkPhase.CONNECTING, LinkPhase.OFF -> context.getString(R.string.gateway_connecting)
            LinkPhase.RETRYING -> context.getString(R.string.gateway_retrying)
            LinkPhase.MISMATCH -> context.getString(R.string.gateway_mismatch)
            LinkPhase.NOT_RECOGNIZED -> context.getString(R.string.gateway_not_recognized, host)
        }
        return context.getString(R.string.gateway_title, host) to text
    }

    /** For gateway_id (GrantProvider): the helper's gateway identity's id while a gateway is registered. */
    fun helperId(context: Context): String? =
        GrantRules.gatewayId(GatewaySettings(context).configured, identityStore(context).load()?.id)

    // ------------------------------------------------------------------ for the pages

    fun toMap(context: Context): Map<String, Any?> {
        val settings = GatewaySettings(context)
        val registered = settings.registered
        val s = linkStatus
        return mapOf(
            "configured" to (registered != null),
            "address" to registered?.address?.shown,
            "addressFull" to registered?.address?.full,
            "host" to gatewayHostName(s.host, registered),
            "registeredAt" to registered?.at,
            "typed" to settings.lastTyped,
            "phase" to when (s.phase) {
                LinkPhase.OFF -> "off"
                LinkPhase.CONNECTING -> "connecting"
                LinkPhase.CONNECTED -> "connected"
                LinkPhase.RETRYING -> "retrying"
                LinkPhase.MISMATCH -> "mismatch"
                LinkPhase.NOT_RECOGNIZED -> "notRecognized"
            },
            "via" to s.via?.wire,
            "since" to s.since,
            "retryAt" to s.retryAt,
            "problem" to s.problem?.toMap(),
            "token" to when (s.token) {
                TokenState.UNKNOWN -> "unknown"
                TokenState.MATCHES -> "matches"
                TokenState.SENT -> "sent"
                TokenState.NONE -> "none"
            },
            "registration" to registration,
            "leaving" to leaving,
        )
    }
}
