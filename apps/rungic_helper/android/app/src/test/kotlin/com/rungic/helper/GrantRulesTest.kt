package com.rungic.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

// What a wired host is told before it starts the 本机服务, and when the helper starts them itself.
// covers: desktop.rungic-helper/E5 desktop.rungic-helper/E7
class GrantRulesTest {
    @Test
    fun aHostMayStartUnlessTheUserSaidOtherwise() {
        assertEquals(WiredAnswer.OK, GrantRules.wiredStart(StartMode.AUTO, stoppedByUser = false, hostRefused = false))
        assertEquals(WiredAnswer.OK, GrantRules.wiredStart(StartMode.WIRED, stoppedByUser = false, hostRefused = false))
        assertEquals(WiredAnswer.WIRELESS_ONLY, GrantRules.wiredStart(StartMode.WIRELESS, stoppedByUser = false, hostRefused = false))
        assertEquals(WiredAnswer.HOST_REFUSED, GrantRules.wiredStart(StartMode.AUTO, stoppedByUser = false, hostRefused = true))
    }

    @Test
    fun afterStopNothingStartsTheServices() {
        for (mode in StartMode.entries) {
            assertEquals(WiredAnswer.STOPPED_BY_USER, GrantRules.wiredStart(mode, stoppedByUser = true, hostRefused = false))
            assertFalse(GrantRules.wirelessStart(mode, stoppedByUser = true))
        }
    }

    @Test
    fun wiredOnlyNeverStartsByWirelessAuthorization() {
        assertFalse(GrantRules.wirelessStart(StartMode.WIRED, stoppedByUser = false))
        assertTrue(GrantRules.wirelessStart(StartMode.AUTO, stoppedByUser = false))
        assertTrue(GrantRules.wirelessStart(StartMode.WIRELESS, stoppedByUser = false))
    }

    @Test
    fun startModesReadBackFromTheirCodesAndDefaultToAuto() {
        for (mode in StartMode.entries) assertEquals(mode, StartMode.of(mode.code))
        assertEquals(StartMode.AUTO, StartMode.of(null))
        assertEquals(StartMode.AUTO, StartMode.of("usb"))
    }

    @Test
    fun aRegisteredHostThatStoppedItsHeartbeatIsShownAsSilent() {
        val now = 1_000_000_000L
        val quiet = now - GrantRules.WIRED_SILENT_MS - 1
        assertTrue(GrantRules.wiredSilent(plugged = true, StartMode.AUTO, registered = true, lastHeartbeatAt = quiet, now = now))
        assertTrue(GrantRules.wiredSilent(plugged = true, StartMode.WIRED, registered = true, lastHeartbeatAt = 0, now = now))
        // A heartbeat within two minutes (the host sends one every 60 s).
        assertFalse(GrantRules.wiredSilent(plugged = true, StartMode.AUTO, registered = true, lastHeartbeatAt = now - 61_000, now = now))
        // Not plugged in, 只用无线授权, or no registered host: nothing to say.
        assertFalse(GrantRules.wiredSilent(plugged = false, StartMode.AUTO, registered = true, lastHeartbeatAt = quiet, now = now))
        assertFalse(GrantRules.wiredSilent(plugged = true, StartMode.WIRELESS, registered = true, lastHeartbeatAt = quiet, now = now))
        assertFalse(GrantRules.wiredSilent(plugged = true, StartMode.AUTO, registered = false, lastHeartbeatAt = quiet, now = now))
    }

    @Test
    fun onlyShellOrRootHandOverTheServicesToken() {
        val token = "q3Jb0E8rZ2kV1xYwT5uN7mA9cL4dH6fG0iP2sR8tUeW" // 43 base64url characters, like Token.java's
        assertTrue(GrantRules.acceptsServicesToken(2000, token))
        assertTrue(GrantRules.acceptsServicesToken(0, token))
        // Any app (here Appine's or the helper's own uid) is refused, and so is anything not base64url.
        assertFalse(GrantRules.acceptsServicesToken(10234, token))
        assertFalse(GrantRules.acceptsServicesToken(1000, token))
        for (bad in listOf(null, "", "short", "has space in it 0123456789", "a;b".repeat(10), "a".repeat(257))) {
            assertFalse(bad, GrantRules.acceptsServicesToken(2000, bad))
        }
    }

    @Test
    fun theHelperKeepsOnlyATokenFromWhatTheLauncherPrints() {
        // Read with `Launcher token` when no start handed it over (helper force-stopped, docs/126 §10).
        val printed = "q3Jb0E8rZ2kV1xYwT5uN7mA9cL4dH6fG0iP2sR8tUeW\n"
        assertTrue(GrantRules.servicesToken(printed.trim()))
        assertFalse(GrantRules.servicesToken(printed))
        // `token` before any start says so (exit 4): that is no token.
        assertFalse(GrantRules.servicesToken("no token yet: start the services first"))
        assertFalse(GrantRules.servicesToken(""))
    }

    @Test
    fun theHelperReplacesOnlyItsOwnCopyOfTheServicesApk() {
        val bundled = "5251f4b2"
        // Nothing there yet, or the copy an older helper build put there: the bundled one goes on.
        assertTrue(GrantRules.putsServicesApk("", bundled, null))
        assertTrue(GrantRules.putsServicesApk("9d8cf7dc", bundled, "9d8cf7dc"))
        // The same build is there already.
        assertFalse(GrantRules.putsServicesApk(bundled, bundled, bundled))
        // A wired host or the services build put another one there: it stays, it may be newer.
        assertFalse(GrantRules.putsServicesApk("3164da51", bundled, null))
        assertFalse(GrantRules.putsServicesApk("3164da51", bundled, "9d8cf7dc"))
    }

    @Test
    fun hostNamesArePlainAndShort() {
        assertTrue(GrantRules.validHostName("host-a"))
        assertTrue(GrantRules.validHostName("host-B2.local"))
        for (bad in listOf(null, "", "-host", "y z", "host-a;reboot", "a".repeat(65))) assertFalse(bad, GrantRules.validHostName(bad))
    }

    // gateway_id (Kevin 2026-12-23, D): the follower on the gateway's host asks which gateway
    // identity this helper is registered with; nothing unless registered.
    @Test
    fun gatewayIdOnlyWhenRegisteredAndOnlyAHexId() {
        val id = "ab".repeat(32)
        assertEquals(id, GrantRules.gatewayId(registered = true, identityId = id))
        assertEquals(null, GrantRules.gatewayId(registered = false, identityId = id))
        assertEquals(null, GrantRules.gatewayId(registered = true, identityId = null))
        assertEquals(null, GrantRules.gatewayId(registered = true, identityId = "AB".repeat(32)))
        assertEquals(null, GrantRules.gatewayId(registered = true, identityId = "ab".repeat(31)))
    }
}
