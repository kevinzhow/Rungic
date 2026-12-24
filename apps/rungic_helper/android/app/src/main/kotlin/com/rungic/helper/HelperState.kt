package com.rungic.helper

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.util.concurrent.CopyOnWriteArraySet

/** Where the 本机服务 and the helper's 无线授权 are; HelperService (and a wired host, through
 * GrantProvider) moves it, the notification and the UI show it. */
sealed class LinkState {
    /** The 本机服务 are not running and nothing is under way (paired or not: HelperState.paired). */
    data object Off : LinkState()
    /** The pairing-code notification (36) is up; [message] is the last failure, if any. */
    data class Pairing(val working: Boolean, val message: String? = null) : LinkState()
    data object Starting : LinkState()
    /** The 本机服务 run, started [by] GrantProvider.BY_WIRELESS or BY_WIRED (then [host] is the
     * host's name); empty when the helper does not know who started them. [problem]: why a 停止
     * did not stop them. */
    data class Running(val since: Long, val by: String, val host: String? = null, val problem: String? = null) : LinkState()
    data object WaitingForWifi : LinkState()
    /** 只用有线授权, or plugged into a host after a reboot: waiting for the host to start the 本机服务. */
    data object WaitingForWired : LinkState()
    /** The user pressed 停止: nothing starts the 本机服务 until the user starts them in the helper. */
    data object StoppedByUser : LinkState()
    /** After a reboot on a Wi-Fi network wireless debugging was not allowed on (40). */
    data object Paused : LinkState()
    data class Failed(val message: String) : LinkState()
    data object Closing : LinkState()
}

/** The link's state in this process, and what survives the process (paired, running since). */
object HelperState {
    private val main = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArraySet<(LinkState) -> Unit>()

    @Volatile
    var link: LinkState = LinkState.Off
        private set

    @Synchronized
    fun set(state: LinkState) {
        link = state
        main.post { listeners.forEach { it(state) } }
    }

    fun observe(listener: (LinkState) -> Unit) {
        listeners += listener
        listener(link)
    }

    /** A wired host reported that it started the 本机服务 (GrantProvider, wired_started). */
    fun servicesStartedByWiredHost(host: String, at: Long) = set(LinkState.Running(at, GrantProvider.BY_WIRED, host))

    /**
     * What the 本机服务's ports say ([listening], ServicesApk.listening: slow, so off the main
     * thread), as ServicesRules.shown decides. A new process starts Off whatever runs: by whom and
     * since when then come from the helper's record of the last start, unless the user stopped
     * them since (what runs now someone else started: unknown).
     */
    @Synchronized
    fun observed(context: Context, listening: Boolean): LinkState? {
        val grant = GrantSettings(context)
        val known = if (grant.stoppedByUser) LinkState.Running(0, "")
            else LinkState.Running(grant.lastStartAt, grant.lastStartBy.orEmpty(), grant.lastStartHost)
        return ServicesRules.shown(link, listening, grant.stoppedByUser, known)?.also(::set)
    }

    fun reconcile(context: Context) {
        observed(context, ServicesApk.listening())
    }

    fun stopObserving(listener: (LinkState) -> Unit) {
        listeners -= listener
    }

    private fun prefs(context: Context) = context.getSharedPreferences("link", Context.MODE_PRIVATE)

    /** Paired with this phone's adbd (the key is accepted); cleared when the link is closed. */
    fun paired(context: Context): Boolean = prefs(context).getBoolean("paired", false)

    /** Something to restore: a key for 无线授权, a host that started the 本机服务, or 只用有线授权. */
    fun setUp(context: Context): Boolean {
        val grant = GrantSettings(context)
        return paired(context) || grant.hosts.isNotEmpty() || grant.startMode == StartMode.WIRED
    }

    fun setPaired(context: Context, paired: Boolean) {
        check(prefs(context).edit().putBoolean("paired", paired).commit())
    }
}
