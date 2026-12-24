package com.rungic.helper

import com.rungic.helper.ServicesRules.Watch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// When the watch looks at the 本机服务's ports. X70, 2026-12-24 08:04:15Z (rl-gw-pollgap): switching
// the USB function (adb only -> adb + MTP, product id 2e81 -> 2e76) took the services down at once;
// the watch saw it only at its next 60 s look and they answered again 81-90 s later. Decided
// 2026-12-24: USB 状态一变，助手马上查一次本机服务，不再等下一轮的 60 秒；有线优先的规则不动.
// covers: desktop.rungic-helper/E3
class WatchScheduleTest {
    private val adbOnly = mapOf("connected" to true, "configured" to true, "adb" to true, "mtp" to false)
    private val adbMtp = adbOnly + ("mtp" to true)
    private val pulled = mapOf("connected" to false, "configured" to false, "adb" to true, "mtp" to false)
    private val notConfigured = adbMtp + ("configured" to false)

    private fun schedule() = WatchSchedule(normalMs = 60_000, recheckMs = 15_000)

    /**
     * Drives a schedule as HelperService does: one planned look at a time (the watch thread's one
     * Runnable, moved by a USB change), the helper's Running dropped at RECOVER (set(Off)).
     * [listening]: the services' ports at a time; [usb]: USB_STATE broadcasts by time. Returns
     * every look (time, action).
     */
    private fun drive(until: Long, listening: (Long) -> Boolean, usb: Map<Long, Map<String, Boolean>>): List<Pair<Long, Watch>> {
        val s = schedule()
        var running = true
        var planned = s.started(0)
        s.usbState(0, adbOnly)
        val looks = mutableListOf<Pair<Long, Watch>>()
        var t = 0L
        while (t <= until) {
            usb[t]?.let { state -> s.usbState(t, state)?.lookInMs?.let { planned = t + it } }
            if (t == planned) {
                val look = s.look(t, running, listening(t), stoppedByUser = false)
                looks += t to look.action
                if (look.action == Watch.RECOVER) running = false
                planned = t + look.nextMs
            }
            t += 100
        }
        return looks
    }

    /** A switch at 20 s as on the X70: three broadcasts within a second, the ports gone 0.2 s after the first. */
    private val switchAt20s = mapOf(20_000L to pulled, 20_300L to notConfigured, 21_000L to adbMtp)

    @Test
    fun servicesTheSwitchTookDownAreRecoveredAtTheFirstLookAfterIt3sPlusTheSame15sRecheck() {
        val looks = drive(300_000, listening = { it < 20_200 }, usb = switchAt20s)
        val recovers = looks.filter { it.second == Watch.RECOVER }
        // One start, whatever the burst: after RECOVER the helper no longer has them running.
        assertEquals(1, recovers.size)
        // Quiet at 23 s (3 s after the first broadcast; the later ones' looks fall within it),
        // again at 38 s: not at the 60 s look + 15 s.
        assertEquals(23_000L to Watch.LOOK_AGAIN, looks.first())
        assertEquals(38_000L, recovers.single().first)
    }

    @Test
    fun servicesThatGoAFewSecondsAfterTheBroadcastAreCaughtByTheSecondLook() {
        val looks = drive(300_000, listening = { it < 28_000 }, usb = switchAt20s)
        assertEquals(listOf(23_000L to Watch.FINE, 30_000L to Watch.LOOK_AGAIN, 45_000L to Watch.RECOVER), looks.take(3))
        // Then the 60 s cadence again.
        assertEquals(105_000L, looks[3].first)
    }

    @Test
    fun withoutAUsbChangeEverythingIsAsBefore60sLooksAndThe15sRecheck() {
        val looks = drive(300_000, listening = { it < 20_200 }, usb = emptyMap())
        assertEquals(listOf(60_000L to Watch.LOOK_AGAIN, 75_000L to Watch.RECOVER, 135_000L to Watch.FINE), looks.take(3))
        // A USB change that leaves the services alone: two extra looks, then every 60 s again.
        val calm = drive(200_000, listening = { true }, usb = switchAt20s).map { it.first }
        assertEquals(listOf(23_000L, 30_000L, 90_000L, 150_000L), calm)
    }

    @Test
    fun theStickyBroadcastAndARepeatedStateAreNoChange() {
        val s = schedule()
        assertEquals(60_000L, s.started(0))
        // Registering the receiver hands over the sticky USB_STATE: what is, not a change.
        assertNull(s.usbState(1_000, adbOnly))
        assertNull(s.usbState(5_000, adbOnly))
        val change = s.usbState(6_000, adbMtp)!!
        assertEquals(mapOf("mtp" to true), change.changed)
        assertEquals(3_000L, change.lookInMs)
    }

    @Test
    fun aUsbChangeNeverShortensThe15sRecheck() {
        // Quiet at the 60 s look (the services went at 50 s, no USB change); a switch at 62 s.
        val looks = drive(200_000, listening = { it < 50_000 }, usb = mapOf(62_000L to adbMtp))
        assertEquals(listOf(60_000L to Watch.LOOK_AGAIN, 75_000L to Watch.RECOVER), looks.take(2))
        val s = schedule()
        s.started(0)
        s.usbState(0, adbOnly)
        assertEquals(15_000L, s.look(60_000, running = true, listening = false, stoppedByUser = false).nextMs)
        val change = s.usbState(62_000, adbMtp)!!
        assertNull("the planned re-check at 75 s stays", change.lookInMs)
    }

    @Test
    fun aUsbChangeMovesTheNextLookOnlyWhenThatIsSooner() {
        val s = schedule()
        s.started(0)
        s.usbState(0, adbOnly)
        assertEquals(60_000L, s.look(60_000, running = true, listening = true, stoppedByUser = false).nextMs)
        // 118.5 s: the planned look at 120 s comes before 121.5 s.
        assertNull(s.usbState(118_500, adbMtp)!!.lookInMs)
        // That look covers the first USB look (within 2 s); the second one follows.
        assertEquals(8_500L, s.look(120_000, running = true, listening = true, stoppedByUser = false).nextMs)
        assertTrue(WatchSchedule.USB_LOOKS_MS.all { it in 1_000L..15_000L })
    }
}
