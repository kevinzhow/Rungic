package com.rungic.helper

/**
 * When the helper stops, restarts or shows the 本机服务 as running: decisions only, so the JVM
 * tests can hold them (HelperService does the adb steps, HelperState keeps what is shown).
 */
object ServicesRules {
    /**
     * Whether 停止 worked: the launcher's stop says none is left (exit 0), or its answer got lost
     * and status after it finds no supervisor (exit 4). Anything else: they may still run.
     */
    fun stopped(stop: CommandResult, after: ServicesStatus): Boolean =
        stop.exitStatus == 0 || (stop.exitStatus == null && after.exitStatus == NOT_RUNNING)

    /** What the watch does with one look at the services' ports. */
    enum class Watch {
        /** Nothing to do (they answer, or the helper has no reason to bring them back). */
        FINE,
        /** Quiet for the first time: a service its supervisor restarts is back within seconds. */
        LOOK_AGAIN,
        /** Quiet twice while the helper had them running and the user did not stop them. */
        RECOVER,
    }

    fun watch(running: Boolean, listening: Boolean, quietBefore: Boolean, stoppedByUser: Boolean): Watch = when {
        listening || !running || stoppedByUser -> Watch.FINE
        !quietBefore -> Watch.LOOK_AGAIN
        else -> Watch.RECOVER
    }

    /**
     * Recovery starts them again only after a crash: the launcher's `enabled` file is still there
     * (its `stop` deletes it, docs/126 §4 文件), so nobody stopped them on purpose, and the user
     * did not press 停止.
     */
    fun recovers(stoppedByUser: Boolean, enabled: Boolean): Boolean = !stoppedByUser && enabled

    /**
     * What the helper shows once it has looked at the ports ([listening]), so the page and the
     * notification follow what runs rather than what the helper last did: null keeps [link];
     * [known]: by whom and since when, as far as the helper knows. While the helper is starting,
     * stopping or pairing, that step says what happened.
     */
    fun shown(link: LinkState, listening: Boolean, stoppedByUser: Boolean, known: LinkState.Running): LinkState? = when {
        link is LinkState.Starting || link is LinkState.Closing || link is LinkState.Pairing -> null
        listening && link !is LinkState.Running -> known
        !listening && link is LinkState.Running -> if (stoppedByUser) LinkState.StoppedByUser else LinkState.Off
        else -> null
    }

    /** status: no supervisor (docs/126 §4). */
    /**
     * Wireless debugging goes on just to read a token no start handed over (coordinator
     * 2026-12-23): only where the user's 启动方式 allows 无线授权 and on Wi-Fi, once per missing token.
     */
    fun readsMissingToken(hasToken: Boolean, tried: Boolean, paired: Boolean, mode: StartMode, onWifi: Boolean): Boolean =
        !hasToken && !tried && paired && mode != StartMode.WIRED && onWifi

    const val NOT_RUNNING = 4
}
