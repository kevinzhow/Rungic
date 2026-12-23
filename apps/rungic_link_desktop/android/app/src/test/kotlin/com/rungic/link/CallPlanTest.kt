package com.rungic.link

import com.rungic.link.CallPlan.Call
import com.rungic.link.CallPlan.End
import com.rungic.link.CallPlan.Step
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// covers: desktop.rungic-link-android-client/E7
class CallPlanTest {
    private val plan = CallPlan()
    private fun ringing(id: String = "c1", here: Boolean = false) = Call(id, "10086", "ringing", incoming = true, here = here)
    private fun active(id: String = "c1", here: Boolean = true, incoming: Boolean = true) = Call(id, "10086", "active", incoming, here)

    // covers: desktop.rungic-link-mac/E10
    @Test fun theListNamesThePhoneOnlyWhenSeveralArePaired() {
        val calls = CallPlan.parse(listOf(
            mapOf("id" to "c1", "number" to "10086", "state" to "ringing", "incoming" to true, "here" to false),
            mapOf("id" to "bb22bb22:c1", "number" to "10010", "state" to "ringing", "incoming" to true, "here" to false, "phone" to "Pixel 9"),
        ))
        assertEquals(listOf(null, "Pixel 9"), calls.map { it.phone })
        assertEquals(listOf(Step.Ring(calls[0]), Step.Ring(calls[1])), plan.report(calls, 0))
    }

    @Test fun aRingingCallIsAddedOnceAndMissedWhenItStops() {
        assertEquals(listOf(Step.Ring(ringing())), plan.report(listOf(ringing()), 0))
        assertEquals(emptyList<Step>(), plan.report(listOf(ringing()), 10))
        assertEquals(listOf(Step.Ended("c1", End.MISSED, wasHere = false)), plan.report(emptyList(), 20))
        assertFalse(plan.anyHere)
    }

    @Test fun answeredInTheAppTelecomFollowsAndTheCallEndsRemotely() {
        plan.report(listOf(ringing()), 0)
        assertEquals(listOf(Step.Answer("c1")), plan.report(listOf(ringing(here = true)), 100))
        assertTrue(plan.anyHere)
        // The phone says it connected, the sound is here: nothing more for Telecom.
        assertEquals(emptyList<Step>(), plan.report(listOf(active()), 400))
        assertEquals(listOf(Step.Ended("c1", End.REMOTE, wasHere = true)), plan.report(emptyList(), 9000))
    }

    @Test fun answeredOnTelecomsSideNoSecondAnswer() {
        plan.report(listOf(ringing()), 0)
        assertTrue(plan.answeredOutside("c1", 50))
        assertEquals(emptyList<Step>(), plan.report(listOf(ringing(here = true)), 100))
        assertFalse(plan.answeredOutside("other", 50))
    }

    @Test fun answeredHereButNotYetClaimedIsGivenTimeThenEndsAsElsewhere() {
        plan.report(listOf(ringing()), 0)
        plan.answeredOutside("c1", 0)
        // Connected on the phone a moment before Dart says the sound is here: still settling.
        assertEquals(emptyList<Step>(), plan.report(listOf(active(here = false)), 1000))
        assertEquals(listOf(Step.Ended("c1", End.ELSEWHERE, wasHere = true)),
                     plan.report(listOf(active(here = false)), CallPlan.SETTLE_MS + 1))
    }

    @Test fun answeredOnThePhoneItselfLeavesTelecom() {
        plan.report(listOf(ringing()), 0)
        assertEquals(listOf(Step.Ended("c1", End.ELSEWHERE, wasHere = false)), plan.report(listOf(active(here = false)), 100))
        // And is not added again while the phone has it.
        assertEquals(emptyList<Step>(), plan.report(listOf(active(here = false)), 200))
    }

    @Test fun aSoundGivenBackToThePhoneLeavesTelecomAndATakeOverBringsItBack() {
        plan.report(listOf(active(here = true)), 0)          // taken over before Telecom saw it ring
        assertEquals(listOf(Step.Ended("c1", End.ELSEWHERE, wasHere = true)),
                     plan.report(listOf(active(here = false)), CallPlan.SETTLE_MS + 10))
        assertEquals(listOf(Step.TakeHere(active())), plan.report(listOf(active()), CallPlan.SETTLE_MS + 20))
    }

