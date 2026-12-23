package com.rungic.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Pushes on Android (docs/125, LinkPush): opening what the gateway sealed, reading the relay's FCM
// data messages, and the pushed call's way through CallPlan, as iOS's CallKitCalls.

private val KEY = ByteArray(32) { it.toByte() }
private val DEVICE = "e".repeat(64)
private val SECRET = PushSecret(DEVICE, KEY)

// Sealed by agent/workspace/rungic_link/push.py `seal` (key 00..1f, device e×64, fixed nonces).
private const val SEALED_CALL = "AAAAAAAAAAAAAAAAdZ7bq9hO5s8qkokXKR+pqeJyZWsYsVAN/UKDmR7IqIADIaHEl7dKdX8="
private const val SEALED_NAMED_TEXT = "AAECAwQFBgcICQoLPCCwaaqI4CGtY66+hNxNT6/2pUCVAyteAkfHY5/B5yiF+QRwR26Tf9QlmXUnpx8L32BQuHj6g/he4wgjONLC3sAM9krj4RZRLGSGTs3hb4VdqPNCVIXY8xhoGCXrRlEsR9oksP9TFRP7IH6OoGS4Nc6bqQ=="
private const val SEALED_TEXT = "AQEBAQEBAQEBAQEBDOGDRwfoSlz0dlYoLl5i6OlCr/nl5m6o0eEnzvVg3B2M9AM7xKx6AiVY7gZ5NVSmSalsMOta+VQR"

// covers: desktop.rungic-link-push/E6
class PushSealTest {
    @Test
    fun opensWhatTheGatewaySealedWithItsKeyAndDeviceOnly() {
        assertEquals("""{"number": "13800138000"}""", String(PushSeal.open(SEALED_CALL, SECRET)!!, Charsets.UTF_8))
        assertNull(PushSeal.open(SEALED_CALL, PushSecret("f".repeat(64), KEY)))           // another device
        assertNull(PushSeal.open(SEALED_CALL, PushSecret(DEVICE, ByteArray(32))))         // another key
        val damaged = SEALED_CALL.replaceRange(20, 21, if (SEALED_CALL[20] == 'A') "B" else "A")
        assertNull(PushSeal.open(damaged, SECRET))
        assertNull(PushSeal.open("not base64!", SECRET))
    }

    @Test
    fun aSecretIsKeptAsDeviceAndKeyAndANewOneIsRandom() {
        val again = PushSecret.decode(SECRET.encoded())!!
        assertEquals(DEVICE, again.device)
        assertTrue(again.key.contentEquals(KEY))
        assertNull(PushSecret.decode("x:AAAA"))
        assertNull(PushSecret.decode(null))
        val a = PushSecret.create(DEVICE)
        val b = PushSecret.create(DEVICE)
        assertEquals(32, a.key.size)
        assertFalse(a.key.contentEquals(b.key))
    }
}

// covers: desktop.rungic-link-push/E6
class PushMessagesTest {
    private fun data(vararg pairs: Pair<String, String>) = mapOf("v" to "1", *pairs)

    @Test
    fun aCallPushGivesItsIdAndTheNumberWhenItOpens() {
        assertEquals(PushMessage.Call("in-7", "13800138000"),
                     PushMessages.read(data("kind" to "call", "call" to "in-7", "sealed" to SEALED_CALL), SECRET))
        // No key yet, or another key: it still rings, with 来电 until the phone gives the number.
        assertEquals(PushMessage.Call("in-7", null), PushMessages.read(data("kind" to "call", "call" to "in-7", "sealed" to SEALED_CALL), null))
        assertEquals(PushMessage.Call("in-7", null), PushMessages.read(data("kind" to "call", "call" to "in-7"), SECRET))
    }

