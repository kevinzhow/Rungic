package com.rungic.helper.gateway

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Always-open pairing's state (Kevin 2026-12-23, A): a confirm request from the gateway to its end
// (paired, 不一致 here, the gateway's failed, 60 s here, the 网关连接 going), one at a time, and the
// pause after three in a row with when it ends.
class PairingDeskTest {
    private var now = 1_000_000L
    private val desk = PairingDesk { now }

    private fun confirm(id: Int, computer: String = "c$id", code: String = "615027") = JSONObject(
        """{"event":"confirm","request":$id,"name":"我的 MacBook","platform":"macos","computerId":"$computer",
           "code":"$code","grants":["sms","calls","android"],"expires":${now + 60_000}}""")

    @Test
    fun aRequestWaitsWithItsDigitsThenPairs() {
        assertTrue(desk.event(confirm(3)))
        val r = desk.state().request!!
        assertEquals(3, r.id)
        assertEquals("615027", r.code)
        assertEquals("macos", r.platform)
        assertEquals(listOf("sms", "calls", "android"), r.grants)
        assertFalse(r.accepted)
        assertTrue(desk.accept(3))
        assertTrue(desk.state().request!!.accepted)
        assertFalse("一致 counts once", desk.accept(3))
        assertTrue(desk.event(JSONObject("""{"event":"paired","name":"我的 MacBook","computerId":"c3"}""")))
        assertNull(desk.state().request)
        assertEquals(PairingDesk.End.PAIRED, desk.state().outcome!!.end)
        assertTrue(desk.clearOutcome())
        assertNull(desk.state().outcome)
    }

    @Test
    fun declineEndsItHereAndTheGatewaysFailedAfterwardsChangesNothing() {
        desk.event(confirm(4))
        assertTrue(desk.decline(4))
        assertEquals(PairingDesk.End.DECLINED, desk.state().outcome!!.end)
        assertFalse(desk.event(JSONObject("""{"event":"failed","name":"我的 MacBook","computerId":"c4"}""")))
        assertEquals(PairingDesk.End.DECLINED, desk.state().outcome!!.end)
        assertFalse("a stale 不一致", desk.decline(4))
    }

    @Test
    fun theComputersRefusalOrTheGatewaysTimeoutIsFailed() {
        desk.event(confirm(5))
        assertTrue(desk.event(JSONObject("""{"event":"failed","name":"我的 MacBook","computerId":"c5"}""")))
        assertEquals(PairingDesk.End.FAILED, desk.state().outcome!!.end)
    }

    @Test
    fun aSupersededRequestsLateFailedLeavesTheNewerOneOfTheSameComputer() {
        desk.event(confirm(8, computer = "c"))
        desk.event(confirm(9, computer = "c"))
        assertFalse(desk.event(JSONObject(
            """{"event":"failed","request":8,"name":"我的 MacBook","computerId":"c","reason":"superseded"}""")))
        assertEquals(9, desk.state().request!!.id)
        assertTrue(desk.event(JSONObject(
            """{"event":"failed","request":9,"name":"我的 MacBook","computerId":"c","reason":"rejected"}""")))
        assertEquals(PairingDesk.End.FAILED, desk.state().outcome!!.end)
        assertEquals(9, desk.state().outcome!!.request)
    }

    @Test
    fun nothingWithinSixtySecondsAndALittleMoreIsTimeout() {
        desk.event(confirm(6))
        now += PairingDesk.REQUEST_MS
        assertFalse("the gateway's failed normally comes first", desk.expire())
        now += PairingDesk.GRACE_MS
        assertTrue(desk.expire())
        assertEquals(PairingDesk.End.TIMEOUT, desk.state().outcome!!.end)
        assertNull(desk.state().request)
    }

    @Test
    fun theSameRequestAgainKeepsItsClockAndItsYes() {
        desk.event(confirm(7))
        desk.accept(7)
        val until = desk.state().request!!.until
        now += 10_000
        desk.event(confirm(7))
        assertEquals(until, desk.state().request!!.until)
        assertTrue(desk.state().request!!.accepted)
    }

    @Test
    fun aNewRequestReplacesTheOutcomeShown() {
        desk.event(confirm(8))
        desk.decline(8)
        desk.event(confirm(9))
        assertNull(desk.state().outcome)
        assertEquals(9, desk.state().request!!.id)
    }

    @Test
    fun junkConfirmsAreIgnored() {
        assertFalse(desk.event(confirm(1, code = "12345")))
        assertFalse(desk.event(JSONObject("""{"event":"confirm","code":"615027"}""")))
        assertNull(desk.state().request)
    }

