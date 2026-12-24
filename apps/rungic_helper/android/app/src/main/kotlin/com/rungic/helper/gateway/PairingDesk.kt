package com.rungic.helper.gateway

import org.json.JSONObject

/**
 * Always-open pairing (Kevin 2026-12-23, A; docs/129 §3.4): while the 网关连接 is up a Rungic Link
 * computer may ask to pair at any time; the gateway sends `confirm` with the six digits and nothing
 * pairs without 一致 on this phone. One request at a time, 60 s each; after three 不一致 / timeouts in a
 * row the gateway pauses taking them for 10 minutes (`pairing` paused until …), until that runs out
 * or 恢复配对 (link.pair.resume).
 *
 * The state alone, no IO: the link's events and the user's answers go in, what the pages and the
 * notification show comes out.
 */
class PairingDesk(private val clock: () -> Long = System::currentTimeMillis) {
    /** Whether the gateway takes pairings: UNKNOWN while the 网关连接 is down. */
    enum class Gate(val wire: String) { UNKNOWN("unknown"), OPEN("open"), PAUSED("paused") }

    /** How a request ended. */
    enum class End(val wire: String) {
        PAIRED("paired"),
        /** 不一致 here. */
        DECLINED("declined"),
        /** The gateway's `failed`: the computer's 不一致, its giving up, the gateway's 60 s; or link.confirm refused. */
        FAILED("failed"),
        /** Nothing ended it within 60 s here (and a little more). */
        TIMEOUT("timeout"),
        /** The 网关连接 went (or was replaced) while it waited. */
        DROPPED("dropped"),
    }

    data class Request(
        /** The gateway's number for it (link.confirm's `request`). */
        val id: Int,
        val name: String,
        val platform: String?,
        val computerId: String?,
        val code: String,
        /** What the computer may be allowed: sms, calls, android, desktop. */
        val grants: List<String>,
        /** The gateway's `expires` (its clock), kept as it came. */
        val expires: Long?,
        /** This phone's clock: given up here if nothing ended it by then. */
        val until: Long,
        /** 一致 pressed here: the computer's 一致 is still to come. */
        val accepted: Boolean = false,
    )

    data class Outcome(val request: Int?, val name: String, val computerId: String?, val end: End, val at: Long)

    data class State(val gate: Gate, val pausedUntil: Long?, val request: Request?, val outcome: Outcome?)

    private var gate = Gate.UNKNOWN
    private var pausedUntil: Long? = null
    private var request: Request? = null
    private var outcome: Outcome? = null

    @Synchronized
    fun state(): State = State(shownGate(), pausedUntil.takeIf { shownGate() == Gate.PAUSED }, request, outcome)

    /** A pause whose time is up shows as open (the gateway's `pairing` open follows). */
    private fun shownGate(): Gate = if (gate == Gate.PAUSED && pausedUntil?.let { clock() >= it } == true) Gate.OPEN else gate

    /** pairing, confirm, paired, failed; true when what is shown changed. */
    @Synchronized
    fun event(frame: JSONObject): Boolean = when (frame.optString("event")) {
        "pairing" -> pairing(frame)
        "confirm" -> confirm(frame)
        "paired" -> ended(frame, End.PAIRED)
        "failed" -> ended(frame, End.FAILED)
        else -> false
    }

    /** `{"state":"open"}` or `{"state":"paused","until":ms}`: an event, hello's, or link.pair.resume's answer. */
    @Synchronized
    fun pairing(p: JSONObject): Boolean {
        var changed = false
        // A new control connection: the gateway ended what waited on the old one.
        if (p.optBoolean("hello", false)) changed = end(End.DROPPED)
        val paused = p.optString("state") == Gate.PAUSED.wire
        val until = if (paused) p.optLong("until", 0).takeIf { it > 0 } else null
        val next = if (paused) Gate.PAUSED else Gate.OPEN
        if (next != gate || until != pausedUntil) {
            gate = next
            pausedUntil = until
            changed = true
        }
        return changed
    }

    private fun confirm(frame: JSONObject): Boolean {
        val id = frame.optInt("request", -1)
        val code = frame.optString("code")
        if (id < 0 || !CODE.matches(code)) return false
        val current = request
        request = Request(
            id = id,
            name = frame.stringOrNull("name").orEmpty(),
            platform = frame.stringOrNull("platform"),
            computerId = frame.stringOrNull("computerId"),
            code = code,
            grants = frame.optJSONArray("grants").strings(),
            expires = frame.optLong("expires", 0).takeIf { it > 0 },
            // The phone's own clock: the gateway's may differ from it.
            until = if (current?.id == id) current.until else clock() + REQUEST_MS + GRACE_MS,
            accepted = current?.id == id && current.accepted,
        )
        if (current?.id != id) outcome = null
        return true
    }

