// SPDX-License-Identifier: MIT
package com.rungic.telephony;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** The calls of Android's precise call state as InCallBridge lists them, for the call backend as
 * Android shell (docs/126 §2.1). Per SIM Android gives the state of its ringing, foreground and
 * background call; this keeps an id with a call when it is answered (ringing to foreground), held
 * (foreground to background) or taken back, maps the state to android.telecom.Call's numbers and
 * gives it the number Android's call-state broadcast (or a dial from here) named. The states do not
 * say which call is which, so with two calls the ids can be a guess (a waiting call answered while
 * the other one ends reads as the waiting call refused): refuse() then lets nothing act on one. Plain Java (tests/CallSlotsTest runs without Android). */
final class CallSlots {
    // android.telephony.PreciseCallState
    static final int IDLE=0, ACTIVE=1, HOLDING=2, DIALING=3, ALERTING=4, INCOMING=5, WAITING=6,
            DISCONNECTED=7, DISCONNECTING=8, INCOMING_SETUP=9;
    // android.telecom.Call (what InCallBridge reports and the gateway reads)
    static final int CALL_DIALING=1, CALL_RINGING=2, CALL_HOLDING=3, CALL_ACTIVE=4, CALL_DISCONNECTING=10;
    // android.telephony.TelephonyManager call states (the broadcast)
    static final int STATE_IDLE=0, STATE_RINGING=1, STATE_OFFHOOK=2;
    private static final int RINGING=0, FOREGROUND=1, BACKGROUND=2;

    static final class Call {
        final String id;
        int state;
        String number="";
        Call(String id) { this.id=id; }
    }

    private final Map<Integer,Call[]> bySim=new LinkedHashMap<>();
    /** Numbers named before their call showed (the broadcast and the precise state come apart). */
    private String ringingNumber, offhookNumber;

    /** android.telecom.Call's state for a precise call state; -1: no call. */
    static int telecom(int precise) {
        switch(precise) {
            case INCOMING: case WAITING: case INCOMING_SETUP: return CALL_RINGING;
            case DIALING: case ALERTING: return CALL_DIALING;
            case ACTIVE: return CALL_ACTIVE;
            case HOLDING: return CALL_HOLDING;
            case DISCONNECTING: return CALL_DISCONNECTING;
            default: return -1;                                   // idle, disconnected, not valid
        }
    }

    /** One SIM's precise call state. */
    synchronized void update(int sim,int ringing,int foreground,int background) {
        Call[] old=bySim.containsKey(sim)?bySim.get(sim):new Call[3];
        int[] state={telecom(ringing),telecom(foreground),telecom(background)};
        Call[] next=new Call[3], freed=new Call[3];
        for(int slot=0;slot<3;slot++) {
            if(old[slot]==null)continue;
            if(state[slot]>=0)next[slot]=old[slot];else freed[slot]=old[slot];
        }
        if(state[RINGING]<0 && old[RINGING]!=null && old[BACKGROUND]==null && old[FOREGROUND]!=null
                && state[FOREGROUND]>=0 && state[BACKGROUND]>=0) {   // a waiting call answered, the other held
            next[BACKGROUND]=old[FOREGROUND];next[FOREGROUND]=old[RINGING];freed[RINGING]=null;
        }
        move(freed,next,state,FOREGROUND,RINGING,BACKGROUND);    // answered, or taken back from hold
        move(freed,next,state,BACKGROUND,FOREGROUND,-1);         // held
        boolean any=false;
        for(int slot=0;slot<3;slot++) {
            if(state[slot]<0)continue;
            if(next[slot]==null) {
                next[slot]=new Call(UUID.randomUUID().toString());
                if(slot==RINGING && ringingNumber!=null) { next[slot].number=ringingNumber;ringingNumber=null; }
                if(slot==FOREGROUND && offhookNumber!=null) { next[slot].number=offhookNumber;offhookNumber=null; }
            }
            next[slot].state=state[slot];
            any=true;
        }
        if(any)bySim.put(sim,next);else bySim.remove(sim);
    }

    private static void move(Call[] freed,Call[] next,int[] state,int to,int first,int second) {
        if(state[to]<0 || next[to]!=null)return;
        for(int from:new int[]{first,second}) {
            if(from>=0 && freed[from]!=null) { next[to]=freed[from];freed[from]=null;return; }
        }
    }

    /** Android's call-state broadcast: ringing names the caller, off-hook the call that went off hook
     * (dialled or answered), idle ends what was waiting for a call. */
    synchronized void broadcast(int state,String number) {
        if(state==STATE_IDLE) { ringingNumber=offhookNumber=null;return; }
        if(number==null || number.isEmpty())return;
        if(state==STATE_RINGING && !name(RINGING,number))ringingNumber=number;
        if(state==STATE_OFFHOOK && !name(FOREGROUND,number))offhookNumber=number;
    }

    /** A dial from here: its number for the call that comes. */
    synchronized void dialed(String number) {
        if(!name(FOREGROUND,number))offhookNumber=number;
    }

    /** Gives the number to the call in `slot` that has none; whether a call there has it now. */
    private boolean name(int slot,String number) {
        for(Call[] calls:bySim.values()) {
            Call call=calls[slot];
            if(call==null || !(call.number.isEmpty() || call.number.equals(number)))continue;
            call.number=number;
            return true;
        }
        return false;
    }

    synchronized List<Call> calls() {
        List<Call> out=new ArrayList<>();
        for(Call[] calls:bySim.values())for(Call call:calls)if(call!=null)out.add(call);
        return out;
    }

    synchronized Call find(String id) {
        for(Call call:calls())if(call.id.equals(id))return call;
        return null;
    }

    /** Why `op` (answer, hangup) may not act on call `id`, or null. TelecomManager answers the
     * ringing call and ends the ringing call, else the foreground one: only one call makes that
     * the call asked for. */
    synchronized String refuse(String op,String id) {
        Call call=find(id);
        if(call==null)return "stale-call";
        List<Call> all=calls();
        if(op.equals("answer")) {
            if(call.state!=CALL_RINGING)return "not-ringing";
            int ringing=0;
            for(Call c:all)if(c.state==CALL_RINGING)ringing++;
            return ringing==1?null:"multiple-calls";
        }
        if(op.equals("hangup"))return all.size()==1?null:"multiple-calls";
        return "unknown-operation";
    }
}