    @Test
    fun theLinkGoingDropsTheRequestAndForgetsThePause() {
        desk.pairing(JSONObject("""{"state":"paused","until":${now + 600_000}}"""))
        desk.event(confirm(10))
        assertTrue(desk.linkDown())
        assertEquals(PairingDesk.End.DROPPED, desk.state().outcome!!.end)
        assertEquals(PairingDesk.Gate.UNKNOWN, desk.state().gate)
        assertNull(desk.state().pausedUntil)
    }

    @Test
    fun aNewControlConnectionsHelloEndsWhatWaitedOnTheOldOne() {
        desk.event(confirm(11))
        assertTrue(desk.pairing(JSONObject("""{"event":"pairing","hello":true,"state":"open"}""")))
        assertEquals(PairingDesk.End.DROPPED, desk.state().outcome!!.end)
        assertEquals(PairingDesk.Gate.OPEN, desk.state().gate)
        // A plain pairing event leaves a request alone.
        desk.event(confirm(12))
        desk.event(JSONObject("""{"event":"pairing","state":"open"}"""))
        assertEquals(12, desk.state().request!!.id)
    }

    @Test
    fun pausedUntilShowsTillItsTimeThenOpen() {
        val until = now + 600_000
        assertTrue(desk.event(JSONObject("""{"event":"pairing","state":"paused","until":$until}""")))
        assertEquals(PairingDesk.Gate.PAUSED, desk.state().gate)
        assertEquals(until, desk.state().pausedUntil)
        assertEquals("paused", desk.toMap()["gate"])
        assertEquals(until, desk.toMap()["until"])
        now = until
        assertEquals("the time is up before the gateway's event", PairingDesk.Gate.OPEN, desk.state().gate)
        assertNull(desk.state().pausedUntil)
        // 恢复配对's answer.
        now = until - 1
        assertTrue(desk.pairing(JSONObject("""{"state":"open"}""")))
        assertEquals(PairingDesk.Gate.OPEN, desk.state().gate)
    }

    @Test
    fun aRefusedConfirmEndsItAsFailed() {
        desk.event(confirm(13))
        desk.accept(13)
        assertTrue(desk.refused(13))
        assertEquals(PairingDesk.End.FAILED, desk.state().outcome!!.end)
        assertFalse(desk.refused(13))
    }

    @Test
    fun aPairingThePhoneNeverSawShowsOnlyIfItPaired() {
        assertFalse(desk.event(JSONObject("""{"event":"failed","name":"Pixel","computerId":"x"}""")))
        assertTrue(desk.event(JSONObject("""{"event":"paired","name":"Pixel","computerId":"x"}""")))
        assertEquals("Pixel", desk.state().outcome!!.name)
    }

    /** org.json as Android has it: optString gives "null" for a JSON null (the JVM's gives ""). */
    private class AndroidJson(json: String) : JSONObject(json) {
        override fun optString(key: String): String = opt(key)?.toString() ?: ""
        override fun optString(key: String, defaultValue: String): String = opt(key)?.toString() ?: defaultValue
    }

    @Test
    fun aPeerThatNeverConnectedHasNoAddressNotNull() {
        // X70 2026-12-23 13:02Z: "host-b，null · 不在线": link.peers' lastPath was null.
        val p = AndroidJson("""{"id":"ab","name":"host-b","platform":"linux","grants":["sms",null,"calls"],"lastPath":null,
            |"lastSeen":null,"online":false}""".trimMargin().replace("\n", ""))
        assertEquals("the stand-in reads as Android's does", "null", p.optString("lastPath"))
        val peer = pairedPeer(p)
        assertNull(peer["lastPath"])
        assertEquals("host-b", peer["name"])
        assertEquals("linux", peer["platform"])
        assertEquals(listOf("sms", "calls"), peer["grants"])
        assertNull(peer["lastSeen"])
        assertEquals(false, peer["online"])
    }

    @Test
    fun aConfirmWithNullsShowsNoNull() {
        assertTrue(desk.event(AndroidJson("""{"event":"confirm","request":2,"name":null,"platform":null,"computerId":null,
            |"code":"615027","grants":["sms"]}""".trimMargin().replace("\n", ""))))
        val r = desk.state().request!!
        assertEquals("", r.name)
        assertNull(r.platform)
        assertNull(r.computerId)
    }

    @Test
    fun theMapThePagesRead() {
        desk.pairing(JSONObject("""{"state":"open"}"""))
        desk.event(confirm(14))
        val m = desk.toMap()
        assertEquals("open", m["gate"])
        @Suppress("UNCHECKED_CAST")
        val r = m["request"] as Map<String, Any?>
        assertEquals(14, r["id"])
        assertEquals("615027", r["code"])
        assertEquals(false, r["accepted"])
        assertNull(m["outcome"])
    }
}
