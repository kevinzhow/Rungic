package com.rungic.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// 停止 is only shown as done when the launcher says so, the watch brings the services back only
// after a crash, and what is shown follows the services' ports (X70, 2026-12-23 07:02-07:06Z:
// the helper said 没在运行 while they ran, and started them again after 只停止).
// covers: desktop.rungic-helper/E3 desktop.rungic-helper/E4
class ServicesRulesTest {
    private fun result(exit: Int?) = CommandResult("", exit)
    private fun status(exit: Int?, running: Boolean) = ServicesStatus(exit, running)
    private val lastStart = LinkState.Running(1798007796000L, GrantProvider.BY_WIRELESS)

    @Test
    fun aStopCountsOnlyWhenTheLauncherSaysNoneIsLeft() {
        assertTrue(ServicesRules.stopped(result(0), status(4, running = false)))
        // Its answer got lost, but status finds no supervisor.
        assertTrue(ServicesRules.stopped(result(null), status(4, running = false)))
        // Some are left, or nobody could tell.
        assertFalse(ServicesRules.stopped(result(1), status(4, running = false)))
        assertFalse(ServicesRules.stopped(result(1), status(0, running = true)))
        assertFalse(ServicesRules.stopped(result(null), status(0, running = true)))
        assertFalse(ServicesRules.stopped(result(null), status(null, running = false)))
    }

    @Test
    fun afterTheUsersStopTheWatchNeverStartsThemAgain() {
        // stoppedByUser lives in the helper's preferences: it is the same after an app restart or a reboot.
        for (quietBefore in listOf(false, true)) {
            assertEquals(ServicesRules.Watch.FINE, ServicesRules.watch(running = true, listening = false, quietBefore, stoppedByUser = true))
        }
        assertFalse(ServicesRules.recovers(stoppedByUser = true, enabled = true))
    }

    @Test
    fun theWatchRecoversOnlyServicesThatWentQuietTwiceWhileTheHelperHadThemRunning() {
        assertEquals(ServicesRules.Watch.LOOK_AGAIN, ServicesRules.watch(running = true, listening = false, quietBefore = false, stoppedByUser = false))
        assertEquals(ServicesRules.Watch.RECOVER, ServicesRules.watch(running = true, listening = false, quietBefore = true, stoppedByUser = false))
        // Back by the second look (the supervisor restarted one), or never the helper's to keep running.
        assertEquals(ServicesRules.Watch.FINE, ServicesRules.watch(running = true, listening = true, quietBefore = true, stoppedByUser = false))
        assertEquals(ServicesRules.Watch.FINE, ServicesRules.watch(running = false, listening = false, quietBefore = true, stoppedByUser = false))
    }

    @Test
    fun recoveryRestartsAfterACrashNotAfterSomeonesStop() {
        // The launcher's stop deletes `enabled`; a crash (a killed supervisor) leaves it.
        assertTrue(ServicesRules.recovers(stoppedByUser = false, enabled = true))
        assertFalse(ServicesRules.recovers(stoppedByUser = false, enabled = false))
    }

    @Test
    fun thePortsAreLookedAtOn127001WhereTheServicesListen() {
        // Not InetAddress.getLoopbackAddress(): ::1 on Android (127.0.0.1 on this JVM), refused there.
        assertTrue(ServicesApk.HOST is java.net.Inet4Address)
        assertEquals("127.0.0.1", ServicesApk.HOST.hostAddress)
    }

    @Test
    fun whatIsShownFollowsThePorts() {
        // The 07:03:17Z screen: 等主机经有线授权启动它们 while the services answered.
        for (resting in listOf(LinkState.WaitingForWired, LinkState.Off, LinkState.StoppedByUser, LinkState.Failed("x"))) {
            assertEquals(lastStart, ServicesRules.shown(resting, listening = true, stoppedByUser = false, lastStart))
        }
        assertEquals(LinkState.Off, ServicesRules.shown(lastStart, listening = false, stoppedByUser = false, lastStart))
        assertEquals(LinkState.StoppedByUser, ServicesRules.shown(lastStart, listening = false, stoppedByUser = true, lastStart))
        // A stop that did not work keeps saying why while they run.
        val stillRunning = lastStart.copy(problem = "停止没成功")
        assertNull(ServicesRules.shown(stillRunning, listening = true, stoppedByUser = true, lastStart))
        // A step under way says itself what happened.
        for (step in listOf(LinkState.Starting, LinkState.Closing, LinkState.Pairing(working = true))) {
            assertNull(ServicesRules.shown(step, listening = true, stoppedByUser = false, lastStart))
            assertNull(ServicesRules.shown(step, listening = false, stoppedByUser = false, lastStart))
        }
    }

    @Test
    fun wirelessDebuggingGoesOnForAMissingTokenOnlyOnceAndOnlyWhereTheStartModeAllowsIt() {
        fun reads(hasToken: Boolean = false, tried: Boolean = false, paired: Boolean = true,
                  mode: StartMode = StartMode.AUTO, onWifi: Boolean = true) =
            ServicesRules.readsMissingToken(hasToken, tried, paired, mode, onWifi)
        assertTrue(reads())
        assertTrue(reads(mode = StartMode.WIRELESS))
        // A token in hand, a read already tried for this missing token, no key: nothing to switch on for.
        assertFalse(reads(hasToken = true))
        assertFalse(reads(tried = true))
        assertFalse(reads(paired = false))
        // 只用有线授权 keeps wireless debugging off; without Wi-Fi there is no wireless debugging.
        assertFalse(reads(mode = StartMode.WIRED))
        assertFalse(reads(onWifi = false))
    }
}
