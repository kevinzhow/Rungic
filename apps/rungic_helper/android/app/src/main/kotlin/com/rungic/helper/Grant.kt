package com.rungic.helper

import android.content.Context
import android.os.Bundle

/** 启动方式 (terms.txt): which 授权方式 may start the 本机服务 when they are not running. */
enum class StartMode(val code: String) {
    /** 自动（有线优先）: a wired host when the phone is plugged into one, else 无线授权. */
    AUTO("auto"),
    /** 只用有线授权: wireless debugging stays off. */
    WIRED("wired"),
    /** 只用无线授权: a wired host is told no. */
    WIRELESS("wireless");

    companion object {
        fun of(code: String?): StartMode = entries.firstOrNull { it.code == code } ?: AUTO
    }
}

/** What a wired host that asks to start the 本机服务 is told ([GrantProvider], method wired_start). */
enum class WiredAnswer(val allowed: Boolean, val reason: String) {
    OK(true, "ok"),
    /** The user pressed 停止 in the helper and has not started them again. */
    STOPPED_BY_USER(false, "stopped_by_user"),
    WIRELESS_ONLY(false, "wireless_only"),
    /** The user pressed 取消 on this host's row (有线授权: "host-a 登记了这台手机"). */
    HOST_REFUSED(false, "host_refused"),
}

object GrantRules {
    fun wiredStart(mode: StartMode, stoppedByUser: Boolean, hostRefused: Boolean): WiredAnswer = when {
        stoppedByUser -> WiredAnswer.STOPPED_BY_USER
        mode == StartMode.WIRELESS -> WiredAnswer.WIRELESS_ONLY
        hostRefused -> WiredAnswer.HOST_REFUSED
        else -> WiredAnswer.OK
    }

    /**
     * The 有线授权 row says the host stopped answering: the phone is plugged into a computer with
     * USB debugging on, 启动方式 lets a host start the 本机服务, a host is registered (and not
     * 取消'd), and no heartbeat came for [WIRED_SILENT_MS] (a host sends one every 60 s while the
     * phone is in its adb). The phone cannot see the host's adb itself: plugged in with USB
     * debugging on is all USB_STATE tells.
     */
    fun wiredSilent(plugged: Boolean, mode: StartMode, registered: Boolean, lastHeartbeatAt: Long, now: Long): Boolean =
        plugged && mode != StartMode.WIRELESS && registered && now - lastHeartbeatAt > WIRED_SILENT_MS

    const val WIRED_SILENT_MS = 120_000L

    /**
     * set_services_token: only the services launcher may hand over the token, and it runs as
     * shell (uid 2000), or root on a rooted phone (uid 0); the token is base64url (Token.java:
     * 32 random bytes, 43 characters), kept to a sane length.
     */
    fun acceptsServicesToken(callingUid: Int, token: String?): Boolean =
        (callingUid == SHELL_UID || callingUid == ROOT_UID) && servicesToken(token)

    fun servicesToken(token: String?): Boolean = token != null && SERVICES_TOKEN.matches(token)

    /**
     * Whether the helper puts its bundled services APK at the shared path: only when none is there
     * or the one there is the copy the helper put itself (an older helper build). A copy a wired
     * host or the services build put there stays, even if it differs (it may be newer).
     */
    fun putsServicesApk(onPhone: String, bundled: String, lastPut: String?): Boolean =
        onPhone != bundled && (onPhone.isEmpty() || onPhone == lastPut)

    private const val SHELL_UID = 2000
    private const val ROOT_UID = 0
    private val SERVICES_TOKEN = Regex("[A-Za-z0-9_-]{16,256}")

    /** Whether the helper may start the 本机服务 itself (无线授权). */
    fun wirelessStart(mode: StartMode, stoppedByUser: Boolean): Boolean = !stoppedByUser && mode != StartMode.WIRED

    /** A host names itself; the name is shown to the user ("host-a 登记了这台手机"), so keep it short and plain. */
    fun validHostName(name: String?): Boolean = name != null && HOST_NAME.matches(name)

    private val HOST_NAME = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")

    /**
     * gateway_id (Kevin 2026-12-23, D): the gateway's cable follower finds this phone among its host's
     * adb devices by this id, the helper's gateway identity's (SHA-256 of its certificate's DER, what
     * 登记 left in the gateway's phone.json). Only while a gateway is registered; null: an empty Bundle.
     */
    fun gatewayId(registered: Boolean, identityId: String?): String? =
        identityId?.takeIf { registered && GATEWAY_ID.matches(it) }

    private val GATEWAY_ID = Regex("[0-9a-f]{64}")
}

/** The helper's 授权方式 settings and what wired hosts told it, in the helper's own preferences. */
class GrantSettings(context: Context) {
    private val prefs = context.getSharedPreferences("grant", Context.MODE_PRIVATE)

    var startMode: StartMode
        get() = StartMode.of(prefs.getString(KEY_START_MODE, null))
        set(value) = save { putString(KEY_START_MODE, value.code) }