    @Test
    fun aTextIsShownAsTheIPhoneShowsIt() {
        // A contact: the name as title, the number under it (iOS: title and subtitle).
        assertEquals(PushMessage.Text("招商银行", "95555", "您的验证码是 731905"),
                     PushMessages.read(data("kind" to "sms", "count" to "1", "sealed" to SEALED_NAMED_TEXT), SECRET))
        assertEquals(PushMessage.Text("106900", null, "hi"),
                     PushMessages.read(data("kind" to "sms", "count" to "1", "sealed" to SEALED_TEXT), SECRET))
        // Cannot be opened: what the relay sends iOS.
        assertEquals(PushMessage.Text("Rungic Link", null, "新短信"),
                     PushMessages.read(data("kind" to "sms", "count" to "1", "sealed" to SEALED_TEXT), PushSecret(DEVICE, ByteArray(32))))
        assertEquals(PushMessage.Text("Rungic Link", null, "3 条新短信"), PushMessages.read(data("kind" to "sms", "count" to "3"), SECRET))
    }

    @Test
    fun anotherVersionOrKindIsNotUnderstood() {
        assertEquals(PushMessage.Unknown, PushMessages.read(mapOf("v" to "2", "kind" to "call", "call" to "c"), SECRET))
        assertEquals(PushMessage.Unknown, PushMessages.read(data("kind" to "mms"), SECRET))
    }

    @Test
    fun tokensAreMaskedInTheLog() {
        assertEquals("dQw4w9…Fx-_9x", LinkPush.mask("dQw4w9WgXcQ:APA91bFx-_9x"))
        assertEquals("…", LinkPush.mask("short"))
    }
}

// covers: desktop.rungic-link-push/E6 desktop.rungic-link-android-client/E7
class PushedCallTest {
    private fun ringing(id: String, number: String = "10086") = CallPlan.Call(id, number, "ringing", incoming = true, here = false)

    @Test
    fun aPushedCallRingsAtOnceAndIsConfirmedByAListAfterThePush() {
        val plan = CallPlan()
        val (seq, ring) = plan.pushed("in-7", null, now = 0)
        assertEquals(1, seq)
        assertEquals(CallPlan.Step.Ring(CallPlan.Call("in-7", "", "ringing", incoming = true, here = false), numberUnknown = true), ring)
        assertTrue(plan.pending("in-7"))
        // An old list (offline, or read before the push) neither confirms nor ends it.
        assertEquals(emptyList<CallPlan.Step>(), plan.report(emptyList(), 100, online = false, seen = 0))
        assertEquals(emptyList<CallPlan.Step>(), plan.report(emptyList(), 200, online = true, seen = 0))
        assertTrue(plan.pending("in-7"))
        // Listed: confirmed with the phone's number; from now on like any call.
        assertEquals(listOf(CallPlan.Step.Confirmed("in-7", "10086", answered = false)),
                     plan.report(listOf(ringing("in-7")), 300, online = true, seen = 1))
        assertFalse(plan.pending("in-7"))
        assertEquals(listOf(CallPlan.Step.Ended("in-7", CallPlan.End.MISSED, false)), plan.report(emptyList(), 400))
    }

    // covers: desktop.rungic-link-mac/E10
    @Test
    fun withSeveralPhonesAPushedCallNamesItsPhoneOnceTheListDoes() {
        // A push names no phone (docs/125 §7): it rings without one, as CallKitCalls; the list's
        // `phone` comes with the confirmation even when the number is the same.
        val plan = CallPlan()
        val (_, ring) = plan.pushed("in-7", "10086", 0)
        assertNull(ring?.call?.phone)
        assertEquals(listOf(CallPlan.Step.Confirmed("in-7", "10086", answered = false, phone = "Pixel 9")),
                     plan.report(listOf(ringing("in-7").copy(phone = "Pixel 9")), 100, online = true, seen = 1))
    }

    @Test
    fun aPushedCallTheListAfterThePushDoesNotHaveEndedOnThePhone() {
        val plan = CallPlan()
        plan.pushed("in-7", "10086", 0)
        assertEquals(listOf(CallPlan.Step.Ended("in-7", CallPlan.End.REMOTE, false)), plan.report(emptyList(), 100, online = true, seen = 1))
    }

