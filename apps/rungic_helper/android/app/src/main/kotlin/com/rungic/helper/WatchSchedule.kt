package com.rungic.helper

import java.util.TreeSet

/**
 * When HelperService's watch looks at the 本机服务's ports, and what it does with each look
 * (ServicesRules.watch): decisions only, so the JVM tests hold them. Times are any monotonic
 * clock in ms (the service uses the Handler's uptimeMillis). One per service, watch thread only.
 *
 * - Every [normalMs] (60 s). A first quiet look is looked at again after [recheckMs] (15 s),
 *   never sooner, and only a second quiet one starts them again.
 * - A change of USB_STATE (plugged, pulled, another USB function: adb only <-> adb + MTP) adds
 *   looks at each of [usbLooksMs] after it, then the 60 s again (decided 2026-12-24: USB 状态一变，
 *   助手马上查一次本机服务，不再等下一轮的 60 秒；有线优先的规则不动). On the X70 a function switch
 *   takes the services down with adbd (2026-12-24 08:04:15Z, rl-gw-pollgap): the watch saw it only
 *   at its next 60 s look.
 */
class WatchSchedule(
    private val normalMs: Long,
    private val recheckMs: Long,
    private val usbLooksMs: List<Long> = USB_LOOKS_MS,
) {
    /** What to do with this look, and in how many ms to look next. */
    class Look(val action: ServicesRules.Watch, val nextMs: Long)

    /** [changed]: the USB_STATE extras that changed, as they are now; [lookInMs]: move the planned
     * look to this many ms from now, or null to keep it (it comes sooner, or it is a re-check). */
    class UsbChange(val changed: Map<String, Boolean>, val lookInMs: Long?)

    private var quietBefore = false
    private var usb: Map<String, Boolean>? = null
    /** The USB looks still to come, as times. */
    private val usbLooks = TreeSet<Long>()
    private var plannedAt = 0L

    /** The service starts: the first look comes after [normalMs]. */
    fun started(now: Long): Long = plan(now, normalMs)

    fun look(now: Long, running: Boolean, listening: Boolean, stoppedByUser: Boolean): Look {
        val action = ServicesRules.watch(running, listening, quietBefore, stoppedByUser)
        quietBefore = action == ServicesRules.Watch.LOOK_AGAIN
        // This look stands for the USB looks due now or within MERGE_MS (several broadcasts of one switch).
        usbLooks.headSet(now + MERGE_MS, true).clear()
        val next = if (quietBefore) recheckMs else minOf(normalMs, (usbLooks.firstOrNull() ?: Long.MAX_VALUE) - now)
        return Look(action, plan(now, next))
    }

    /**
     * A USB_STATE broadcast at [now], [state] its boolean extras. Null when nothing changed; the
     * first one (the sticky broadcast handed over on registering) only says what is.
     */
    fun usbState(now: Long, state: Map<String, Boolean>): UsbChange? {
        val before = usb
        usb = state
        if (before == null || before == state) return null
        val changed = state.filter { (key, value) -> before[key] != value }
        usbLooksMs.forEach { usbLooks += now + it }
        val first = usbLooks.first()
        // A planned re-check stays 15 s after the quiet look; a look that comes sooner stays too.
        val lookInMs = if (quietBefore || first >= plannedAt) null else plan(now, first - now)
        return UsbChange(changed, lookInMs)
    }

    private fun plan(now: Long, inMs: Long): Long {
        plannedAt = now + inMs
        return inMs
    }

    companion object {
        /**
         * After a USB change: 3 s, because the services go with adbd at the switch (the gateway on the wired
         * host: refused 0.2 s after the X70 left the bus) and the broadcast may come a moment before
         * that; 10 s, for services that go a few seconds later. A quiet look then gets the
         * usual 15 s re-check: recovery starts 18-25 s after the switch instead of 15-75 s.
         */
        val USB_LOOKS_MS = listOf(3_000L, 10_000L)

        /** USB looks this close after a look are covered by it. */
        const val MERGE_MS = 2_000L
    }
}
