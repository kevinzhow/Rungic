package com.rungic.helper.gateway

import org.json.JSONObject
import java.io.IOException
import java.net.SocketTimeoutException
import java.security.SecureRandom
import java.util.Base64

/** The phone as it names itself to the gateway: hello's and register.begin's name and model. */
data class PhoneInfo(val name: String, val model: String, val helperVersion: String)

/**
 * A registered gateway: what the helper keeps once the gateway said y (docs/129 §3.1 step 5). [name] is what
 * the gateway goes by in Rungic Link (since 登记 the phone's own name); [host] is the gateway host's
 * own short name ("host-a", info's and hello's `host`), the one the pages use; null from a gateway that
 * does not send it (the pages then say the address).
 */
data class Registered(val address: GatewayAddress, val gatewayId: String, val name: String, val at: Long, val host: String? = null)

/**
 * The name the pages give the gateway: the host's own name from hello or info ("host-a"), else
 * the address; never hello's `name`, which since 登记 is the phone's own (bug 2, X70 2026-12-23).
 */
fun gatewayHostName(statusHost: String?, registered: Registered?): String? =
    statusHost ?: registered?.host ?: registered?.address?.host

/**
 * 登记 (rl-phone-pair/1, docs/129 §3.1): the helper commits first, as the computer does in Link's
 * pairing (docs/123 §4). [begin] runs info, register.begin with SHA-256(nH) and register.reveal and
 * returns the six digits; [Pending.confirm] sends register.confirm once the user saw the same
 * digits and waits for the gateway's y/N; [Pending.cancel] (不一致) just hangs up.
 */
class GatewayRegistration(
    private val tls: GatewayTls,
    private val identity: GatewayIdentity,
    private val phone: PhoneInfo,
    private val random: SecureRandom = SecureRandom(),
    private val routes: (GatewayAddress) -> List<Route> = { Route.all(it) },
) {
    inner class Pending internal constructor(
        private val channel: LineChannel,
        val address: GatewayAddress,
        val via: Via,
        val gatewayId: String,
        /** The gateway's name from info (what Link calls it). */
        val gatewayName: String,
        /** The gateway host's name from info ("host-a"); null from an older gateway. */
        val gatewayHost: String?,
        val code: String,
    ) {
        /** The gateway said y: the registered gateway (to keep). Throws Declined when it said N or did not answer. */
        fun confirm(now: Long = System.currentTimeMillis()): Registered {
            try {
                channel.socket.soTimeout = CONFIRM_TIMEOUT_MS
                channel.write(requestFrame(4, "register.confirm"))
                val answer = answer(channel, 4)
                val name = answer.stringOrNull("name") ?: gatewayName
                return Registered(address, gatewayId, name, now, gatewayHost)
            } catch (e: SocketTimeoutException) {
                throw GatewayException(Problem.Declined, e)
            } finally {
                channel.close()
            }
        }

        /** 不一致 (or the page closed): the gateway's question goes away with the connection. */
        fun cancel() = channel.close()
    }

    /** Tries the cable, then [address]; the error shown is the address's. */
    fun begin(address: GatewayAddress): Pending {
        var failure: GatewayException? = null
        for (route in routes(address)) {
            val connection = try {
                tls.connect(route, ALPN_PAIR, pinned = null)
            } catch (e: GatewayException) {
                failure = e
                continue
            }
            return exchange(connection, address)
        }
        throw failure ?: GatewayException(Problem.NoAnswer(address.host))
    }

    private fun exchange(connection: TlsConnection, address: GatewayAddress): Pending {
        val channel = LineChannel(connection.socket)
        try {
            channel.socket.soTimeout = STEP_TIMEOUT_MS
            channel.write(requestFrame(1, "info"))
            val info = answer(channel, 1)
            if (info.optString("product") != PRODUCT) throw GatewayException(Problem.NotPhoneGateway(connection.route.host, connection.route.port))
            // The id the gateway claims is the certificate TLS saw; anything else is not this gateway.
            if (info.optString("gatewayId").lowercase() != connection.gatewayId) throw GatewayException(Problem.Mismatch)
            val gatewayName = info.stringOrNull("name") ?: address.host
            val gatewayHost = info.stringOrNull("host")
            val nH = ByteArray(32).also(random::nextBytes)
            channel.write(requestFrame(2, "register.begin", mapOf(
                "name" to phone.name,
                "model" to phone.model,
                "cert" to Base64.getEncoder().encodeToString(identity.der),
                "commit" to sha256Hex(nH),
            )))
            val nG = nonce(answer(channel, 2).optString("nonce"))
            channel.write(requestFrame(3, "register.reveal", mapOf("nonce" to nH.toHex())))
            answer(channel, 3)
            val code = registerCode(connection.gatewayId.hexBytes(), identity.id.hexBytes(), nG, nH)
            return Pending(channel, address, connection.route.via, connection.gatewayId, gatewayName, gatewayHost, code)
        } catch (e: Exception) {
            channel.close()
            throw when (e) {
                is GatewayException -> e
                is SocketTimeoutException -> GatewayException(Problem.Other("the gateway did not answer"), e)
                is IOException -> GatewayException(Problem.Other(e.message ?: "connection closed"), e)
                else -> GatewayException(Problem.Other(e.message ?: e.javaClass.simpleName), e)
            }
        }
    }

    private fun nonce(hex: String): ByteArray {
        val bytes = runCatching { hex.hexBytes() }.getOrNull()
        if (bytes == null || bytes.size != 32) throw GatewayException(Problem.Other("bad nonce"))
        return bytes
    }

    companion object {
        const val PRODUCT = "rungic-gateway"
        const val STEP_TIMEOUT_MS = 15_000
        /** The gateway waits up to 120 s from register.begin for its y/N. */
        const val CONFIRM_TIMEOUT_MS = 130_000

        /**
         * The answer to request [id]; an error answer (also one without an id: the gateway said N before
         * the confirm, or timed out) becomes the design's Problem.
         */
        fun answer(channel: LineChannel, id: Int): JSONObject {
            while (true) {
                val frame = channel.read() ?: throw GatewayException(Problem.Other("the gateway hung up"))
                if (frame.has("event") || frame.optString("op") == "ping" || frame.optString("op") == "pong") continue
                val code = frame.errorCode()
                val sameId = frame.optInt("id", -1) == id
                if (code == null) {
                    if (sameId) return frame
                    continue
                }
                if (!sameId && frame.has("id") && !frame.isNull("id")) continue
                throw GatewayException(problemOf(code, frame))
            }
        }

        fun problemOf(code: String, frame: JSONObject): Problem = when (code) {
            "not_pairing" -> Problem.NotPairing
            "has_phone" -> Problem.HasPhone(frame.optJSONObject("error")?.stringOrNull("phone"))
            "busy" -> Problem.Busy
            "declined", "rejected" -> Problem.Declined
            "not_paired" -> Problem.NotRecognized
            else -> Problem.Other(frame.optJSONObject("error")?.stringOrNull("message") ?: code)
        }
    }
}
