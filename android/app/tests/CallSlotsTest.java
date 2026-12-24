package com.rungic.telephony;

import java.util.List;

/** The call list the call backend gives as Android shell (CallSlots): Android's precise call state
 * per SIM (ringing, foreground, background) and its call-state broadcast, as InCallBridge's list. */
public final class CallSlotsTest {
    static final int IDLE = CallSlots.IDLE, ACTIVE = CallSlots.ACTIVE, HOLDING = CallSlots.HOLDING,
            DIALING = CallSlots.DIALING, ALERTING = CallSlots.ALERTING, INCOMING = CallSlots.INCOMING,
            WAITING = CallSlots.WAITING, DISCONNECTING = CallSlots.DISCONNECTING;

    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    static CallSlots.Call only(CallSlots s) {
        List<CallSlots.Call> calls = s.calls();
        check(calls.size() == 1, "one call, not " + calls.size());
        return calls.get(0);
    }

    static CallSlots.Call in(CallSlots s, int state) {
        for (CallSlots.Call c : s.calls()) if (c.state == state) return c;
        throw new AssertionError("no call in state " + state);
    }

    // covers: desktop.rungic-link-nonroot/E3
    public static void main(String[] args) {
        // Incoming: the broadcast names the caller (before or after the precise state), the answer
        // keeps the id, the end empties the list.
        CallSlots s = new CallSlots();
        s.broadcast(CallSlots.STATE_RINGING, "10086");
        s.update(1, INCOMING, IDLE, IDLE);
        CallSlots.Call ringing = only(s);
        check(ringing.state == CallSlots.CALL_RINGING && ringing.number.equals("10086"), "ringing with the caller");
        check(s.refuse("answer", ringing.id) == null && s.refuse("hangup", ringing.id) == null, "one ringing call: both act");
        s.update(1, IDLE, ACTIVE, IDLE);
        s.broadcast(CallSlots.STATE_OFFHOOK, "10086");
        check(only(s).id.equals(ringing.id) && only(s).state == CallSlots.CALL_ACTIVE, "answered: same id, active");
        check(s.refuse("answer", ringing.id).equals("not-ringing"), "an active call is not answered");
        s.update(1, IDLE, DISCONNECTING, IDLE);
        check(only(s).state == CallSlots.CALL_DISCONNECTING, "disconnecting");
        s.update(1, IDLE, IDLE, IDLE);
        s.broadcast(CallSlots.STATE_IDLE, null);
        check(s.calls().isEmpty() && s.refuse("hangup", ringing.id).equals("stale-call"), "ended");

        // The precise state first, the broadcast after.
        s.update(1, INCOMING, IDLE, IDLE);
        s.broadcast(CallSlots.STATE_RINGING, "10010");
        check(only(s).number.equals("10010"), "named after it showed");
        s.update(1, IDLE, IDLE, IDLE);
        s.broadcast(CallSlots.STATE_IDLE, null);

        // Outgoing from here: dialing (and alerting) as Call.STATE_DIALING, then active; one id.
        s.dialed("13800000000");
        s.update(1, IDLE, DIALING, IDLE);
        CallSlots.Call out = only(s);
        check(out.state == CallSlots.CALL_DIALING && out.number.equals("13800000000"), "dialing with the number");
        s.update(1, IDLE, ALERTING, IDLE);
        s.update(1, IDLE, ACTIVE, IDLE);
        check(only(s).id.equals(out.id) && only(s).state == CallSlots.CALL_ACTIVE, "alerting, then answered: same id");
        // Held and taken back: the same id.
        s.update(1, IDLE, IDLE, HOLDING);
        check(only(s).id.equals(out.id) && only(s).state == CallSlots.CALL_HOLDING, "held: same id");
        s.update(1, IDLE, ACTIVE, IDLE);
        check(only(s).id.equals(out.id) && only(s).state == CallSlots.CALL_ACTIVE, "taken back: same id");

        // Call waiting: a second call rings; with two calls hang-up is refused, answering the one
        // ringing call is not. Answered, the first one held: the ids follow the calls.
        s.broadcast(CallSlots.STATE_RINGING, "10000");
        s.update(1, WAITING, ACTIVE, IDLE);
        CallSlots.Call waiting = in(s, CallSlots.CALL_RINGING);
        check(!waiting.id.equals(out.id) && waiting.number.equals("10000"), "the waiting call is new and named");
        check(s.refuse("hangup", out.id).equals("multiple-calls"), "two calls: no hang-up");
        check(s.refuse("answer", waiting.id) == null, "the one ringing call may be answered");
        s.update(1, IDLE, ACTIVE, HOLDING);
        check(in(s, CallSlots.CALL_ACTIVE).id.equals(waiting.id) && in(s, CallSlots.CALL_HOLDING).id.equals(out.id),
                "answered and held: ids follow the calls");
        s.update(1, IDLE, IDLE, IDLE);
        s.broadcast(CallSlots.STATE_IDLE, null);
        check(s.calls().isEmpty(), "both ended");

        // A call dialled on the phone itself: the off-hook broadcast names it.
        s.update(1, IDLE, DIALING, IDLE);
        s.broadcast(CallSlots.STATE_OFFHOOK, "95588");
        check(only(s).number.equals("95588"), "named by the off-hook broadcast");
        s.update(1, IDLE, IDLE, IDLE);
        // The idle broadcast drops a number no call took.
        s.broadcast(CallSlots.STATE_RINGING, "12345");
        s.broadcast(CallSlots.STATE_IDLE, null);
        s.update(1, INCOMING, IDLE, IDLE);
        check(only(s).number.isEmpty(), "no stale number");
        s.update(1, IDLE, IDLE, IDLE);

        // Two SIMs: one call on each; answering the ringing one is allowed, hanging up is not.
        s.update(1, IDLE, ACTIVE, IDLE);
        s.update(2, INCOMING, IDLE, IDLE);
        CallSlots.Call second = in(s, CallSlots.CALL_RINGING);
        check(s.calls().size() == 2 && s.refuse("answer", second.id) == null, "two SIMs: the ringing call may be answered");
        check(s.refuse("hangup", second.id).equals("multiple-calls") && s.refuse("dtmf", second.id).equals("unknown-operation"),
                "two SIMs: no hang-up; no other operation");
        System.out.println("CallSlotsTest: ok");
    }
}