    @Test fun dialledHereIsPlacedThenConnected() {
        val dialing = Call("c2", "10010", "dialing", incoming = false, here = true)
        assertEquals(listOf(Step.Place(dialing)), plan.report(listOf(dialing), 0))
        assertTrue(plan.anyHere)
        assertEquals(listOf(Step.Connected("c2")), plan.report(listOf(dialing.copy(state = "active")), 10))
        assertEquals(emptyList<Step>(), plan.report(listOf(dialing.copy(state = "active")), 20))
        assertEquals(listOf(Step.Ended("c2", End.REMOTE, wasHere = true)), plan.report(emptyList(), 30))
    }

    @Test fun aCallDialledOnThePhoneItselfIsNotOnTelecom() {
        assertEquals(emptyList<Step>(), plan.report(listOf(Call("c3", "1", "dialing", incoming = false, here = false)), 0))
    }

    @Test fun hungUpHereIsGoneAndNotAddedAgain() {
        plan.report(listOf(ringing()), 0)
        assertEquals(true, plan.endedHere("c1"))
        assertEquals(emptyList<Step>(), plan.report(listOf(ringing()), 10))
        assertNull(plan.endedHere("c1"))
        // Once the phone no longer lists it, the id may be used again.
        plan.report(emptyList(), 20)
        assertEquals(listOf(Step.Ring(ringing())), plan.report(listOf(ringing()), 30))
    }

    @Test fun aRefusedCallStaysWithTheAppsScreen() {
        plan.report(listOf(ringing()), 0)
        plan.refuse("c1")
        assertFalse(plan.showing("c1"))
        assertEquals(emptyList<Step>(), plan.report(listOf(ringing(here = true)), 10))
    }

    @Test fun parsesFlutterCallsSkippingWhatIsNotACall() {
        val calls = CallPlan.parse(listOf(
            mapOf("id" to "c1", "number" to "10086", "state" to "ringing", "incoming" to true, "here" to false),
            mapOf("number" to "no id"),
            "nonsense",
            mapOf("id" to "c2"),
        ))
        assertEquals(listOf(ringing(), Call("c2", "", "", incoming = true, here = false)), calls)
        assertEquals(emptyList<Call>(), CallPlan.parse(null))
    }
}

// covers: desktop.rungic-link-android-client/E7
class EndpointsTest {
    @Test fun speakerWhenOn() = assertEquals(1, Endpoints.pick(listOf(Endpoints.EARPIECE, Endpoints.SPEAKER), speaker = true))

    @Test fun offPrefersAHeadsetOverTheEarpiece() {
        val all = listOf(Endpoints.EARPIECE, Endpoints.SPEAKER, Endpoints.WIRED_HEADSET, Endpoints.BLUETOOTH)
        assertEquals(3, Endpoints.pick(all, speaker = false))
        assertEquals(2, Endpoints.pick(all.take(3), speaker = false))
        assertEquals(0, Endpoints.pick(all.take(2), speaker = false))
    }

    @Test fun nothingFits() = assertNull(Endpoints.pick(listOf(Endpoints.EARPIECE), speaker = true))
}

// covers: desktop.rungic-link-android-client/E8
class AutostartTest {
    @Test fun colorOsMiuiAndEmuiGetAPointer() {
        assertTrue(Autostart.pointer("OPPO", "OPPO")!!.contains("ColorOS"))
        assertTrue(Autostart.pointer("OnePlus", "OnePlus")!!.contains("ColorOS"))
        assertTrue(Autostart.pointer("Xiaomi", "Redmi")!!.contains("自启动"))
        assertTrue(Autostart.pointer("HUAWEI", "HUAWEI")!!.contains("启动管理"))
        assertTrue(Autostart.pointer("HONOR", "HONOR")!!.contains("MagicOS"))
    }

    @Test fun stockAndOthersGetNone() {
        assertNull(Autostart.pointer("Google", "google"))
        assertNull(Autostart.pointer("motorola", "motorola"))
    }
}

// covers: desktop.rungic-link-android-client/E8
class KeepTest {
    @Test fun pairedStateDecidesAndAnUnknownOneKeepsWhatWasKept() {
        assertTrue(PresenceText.keep(paired = true, online = false, wasKept = false))
        assertFalse(PresenceText.keep(paired = false, online = true, wasKept = true))
        assertTrue(PresenceText.keep(paired = null, online = false, wasKept = true))
    }
}
