// SPDX-License-Identifier: MIT
package com.rungic.telephony;

import android.content.Context;
import android.media.AudioManager;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.telecom.TelecomManager;
import android.telephony.PhoneStateListener;
import android.telephony.PreciseCallState;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;

/** InCallBridge's part of the call backend when it runs as Android shell (docs/126 §2.1), in its own
 * process: app_process cannot be an InCallService. The calls come from Telephony's callbacks (each
 * SIM's precise call state, READ_PRECISE_PHONE_STATE, a system API: compiled against the declaration
 * in android/app/stubs; the caller's number from the call-state
 * broadcast, READ_CALL_LOG) through CallSlots; answer and hang-up are TelecomManager's
 * acceptRingingCall and endCall (ANSWER_PHONE_CALLS); the microphone lease is AudioManager's mute
 * (MODIFY_AUDIO_SETTINGS), written down in LEASE so that a backend that dies holding it gives the
 * microphone back when it starts again. Takes InCallBridge's requests (CallProtocol) and answers as
 * it does. DTMF: the checks InCallBridge makes; CallDaemon plays the tone into the uplink (Dtmf). */
final class ShellCalls {
    static final String LEASE="mute-lease";                 // in the backend's state directory (cwd)
    private static final int LISTEN_PRECISE_CALL_STATE=0x00000800;  // PhoneStateListener's, a system API
    private final TelecomManager telecom;
    private final AudioManager audio;
    private final TelephonyManager phone;
    private final CallSlots slots=new CallSlots();
    private final Handler main=new Handler(Looper.getMainLooper());
    /** The listeners, held here: Telephony's binder stub keeps only a WeakReference to a
     * PhoneStateListener (AOSP PhoneStateListener.IPhoneStateListenerStub), so one nobody holds is
     * collected and its calls stop while it stays registered. X70 2026-12-23: listed at 10:45Z, then
     * no call listed from 12:02Z on in the same process (the gateway's log, 12:53Z and 12:59Z). */
    private final List<PhoneStateListener> listeners=new ArrayList<>();
    private volatile boolean precise;
    private String leaseId,leaseCall;
    private boolean beforeMute;
    private long leaseUntil;
    private final Runnable watchdog=new Runnable() { public void run() {
        synchronized(ShellCalls.this) {
            if(leaseId!=null && (SystemClock.elapsedRealtime()>leaseUntil || slots.find(leaseCall)==null))releaseLease();
        }
        main.postDelayed(this,500);
    }};

    ShellCalls(Context context,TelecomManager telecom,AudioManager audio) {
        this.telecom=telecom;this.audio=audio;
        phone=context.getSystemService(TelephonyManager.class);
        restoreLease(audio);
        PhoneStateListener coarse=new PhoneStateListener(context.getMainExecutor()) {
            @Override public void onCallStateChanged(int state,String number) {
                slots.broadcast(state,number);
                if(!precise)slots.update(-1,state==CallSlots.STATE_RINGING?CallSlots.INCOMING:CallSlots.IDLE,
                        state==CallSlots.STATE_OFFHOOK?CallSlots.ACTIVE:CallSlots.IDLE,CallSlots.IDLE);
            }
        };
        listeners.add(coarse);
        phone.listen(coarse,PhoneStateListener.LISTEN_CALL_STATE);
        precise=true;
        try {
            List<SubscriptionInfo> sims=context.getSystemService(SubscriptionManager.class).getActiveSubscriptionInfoList();
            if(sims==null || sims.isEmpty())listen(context,phone,-1);
            else for(SubscriptionInfo sim:sims)listen(context,phone.createForSubscriptionId(sim.getSubscriptionId()),sim.getSubscriptionId());
        } catch(SecurityException e) {
            precise=false;                                      // off-hook then reads as active
        }
        main.post(watchdog);
    }