    /** Set by 停止 (and 停止并撤销); cleared when the user starts the 本机服务 again in the helper. */
    var stoppedByUser: Boolean
        get() = prefs.getBoolean(KEY_STOPPED, false)
        set(value) = save { putBoolean(KEY_STOPPED, value) }

    /** Hosts that started (or asked to start) the 本机服务 on this phone, by the name they gave. */
    val hosts: Set<String> get() = prefs.getStringSet(KEY_HOSTS, emptySet())!!.toSortedSet()
    val refusedHosts: Set<String> get() = prefs.getStringSet(KEY_REFUSED, emptySet())!!.toSortedSet()

    fun register(host: String) = save { putStringSet(KEY_HOSTS, hosts + host) }
    fun refuse(host: String) = save { putStringSet(KEY_REFUSED, refusedHosts + host) }
    fun allow(host: String) = save { putStringSet(KEY_REFUSED, refusedHosts - host) }

    /** The last wired_heartbeat: from which host, when (ms; 0: never). */
    val lastHeartbeatHost: String? get() = prefs.getString(KEY_HEARTBEAT_HOST, null)
    val lastHeartbeatAt: Long get() = prefs.getLong(KEY_HEARTBEAT_AT, 0)

    fun heartbeat(host: String, at: Long) = save { putString(KEY_HEARTBEAT_HOST, host).putLong(KEY_HEARTBEAT_AT, at) }

    /** Hosts that may start the 本机服务: registered and not 取消'd. */
    val allowedHosts: Set<String> get() = hosts - refusedHosts

    fun wiredSilent(context: Context, now: Long = System.currentTimeMillis()): Boolean =
        GrantRules.wiredSilent(WiredHost.plugged(context), startMode, allowedHosts.isNotEmpty(), lastHeartbeatAt, now)

    /** The wired host to name in a notification ("插回 host-a"): the last one that started the 本机服务, else one that asked. */
    fun hostName(context: Context): String = lastStartHost ?: hosts.firstOrNull() ?: context.getString(R.string.host_unknown)

    /** How often the helper showed Android's notification prompt (Android stops after two refusals). */
    var notificationPrompts: Int
        get() = prefs.getInt(KEY_NOTIFICATION_PROMPTS, 0)
        set(value) = save { putInt(KEY_NOTIFICATION_PROMPTS, value) }

    /** The first-run page (31) was left with 开始 or 以后再说. */
    /** The sha256 of the services APK the helper last put on the phone itself. */
    var servicesApkPut: String?
        get() = prefs.getString(KEY_SERVICES_APK_PUT, null)
        set(value) = save { putString(KEY_SERVICES_APK_PUT, value) }

    var introSeen: Boolean
        get() = prefs.getBoolean(KEY_INTRO_SEEN, false)
        set(value) = save { putBoolean(KEY_INTRO_SEEN, value) }

    /** Who last started the 本机服务: "wired" with the host's name, or "wireless"; and when (ms). */
    val lastStartBy: String? get() = prefs.getString(KEY_LAST_BY, null)
    val lastStartHost: String? get() = prefs.getString(KEY_LAST_HOST, null)
    val lastStartAt: Long get() = prefs.getLong(KEY_LAST_AT, 0)

    fun recordStart(by: String, host: String?, at: Long) = save {
        putString(KEY_LAST_BY, by).putString(KEY_LAST_HOST, host).putLong(KEY_LAST_AT, at)
    }

    fun toBundle(): Bundle = Bundle().apply {
        putString("start_mode", startMode.code)
        putBoolean("stopped_by_user", stoppedByUser)
        putString("hosts", hosts.joinToString(","))
        putString("refused_hosts", refusedHosts.joinToString(","))
        putString("last_start_by", lastStartBy)
        putString("last_start_host", lastStartHost)
        putLong("last_start_at", lastStartAt)
        putString("heartbeat_host", lastHeartbeatHost)
        putLong("heartbeat_at", lastHeartbeatAt)
    }

    private fun save(edit: android.content.SharedPreferences.Editor.() -> Unit) {
        check(prefs.edit().apply(edit).commit())
    }

    private companion object {
        const val KEY_START_MODE = "start_mode"
        const val KEY_STOPPED = "stopped_by_user"
        const val KEY_HOSTS = "hosts"
        const val KEY_REFUSED = "refused_hosts"
        const val KEY_LAST_BY = "last_start_by"
        const val KEY_LAST_HOST = "last_start_host"
        const val KEY_LAST_AT = "last_start_at"
        const val KEY_INTRO_SEEN = "intro_seen"
        const val KEY_SERVICES_APK_PUT = "services_apk_put"
        const val KEY_NOTIFICATION_PROMPTS = "notification_prompts"
        const val KEY_HEARTBEAT_HOST = "heartbeat_host"
        const val KEY_HEARTBEAT_AT = "heartbeat_at"
    }
}