    @Test
    fun withoutTheLinkInTenSecondsItFails() {
        val plan = CallPlan()
        plan.pushed("in-7", "10086", 0)
        assertEquals(emptyList<CallPlan.Step>(), plan.expire(9_999))
        assertEquals(listOf(CallPlan.Step.PushFailed("in-7", false)), plan.expire(10_000))
        assertFalse(plan.showing("in-7"))
    }

    @Test
    fun aCallAlreadyRingingOrTurnedDownDoesNotRingAgain() {
        val plan = CallPlan()
        plan.report(listOf(ringing("c1")), 0)
        assertEquals(1 to null, plan.pushed("c1", "10086", 0))
        plan.endedHere("c1")
        assertEquals(2 to null, plan.pushed("c1", "10086", 0))
        assertEquals(3 to null, plan.pushed("", null, 0))
    }

    @Test
    fun aHiddenNumberIsKnownToBeEmptyNotUnknown() {
        // As CallKitCalls: a payload that opened with an empty number shows 未知号码 at once, and a
        // push that could not be opened shows 来电 until the list gives 未知号码 (a Confirmed step).
        val plan = CallPlan()
        val (_, known) = plan.pushed("in-1", "", 0)
        assertEquals(false, known?.numberUnknown)
        assertEquals(emptyList<CallPlan.Step>(), plan.report(listOf(ringing("in-1", "")), 100, online = true, seen = 1))
        val (_, unknown) = plan.pushed("in-2", null, 200)
        assertEquals(true, unknown?.numberUnknown)
        assertEquals(listOf(CallPlan.Step.Confirmed("in-2", "", answered = false)),
            plan.report(listOf(ringing("in-1", ""), ringing("in-2", "")), 300, online = true, seen = 2))
    }

    @Test
    fun anAnswerBeforeTheLinkIsBackGoesOutOnceThePhoneListsTheCall() {
        val plan = CallPlan()
        plan.pushed("in-7", null, 0)                 // the push could not be opened: the list gives the number
        plan.answeredOutside("in-7", 1_000)
        assertTrue(plan.hold("in-7", "answer", 1_000))
        val steps = plan.report(listOf(ringing("in-7")), 4_000, online = true, seen = 1)
        assertEquals(listOf(CallPlan.Step.Confirmed("in-7", "10086", answered = true), CallPlan.Step.Send("in-7", "answer")), steps)
        // The answer reaches the phone only now: settling counts from the confirmation.
        assertEquals(emptyList<CallPlan.Step>(), plan.report(listOf(CallPlan.Call("in-7", "10086", "active", true, false)), 8_000))
        // A press on a confirmed call is not held.
        assertFalse(plan.hold("in-7", "hangup", 8_000))
    }

    @Test
    fun aHangUpBeforeTheLinkIsBackReplacesTheAnswerAndKeepsTheCallOffTelecom() {
        val plan = CallPlan()
        plan.pushed("in-7", "10086", 0)
        assertTrue(plan.hold("in-7", "answer", 100))
        assertTrue(plan.hold("in-7", "hangup", 200))
        assertEquals(true, plan.endedHere("in-7"))
        assertEquals(listOf(CallPlan.Step.Send("in-7", "hangup")), plan.report(listOf(ringing("in-7")), 300, online = true, seen = 1))
        // Refused while the phone still lists it.
        assertEquals(emptyList<CallPlan.Step>(), plan.report(listOf(ringing("in-7")), 400))
    }

    @Test
    fun heldPressesAreDroppedAfterAMinute() {
        val plan = CallPlan()
        plan.pushed("in-7", "10086", 0)
        plan.hold("in-7", "hangup", 0)
        plan.endedHere("in-7")
        assertEquals(emptyList<CallPlan.Step>(), plan.report(listOf(ringing("in-7")), 61_000, online = true, seen = 1))
    }
}