    private void listen(Context context,TelephonyManager manager,int sim) {
        PhoneStateListener listener=new PhoneStateListener(context.getMainExecutor()) {
            // Overrides PhoneStateListener's system API, absent from android.jar: no @Override.
            public void onPreciseCallStateChanged(PreciseCallState state) {
                slots.update(sim,state.getRingingCallState(),state.getForegroundCallState(),state.getBackgroundCallState());
            }
        };
        listeners.add(listener);                            // before listen(): a SecurityException leaves it unused
        manager.listen(listener,LISTEN_PRECISE_CALL_STATE);
    }

    void dialed(String number) { slots.dialed(number); }

    synchronized JSONObject request(JSONObject r) throws Exception {
        String op=r.getString("op");
        if(op.equals("status"))return status();
        String id=r.getString("id");
        CallSlots.Call call=slots.find(id);
        if(call==null || call.state==CallSlots.CALL_DISCONNECTING)return error("stale-call");
        if(!call.number.isEmpty() && phone.isEmergencyNumber(call.number))return error("use-system-emergency-dialer");
        switch(op) {
            case "hangup": case "answer": {
                String refused=slots.refuse(op,id);
                if(refused!=null)return error(refused);
                if(op.equals("answer"))telecom.acceptRingingCall();
                else if(!telecom.endCall())return error("call-operation-failed");
                break;
            }
            case "lease-acquire":
                if(slots.calls().size()!=1 || call.state!=CallSlots.CALL_ACTIVE || leaseId!=null)return error("audio-lease-unavailable");
                beforeMute=audio.isMicrophoneMute();
                Files.write(new File(LEASE).toPath(),Boolean.toString(beforeMute).getBytes(StandardCharsets.UTF_8));
                leaseId=r.getString("lease");leaseCall=id;leaseUntil=SystemClock.elapsedRealtime()+4000;
                audio.setMicrophoneMute(true);
                break;
            case "lease-renew":
                if(!r.getString("lease").equals(leaseId) || !id.equals(leaseCall))return error("audio-lease-expired");
                leaseUntil=SystemClock.elapsedRealtime()+4000;
                break;
            case "lease-release":
                if(r.getString("lease").equals(leaseId) && id.equals(leaseCall))releaseLease();
                break;
            case "mute":
                if(slots.calls().size()!=1)return error("multiple-calls");
                audio.setMicrophoneMute(r.getBoolean("muted"));
                break;
            case "dtmf":
                if(call.state!=CallSlots.CALL_ACTIVE || !r.getString("digit").matches("[0-9*#]"))return error("invalid-dtmf");
                break;
            default: return error("unknown-operation");
        }
        return new JSONObject().put("accepted",true);
    }

    private JSONObject status() throws Exception {
        JSONArray list=new JSONArray();
        for(CallSlots.Call call:slots.calls()) {
            list.put(new JSONObject().put("id",call.id).put("state",call.state).put("number",call.number)
                    .put("emergency",!call.number.isEmpty() && phone.isEmergencyNumber(call.number)));
        }
        return new JSONObject().put("calls",list).put("muted",audio.isMicrophoneMute())
                .put("callStates",precise?"precise":"coarse");
    }

    private void releaseLease() {
        if(leaseId==null)return;
        audio.setMicrophoneMute(beforeMute);
        new File(LEASE).delete();
        leaseId=null;leaseCall=null;
    }

    /** A lease left by a backend that ended without releasing it: the microphone as it was. */
    static void restoreLease(AudioManager audio) {
        File lease=new File(LEASE);
        try {
            if(!lease.exists())return;
            audio.setMicrophoneMute(Boolean.parseBoolean(new String(Files.readAllBytes(lease.toPath()),StandardCharsets.UTF_8).trim()));
            lease.delete();
        } catch(Exception ignored) {}
    }

    private static JSONObject error(String reason) throws Exception {
        return new JSONObject().put("error",reason).put("reason",reason);
    }
}
