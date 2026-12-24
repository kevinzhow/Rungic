package com.rungic.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// The helper's adb session runs only these fixed shell commands, never a line from outside.
// covers: desktop.rungic-helper/E2
class FixedCommandTest {
    // The launcher's status line as docs/126 §4 shows it (services job, 0df37ab0).
    private val wiredStatus = """{"running":true,"supervisor":11288,"grant":"wired","starter":"host-a","since":"2026-12-23T04:33:56Z",""" +
        """"apk":"/data/local/tmp/rungic/services.apk","services":{"calls":{"ok":true,"pid":11305}},"log":"/data/local/tmp/rungic/launcher.log"}"""

    @Test
    fun exitStatusIsReadBackFromTheLastLine() {
        val result = CommandResult.parse("$wiredStatus\nexit=0\n")
        assertEquals(wiredStatus, result.output)
        assertEquals(0, result.exitStatus)
    }

    @Test
    fun statusSaysWhoStartedTheServicesAndSinceWhen() {
        val status = ServicesStatus.parse(CommandResult.parse("$wiredStatus\nexit=0\n"))
        assertTrue(status.answering)
        assertEquals("wired", status.grant)
        assertEquals("host-a", status.starter)
        assertEquals(1798000436000L, status.since)
        assertEquals(RungicServices.APK, status.apk)
    }

    @Test
    fun servicesThatDoNotAllAnswerOrNeverStartedAreNotAnswering() {
        val notAll = ServicesStatus.parse(CommandResult.parse("$wiredStatus\nexit=1\n"))
        assertTrue(notAll.running)
        assertFalse(notAll.answering)
        val never = ServicesStatus.parse(CommandResult.parse("""{"running":false}""" + "\nexit=4\n"))
        assertFalse(never.running)
        assertEquals(4, never.exitStatus)
        val cut = ServicesStatus.parse(CommandResult.parse("""{"running":tr"""))
        assertNull(cut.exitStatus)
        assertFalse(cut.answering)
    }

    @Test
    fun grantsNameOnlyTheHelperItself() {
        assertEquals("pm grant com.rungic.helper android.permission.WRITE_SECURE_SETTINGS", FixedCommand.GRANT_SECURE_SETTINGS.line)
        assertEquals("pm revoke com.rungic.helper android.permission.WRITE_SECURE_SETTINGS", FixedCommand.REVOKE_SECURE_SETTINGS.line)
    }

    @Test
    fun theLauncherRunsFromTheOneSharedApkPathUnderTheHelpersName() {
        val launcher = "CLASSPATH=/data/local/tmp/rungic/services.apk app_process / com.rungic.services.Launcher"
        assertEquals("$launcher start wireless rungic-helper", FixedCommand.SERVICES_START.line)
        assertEquals("$launcher status", FixedCommand.SERVICES_STATUS.line)
        assertEquals("$launcher stop", FixedCommand.SERVICES_STOP.line)
        assertEquals("$launcher token", FixedCommand.SERVICES_TOKEN.line)
    }

    @Test
    fun everyCommandIsAShellServiceThatReportsItsExitStatus() {
        for (command in FixedCommand.entries) {
            assertTrue(command.destination, command.destination.startsWith("shell:"))
            assertTrue(command.destination, command.destination.endsWith("; echo exit=\$?"))
        }
    }

    @Test
    fun theUploadTakesExactlyTheBuiltApkAndRenamesItOnlyWhenItsHashMatches() {
        val line = FixedUpload.SERVICES_APK.line
        assertTrue(line, line.startsWith("mkdir -p -m 700 /data/local/tmp/rungic && " +
            "head -c ${BuildConfig.SERVICES_APK_SIZE} > /data/local/tmp/rungic/services.apk.helper && "))
        assertTrue(line, line.contains("= ${BuildConfig.SERVICES_APK_SHA256} ] && mv -f "))
        assertTrue(FixedUpload.SERVICES_APK.destination.startsWith("exec:"))
    }
}
