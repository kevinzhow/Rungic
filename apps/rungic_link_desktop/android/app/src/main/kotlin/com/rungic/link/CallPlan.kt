package com.rungic.link

/**
 * Which of the phone's calls Android's Telecom should know about, and what to tell it, decided
 * from Flutter's `calls` list (CallCenter.notifyListeners -> NativeBridge.reportCalls). Plain logic,
 * no Android calls, so the JVM tests (android/app/src/test) run it; TelecomCalls carries the steps
 * out with core-telecom. The call state machine itself stays in Dart (CallCenter): this only
 * follows it, as ios/Runner/CallKitCalls.swift does for CallKit, push parts included.
 *
 * A call is on Telecom exactly while it rings here or its sound is here (`here`: dialled here,
 * answered here, or taken over): Telecom then routes its sound, holds it for a SIM call and lets a
 * headset answer or end it. A call the phone handles by itself is not on Telecom, and one leaves
 * it when its sound goes back to the phone or it was answered on the phone.
 *
 * A call announced by a push while the link was down (docs/125, [pushed]) rings before Flutter has
 * connected, as on iOS: it is confirmed once Flutter, connected again, lists it; until then
 * answering and hanging up wait ([hold]), and after [pushWaitMs] without a confirmation the call
 * ends as failed ([expire]). Only a list read after the push (`seen`) may end it: one read before
 * does not have it yet.
 */
class CallPlan(private val settleMs: Long = SETTLE_MS, private val pushWaitMs: Long = PUSH_WAIT_MS) {
    /** One call from Flutter's list: only live calls are listed. [phone]: with several phones
     * paired, the name of the phone it is on (the ringing notification says it); null with one. */
    data class Call(val id: String, val number: String, val state: String, val incoming: Boolean, val here: Boolean,
                    val phone: String? = null) {
        val ringing: Boolean get() = state == "ringing"
        val active: Boolean get() = state == "active"
    }

    enum class End {
        /** Rang here and stopped without being answered anywhere. */
        MISSED,

        /** Over on the phone (the other side hung up, or it failed). */
        REMOTE,

        /** Still going on the phone, but its sound is no longer here (given back, or answered on
         * the phone itself). */
        ELSEWHERE,

        /** Hung up or refused here. */
        LOCAL,
    }

    sealed interface Step {
        val id: String

        /** A new incoming call rings: add it to Telecom (incoming) and show it. [numberUnknown]: a
         * pushed call whose sealed payload could not be opened (the screen says 来电 until the
         * phone's list gives the number, as CallKitCalls); otherwise [Call.number] is the number. */
        data class Ring(val call: Call, val numberUnknown: Boolean = false) : Step { override val id get() = call.id }

        /** A pushed call the phone lists: its number as the phone gives it; [answered] here already.
         * [phone]: with several phones paired, the phone's name from the list (a push names no
         * phone, so the call rang without it, as CallKitCalls.confirm). */
        data class Confirmed(override val id: String, val number: String, val answered: Boolean,
                             val phone: String? = null) : Step

        /** A pushed call not confirmed in time: ended as failed, the person is told. */
        data class PushFailed(override val id: String, val wasHere: Boolean) : Step

        /** A press that waited for the link ([hold]): send it to Flutter now. */
        data class Send(override val id: String, val action: String) : Step

        /** Dialled here: add it to Telecom (outgoing). */
        data class Place(val call: Call) : Step { override val id get() = call.id }

        /** An incoming call taken here before Telecom saw it ring: add it and answer it at once. */
        data class TakeHere(val call: Call) : Step { override val id get() = call.id }

        /** Answered in the app: Telecom's call follows. */
        data class Answer(override val id: String) : Step

        /** A call dialled here connected: Telecom's call goes active. */
        data class Connected(override val id: String) : Step

        /** [wasHere]: its sound was here (answered or dialled here), so it did not just ring. */
        data class Ended(override val id: String, val why: End, val wasHere: Boolean) : Step
    }

    private class Shown(val incoming: Boolean) {
        var answered = false
        var answeredAt = 0L
        var connected = false
        /** Announced by push number [pushSeq] (the `pushWake` `seq`) and not yet listed; 0: not pending. */
        var pushSeq = 0
        var pushedAt = 0L
        /** The number shown; null: not known yet (a push that could not be opened). */
        var number: String? = null
        val here: Boolean get() = answered || !incoming
        val pending: Boolean get() = pushSeq != 0
    }

