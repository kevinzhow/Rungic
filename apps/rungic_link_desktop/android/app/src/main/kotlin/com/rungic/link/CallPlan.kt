package com.rungic.link

/**
 * Which of the phone's calls Android's Telecom should know about, and what to tell it, decided
 * from Flutter's `calls` list (CallCenter.notifyListeners -> NativeBridge.reportCalls). Plain logic,
 * no Android calls, so the JVM tests (android/app/src/test) run it; TelecomCalls carries the steps
 * out with core-telecom. The call state machine itself stays in Dart (CallCenter): this only
 * follows it, as ios/Runner/CallKitCalls.swift does for CallKit, without the push parts.
 *
 * A call is on Telecom exactly while it rings here or its sound is here (`here`: dialled here,
 * answered here, or taken over): Telecom then routes its sound, holds it for a SIM call and lets a
 * headset answer or end it. A call the phone handles by itself is not on Telecom, and one leaves
 * it when its sound goes back to the phone or it was answered on the phone.
 */
class CallPlan(private val settleMs: Long = SETTLE_MS) {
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

        /** A new incoming call rings: add it to Telecom (incoming) and show it. */
        data class Ring(val call: Call) : Step { override val id get() = call.id }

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
        val here: Boolean get() = answered || !incoming
    }

    private val shown = LinkedHashMap<String, Shown>()

    /** Calls Telecom would not take, or ended here: not added again while the phone still lists them. */
    private val refused = HashSet<String>()

    /** Whether [id] is on Telecom. */
    fun showing(id: String): Boolean = shown.containsKey(id)

    /** Whether a call on Telecom has its sound here (answered or dialled here): Telecom routes it. */
    val anyHere: Boolean get() = shown.values.any { it.here }

    /** Flutter's list after a change; [now] in milliseconds. */
    fun report(calls: List<Call>, now: Long): List<Step> {
        val steps = mutableListOf<Step>()
        val live = calls.associateBy { it.id }
        refused.retainAll(live.keys)
        for ((id, entry) in shown.entries.toList()) {
            val call = live[id]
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
        return steps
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
    }

    companion object {
        /** After an answer, how long a call may still be listed without its sound here. */
        const val SETTLE_MS = 5000L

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