    private fun ended(frame: JSONObject, end: End): Boolean {
        val name = frame.stringOrNull("name").orEmpty()
        val computer = frame.stringOrNull("computerId")
        val r = request
        // The gateway names the request that ended: a superseded request's late `failed` leaves the
        // newer request of the same computer alone.
        val number = frame.optInt("request", -1)
        if (r != null && number >= 0 && number != r.id) return false
        if (r != null && (computer == null || r.computerId == null || computer == r.computerId)) {
            outcome = Outcome(r.id, r.name.ifEmpty { name }, r.computerId, end, clock())
            request = null
            return true
        }
        // A pairing the phone never saw (`rungic-gateway pair` on the host answered it): only its success shows.
        if (end == End.PAIRED && r == null) {
            outcome = Outcome(null, name, computer, end, clock())
            return true
        }
        // The gateway's `failed` after 不一致 here, or after the time ran out here: already shown.
        return false
    }

    /** 一致 for [id]: true when it waits (send link.confirm accept then). */
    @Synchronized
    fun accept(id: Int): Boolean {
        val r = request ?: return false
        if (r.id != id || r.accepted) return false
        request = r.copy(accepted = true)
        return true
    }

    /** 不一致 for [id]: ends it here at once; true when it waited (send link.confirm decline then). */
    @Synchronized
    fun decline(id: Int): Boolean {
        if (request?.id != id) return false
        return end(End.DECLINED)
    }

    /** link.confirm for [id] was refused (`invalid`: it had ended) or got no answer. */
    @Synchronized
    fun refused(id: Int): Boolean = request?.id == id && end(End.FAILED)

    /** Called every second or so while a request waits. */
    @Synchronized
    fun expire(): Boolean {
        val r = request ?: return false
        return clock() >= r.until && end(End.TIMEOUT)
    }

    /** The 网关连接 is down: whatever waited ends, and nobody knows whether pairing is paused. */
    @Synchronized
    fun linkDown(): Boolean {
        val changed = end(End.DROPPED) || gate != Gate.UNKNOWN
        gate = Gate.UNKNOWN
        pausedUntil = null
        return changed
    }

    /** The outcome was seen (好 on the confirm page). */
    @Synchronized
    fun clearOutcome(): Boolean {
        if (outcome == null) return false
        outcome = null
        return true
    }

    private fun end(how: End): Boolean {
        val r = request ?: return false
        outcome = Outcome(r.id, r.name, r.computerId, how, clock())
        request = null
        return true
    }

    /** For the pages (HelperChannel's "pairing"). */
    @Synchronized
    fun toMap(): Map<String, Any?> {
        val s = state()
        return mapOf(
            "gate" to s.gate.wire,
            "until" to s.pausedUntil,
            "request" to s.request?.let {
                mapOf("id" to it.id, "name" to it.name, "platform" to it.platform, "computerId" to it.computerId,
                    "code" to it.code, "grants" to it.grants, "accepted" to it.accepted)
            },
            "outcome" to s.outcome?.let {
                mapOf("request" to it.request, "name" to it.name, "end" to it.end.wire, "at" to it.at)
            },
        )
    }

    companion object {
        /** The gateway waits this long for 一致 (docs/129 §3.4). */
        const val REQUEST_MS = 60_000L
        /** On top, before it is given up here: the gateway's `failed` normally comes first. */
        const val GRACE_MS = 5_000L
        private val CODE = Regex("\\d{6}")
    }
}

/**
 * One of link.peers' entries as the 配对连接 rows read it (HelperChannel's "pairing" peers). A
 * computer that has not connected yet has no lastPath (JSON null): no address then, not "null".
 */
fun pairedPeer(p: JSONObject): Map<String, Any?> = mapOf(
    "id" to p.stringOrNull("id").orEmpty(),
    "name" to p.stringOrNull("name").orEmpty(),
    "platform" to p.stringOrNull("platform"),
    "grants" to p.optJSONArray("grants").strings(),
    "lastPath" to p.stringOrNull("lastPath"),
    "online" to p.optBoolean("online", false),
    "lastSeen" to p.optLong("lastSeen", 0).takeIf { it > 0 },
)
