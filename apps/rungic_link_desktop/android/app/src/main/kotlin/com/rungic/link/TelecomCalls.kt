package com.rungic.link

import android.net.Uri
import android.os.SystemClock
import android.telecom.DisconnectCause
import android.util.Log
import androidx.core.telecom.CallAttributesCompat
import androidx.core.telecom.CallControlResult
import androidx.core.telecom.CallControlScope
import androidx.core.telecom.CallEndpointCompat
import androidx.core.telecom.CallsManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex

/**
 * The phone's calls in Android's own call system (Telecom), through Jetpack core-telecom's
 * CallsManager with self-managed calls: the Android counterpart of ios/Runner/CallKitCalls.swift
 * (https://developer.android.com/develop/connectivity/telecom/voip-app/telecom). Flutter's
 * CallCenter stays the one state machine; it reports the live calls after every change (`calls`)
 * and [CallPlan] decides what Telecom is told. What Telecom gives back:
 *
 * - answer and hang up from a Bluetooth or wired headset, a watch or a car (onAnswer,
 *   onDisconnect), back to Flutter as the notification buttons' `answer` and `hangup`;
 * - a SIM call answered during a Link call holds it (onSetInactive): the call's sound goes back to
 *   the Rungic phone (`release`) and the call leaves Telecom; a Link call answered during a SIM
 *   call holds the SIM call (Telecom does that when it answers ours);
 * - the call's audio route (earpiece, speaker, headset), which the 扬声器 switch asks Telecom for
 *   instead of AudioManager.setCommunicationDevice, as the docs require while Telecom has the call.
 *
 * Telecom shows nothing for a self-managed call: the ringing call is the CallStyle notification
 * with its full-screen call screen (LinkNotifications, posted here now rather than by Flutter), a
 * call in progress is LinkService's notification in CallStyle (phoneCall). Without Telecom (the
 * device has none, or registering failed) the notifications are the same and nothing else happens.
 */