    private class Press(val id: String, val action: String, val at: Long)

    /** Presses on a pushed call before the link was back: sent once Flutter lists the call. */
    private val queued = mutableListOf<Press>()
    private var pushes = 0

    private val shown = LinkedHashMap<String, Shown>()

    /** Calls Telecom would not take, or ended here: not added again while the phone still lists them. */
    private val refused = HashSet<String>()

    /** Whether [id] is on Telecom. */
    fun showing(id: String): Boolean = shown.containsKey(id)

    /** Whether a call on Telecom has its sound here (answered or dialled here): Telecom routes it. */
    val anyHere: Boolean get() = shown.values.any { it.here }

    /** Whether [id] was announced by a push and is not confirmed yet. */
    fun pending(id: String): Boolean = shown[id]?.pending == true

    /**
     * Flutter's list after a change; [now] in milliseconds. [online]: the link is up, so held
     * presses can go out. [seen]: the newest push the list was asked for after.
     */
    fun report(calls: List<Call>, now: Long, online: Boolean = true, seen: Int = 0): List<Step> {
        val steps = mutableListOf<Step>()
        val live = calls.associateBy { it.id }
        // A call turned down before the link was back stays refused until its hang-up has gone out.
        refused.retainAll { it in live || queued.any { press -> press.id == it } }
        for ((id, entry) in shown.entries.toList()) {
            val call = live[id]
            if (entry.pending) {
                if (online && call != null) {
                    entry.pushSeq = 0
                    if (entry.answered) entry.answeredAt = now      // the answer reaches the phone only now
                    if (call.number != entry.number || call.phone != null) {
                        steps += Step.Confirmed(id, call.number, entry.answered, call.phone)
                    }
                    entry.number = call.number
                } else if (online && call == null && seen >= entry.pushSeq) {
                    shown.remove(id)                                 // over before the link was back
                    steps += Step.Ended(id, End.REMOTE, entry.here)
                }
                continue
            }
            if (call == null) {
                shown.remove(id)
                val missed = entry.incoming && !entry.answered
                steps += Step.Ended(id, if (missed) End.MISSED else End.REMOTE, entry.here)
                continue
            }
            // Answered here: the sound is claimed once the phone says the call connected; until
            // then (a few hundred ms) the call is not yet `here`.
            val settling = entry.answered && now - entry.answeredAt < settleMs
            if (!call.here && !call.ringing && !settling) {
                shown.remove(id)
                steps += Step.Ended(id, End.ELSEWHERE, entry.here)
            }
        }
        for (call in calls) {
            if (call.id in refused) continue
            val entry = shown[call.id]
            if (entry != null && entry.pending) continue
            if (entry != null) {
                if (entry.incoming && call.here && !entry.answered) {
                    entry.answered = true
                    entry.answeredAt = now
                    steps += Step.Answer(call.id)
                }
                if (!entry.incoming && call.active && !entry.connected) {
                    entry.connected = true
                    steps += Step.Connected(call.id)
                }
                continue
            }
            when {
                call.ringing && call.incoming && !call.here -> {
                    shown[call.id] = Shown(incoming = true)
                    steps += Step.Ring(call)
                }
                call.here && !call.incoming -> {
                    shown[call.id] = Shown(incoming = false).also { it.connected = call.active }
                    steps += Step.Place(call)
                }
                call.here -> {
                    shown[call.id] = Shown(incoming = true).also { it.answered = true; it.answeredAt = now }
                    steps += Step.TakeHere(call)
                }
            }
        }
        if (online) {
            queued.removeAll { now - it.at > PRESS_KEEP_MS }
            val ready = queued.filter { it.id in live && shown[it.id]?.pending != true }
            queued.removeAll(ready)
            ready.forEach { steps += Step.Send(it.id, it.action) }
        }
        return steps
    }

    /**
     * A push announced call [id] ([number] from the sealed payload, null when it could not be
     * opened). Returns the push's number (`seq`) and the [Step.Ring] when the call is new here; a
     * call already shown, or turned down here, does not ring again.
     */
    fun pushed(id: String, number: String?, now: Long): Pair<Int, Step.Ring?> {
        pushes += 1
        if (id.isEmpty() || id in refused || id in shown) return pushes to null
        shown[id] = Shown(incoming = true).also {
            it.pushSeq = pushes
            it.pushedAt = now
            it.number = number
        }
        return pushes to Step.Ring(Call(id, number ?: "", "ringing", incoming = true, here = false), numberUnknown = number == null)
    }

    /** Pushed calls still not confirmed [pushWaitMs] after their push: they end as failed. */
    fun expire(now: Long): List<Step> {
        val steps = mutableListOf<Step>()
        for ((id, entry) in shown.entries.toList()) {
            if (!entry.pending || now - entry.pushedAt < pushWaitMs) continue
            shown.remove(id)
            queued.removeAll { it.id == id }
            steps += Step.PushFailed(id, entry.here)
        }
        return steps
    }

    /**
     * A press for Flutter ([action] `answer` or `hangup`) on [id], asked before the press changes
     * the plan ([endedHere]): true when the call is still pending and the press waits for the link
     * (a later [report] gives it as [Step.Send]); false when it goes to Flutter now. A hang-up
     * replaces a waiting answer.
     */
    fun hold(id: String, action: String, now: Long): Boolean {
        if (shown[id]?.pending != true) return false
        if (action == "hangup") queued.removeAll { it.id == id }
        queued += Press(id, action, now)
        return true
    }

    /**
     * Answered on Telecom's side (the notification's 接听, a headset, a watch) before Flutter knows:
     * no [Step.Answer] follows. False when [id] is not on Telecom.
     */
    fun answeredOutside(id: String, now: Long): Boolean {
        val entry = shown[id] ?: return false
        entry.answered = true
        entry.answeredAt = now
        return true
    }

    /**
     * Hung up or refused here, or Telecom ended it (a headset, or a SIM call that could not wait):
     * gone from Telecom and not added again. Returns whether it rang unanswered, or null when it
     * was not on Telecom.
     */
    fun endedHere(id: String): Boolean? {
        refused += id
        val entry = shown.remove(id) ?: return null
        return entry.incoming && !entry.answered
    }

    /** Telecom would not add [id] (too many calls, or it refused): left to the app's own screen. */
    fun refuse(id: String) {
        shown.remove(id)
        refused += id
    }

    /** Telecom forgot everything (its service died): add what is still live again. */
    fun reset() {
        shown.clear()
        refused.clear()
        queued.clear()
    }

    companion object {
        /** After an answer, how long a call may still be listed without its sound here. */
        const val SETTLE_MS = 5000L

        /** How long a pushed call waits for the link before it ends as failed (docs/125 §6.3). */
        const val PUSH_WAIT_MS = 10_000L

        /** How long a press on a pushed call waits for the link. */
        const val PRESS_KEEP_MS = 60_000L

        /** Flutter's `calls` arguments, as NativeBridge.reportCalls sends them. */
        fun parse(list: List<*>?): List<Call> = list.orEmpty().mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            val id = map["id"] as? String ?: return@mapNotNull null
            Call(
                id = id,
                number = map["number"] as? String ?: "",
                state = map["state"] as? String ?: "",
                incoming = map["incoming"] as? Boolean ?: true,
                here = map["here"] as? Boolean ?: false,
                phone = map["phone"] as? String,
            )
        }
    }
}

/**
 * Which call endpoint the 扬声器 switch asks Telecom for: the speaker when on; when off a Bluetooth
 * headset, then a wired one, then the earpiece (what Android picks for a call by itself). Types
 * are CallEndpointCompat.TYPE_*; returns the index in [available], or null when none fits.
 */
object Endpoints {
    const val EARPIECE = 1
    const val BLUETOOTH = 2
    const val WIRED_HEADSET = 3
    const val SPEAKER = 4

    fun pick(available: List<Int>, speaker: Boolean): Int? {
        val order = if (speaker) listOf(SPEAKER) else listOf(BLUETOOTH, WIRED_HEADSET, EARPIECE)
        for (type in order) available.indexOf(type).takeIf { it >= 0 }?.let { return it }
        return null
    }
}