class TelecomCalls(private val app: LinkApplication) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val plan = CallPlan()
    private val manager: CallsManager? = try {
        CallsManager(app).also { it.registerAppWithTelecom(CallsManager.CAPABILITY_BASELINE) }
    } catch (e: Exception) {
        Log.w(TAG, "no Telecom for Link's calls: $e")
        null
    }

    /** Telecom adds one call at a time (CallsManager.addCall). */
    private val adding = Mutex()

    private class Session(val call: CallPlan.Call) {
        var control: CallControlScope? = null
        var ended = false
        var endpoints: List<CallEndpointCompat> = emptyList()
        val later = mutableListOf<suspend CallControlScope.() -> Unit>()
    }

    private val sessions = HashMap<String, Session>()

    /** Whether Telecom is routing a call's sound (CallAudio then leaves the audio mode alone). */
    val ownsAudio: Boolean get() = manager != null && plan.anyHere

    /** The newest list, for the call in progress's notification. */
    private var listed: Map<String, CallPlan.Call> = emptyMap()

    val available: Boolean get() = manager != null

    /** Flutter's `calls`. */
    fun report(calls: List<CallPlan.Call>) {
        listed = calls.associateBy { it.id }
        for (step in plan.report(calls, SystemClock.elapsedRealtime())) {
            when (step) {
                is CallPlan.Step.Ring -> {
                    // With several phones paired, which phone rings (as the Dart notification on a Mac and CallKit say).
                    val title = step.call.phone?.let { "来电 · $it" } ?: "来电"
                    app.notifications.notify(notificationId(step.id), "call", title, shownNumber(step.call.number), mapOf("call" to step.id))
                    add(step.call, CallAttributesCompat.DIRECTION_INCOMING, answer = false)
                }
                is CallPlan.Step.Place -> {
                    inCall(step.call)
                    add(step.call, CallAttributesCompat.DIRECTION_OUTGOING, answer = false, active = step.call.active)
                }
                is CallPlan.Step.TakeHere -> {
                    inCall(step.call)
                    add(step.call, CallAttributesCompat.DIRECTION_INCOMING, answer = true)
                }
                is CallPlan.Step.Answer -> {
                    // Answered in the app (its 接听, or a call taken over while it rang).
                    app.notifications.cancel(notificationId(step.id))
                    listed[step.id]?.let(::inCall)
                    control(step.id) { answered(step.id, answer(CallAttributesCompat.CALL_TYPE_AUDIO_CALL)) }
                }
                is CallPlan.Step.Connected -> control(step.id) { result(step.id, "setActive", setActive()) }
                is CallPlan.Step.Ended -> {
                    finish(step.id, when (step.why) {
                        CallPlan.End.MISSED -> DisconnectCause.MISSED
                        CallPlan.End.REMOTE -> DisconnectCause.REMOTE
                        CallPlan.End.ELSEWHERE, CallPlan.End.LOCAL -> DisconnectCause.LOCAL
                    }, rangUnanswered = !step.wasHere)
                }
            }
        }
    }

    /**
     * The notification's 接听 (through MainActivity): Telecom answers first, so a SIM call in
     * progress is held; then Flutter answers on the phone ([forward]). A call Telecom does not
     * have goes straight to Flutter; one Telecom cannot answer (a SIM call that cannot be held)
     * stays ringing and the person is told.
     */
    fun pressAnswer(callId: String, forward: () -> Unit) {
        val session = sessions[callId]
        if (manager == null || session == null || !plan.showing(callId)) return forward()
        plan.answeredOutside(callId, SystemClock.elapsedRealtime())
        app.notifications.cancel(notificationId(callId))
        inCall(session.call)
        control(callId) {
            when (val result = answer(CallAttributesCompat.CALL_TYPE_AUDIO_CALL)) {
                is CallControlResult.Success -> forward()
                is CallControlResult.Error -> {
                    Log.w(TAG, "Telecom would not answer $callId: ${result.errorCode}")
                    // The SIM call stays; the Link call is left to the app's own screen.
                    plan.refuse(callId)
                    disconnect(DisconnectCause(DisconnectCause.LOCAL))
                    sessions.remove(callId)
                    LinkService.setCall(app, null)
                    app.notifications.notify("call-busy-$callId", "other", "没有接听",
                                             "这台设备上正在通话，Link 的来电没有接起来。要接，先挂断那通电话，再在 Rungic Link 里接听。",
                                             emptyMap())
                }
            }
        }
    }

    /** The notification's 挂断 (or 拒接): off Telecom now; Flutter hangs up on the phone. */
    fun pressHangUp(callId: String) {
        val unanswered = plan.endedHere(callId) ?: return
        finish(callId, if (unanswered) DisconnectCause.REJECTED else DisconnectCause.LOCAL, rangUnanswered = unanswered)
    }

    /** The 扬声器 switch while Telecom routes the call: true once asked, null when Telecom has no
     * call here (CallAudio then routes it itself). */
    fun setSpeaker(on: Boolean): Boolean? {
        if (!ownsAudio) return null
        val session = sessions.values.firstOrNull { it.control != null && !it.ended } ?: return null
        val index = Endpoints.pick(session.endpoints.map { it.type }, on) ?: return false
        val endpoint = session.endpoints[index]
        control(session.call.id) { result(session.call.id, "endpoint ${endpoint.type}", requestEndpointChange(endpoint)) }
        return true
    }

    private fun add(call: CallPlan.Call, direction: Int, answer: Boolean, active: Boolean = false) {
        val calls = manager ?: return
        val session = Session(call)
        sessions[call.id] = session
        val name = shownNumber(call.number)
        val attributes = CallAttributesCompat(
            displayName = name,
            address = Uri.fromParts("tel", call.number.ifEmpty { name }, null),
            direction = direction,
            callType = CallAttributesCompat.CALL_TYPE_AUDIO_CALL,
            // Holding is how Telecom makes room for a SIM call: the sound goes back to the phone.
            callCapabilities = CallAttributesCompat.SUPPORTS_SET_INACTIVE,
            // The Rungic phone keeps the call log; a second entry here would call back through
            // this device (Android 16.1+ only; ignored before).
            isLogExcluded = true,
        )
        scope.launch {
            adding.lock()
            var unlocked = false
            try {
                calls.addCall(
                    attributes,
                    onAnswer = { _ -> fromTelecom(call.id, "answer") },
                    onDisconnect = { _ -> fromTelecom(call.id, "hangup") },
                    onSetActive = { fromTelecom(call.id, "takeOver") },
                    onSetInactive = { fromTelecom(call.id, "release") },
                ) {
                    adding.unlock()
                    unlocked = true
                    session.control = this
                    launch { availableEndpoints.collect { session.endpoints = it } }
                    launch { currentCallEndpoint.collect { Log.i(TAG, "call ${call.id} sound on ${it.name} (${it.type})") } }
                    launch {
                        if (session.ended) {
                            disconnect(DisconnectCause(DisconnectCause.LOCAL))
                            return@launch
                        }
                        if (answer) answered(call.id, answer(CallAttributesCompat.CALL_TYPE_AUDIO_CALL))
                        if (active) result(call.id, "setActive", setActive())
                        val waiting = session.later.toList()
                        session.later.clear()
                        for (step in waiting) step()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Telecom did not take call ${call.id}: $e")
                plan.refuse(call.id)
            } finally {
                if (!unlocked) adding.unlock()
                if (sessions[call.id] === session) sessions.remove(call.id)
            }
        }
    }

    /** Runs [step] on [callId]'s Telecom call now, or once Telecom has added it. */
    private fun control(callId: String, step: suspend CallControlScope.() -> Unit) {
        val session = sessions[callId] ?: return
        val control = session.control
        if (control == null) session.later += step else control.launch { control.step() }
    }

    private fun finish(callId: String, cause: Int, rangUnanswered: Boolean) {
        app.notifications.cancel(notificationId(callId))
        if (rangUnanswered) app.callEnded()
        val session = sessions.remove(callId)
        if (!plan.anyHere) LinkService.setCall(app, null)
        session ?: return
        session.ended = true
        val control = session.control ?: return
        control.launch { result(callId, "disconnect", control.disconnect(DisconnectCause(cause))) }
    }

    /**
     * Telecom asks on behalf of a headset, a watch, the system (a SIM call): Flutter decides, as
     * for a notification's button. Hold must leave the microphone and the speaker before the
     * callback returns, so the call's audio stops here at once; Flutter then gives the sound back.
     */
    private fun fromTelecom(callId: String, action: String) {
        Log.i(TAG, "Telecom: $action $callId")
        val now = SystemClock.elapsedRealtime()
        when (action) {
            "answer" -> {
                plan.answeredOutside(callId, now)
                app.notifications.cancel(notificationId(callId))
                sessions[callId]?.let { inCall(it.call) }
            }
            "hangup" -> {
                // Only for a call Telecom still had from us (not one this side already ended).
                val unanswered = plan.endedHere(callId) ?: return
                sessions.remove(callId)?.ended = true
                app.notifications.cancel(notificationId(callId))
                if (unanswered) app.callEnded()
                if (!plan.anyHere) LinkService.setCall(app, null)
            }
            "release" -> app.native.stopCallAudio()
        }
        app.native.notificationAction(notificationId(callId), action, null, mapOf("call" to callId))
    }

    private fun answered(callId: String, result: CallControlResult) = result(callId, "answer", result)

    private fun result(callId: String, what: String, result: CallControlResult) {
        if (result is CallControlResult.Error) Log.w(TAG, "$what on $callId: error ${result.errorCode}")
    }

    /** LinkService's notification becomes the call in progress (CallStyle, phoneCall). */
    private fun inCall(call: CallPlan.Call) {
        LinkService.setCall(app, LinkService.OngoingCall(call.id, shownNumber(call.number), notificationId(call.id)))
    }

    private fun shownNumber(number: String) = number.ifEmpty { "未知号码" }

    companion object {
        private const val TAG = "rl-telecom"

        /** The ringing notification's id: what Flutter used (`call-<id>`) when it posted it. */
        fun notificationId(callId: String) = "call-$callId"
    }
}
