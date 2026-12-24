package com.rungic.helper.gateway

import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.nio.ByteBuffer

/**
 * 网关模式's wire pieces (docs/129): the address the user typed, the two routes to the gateway,
 * what can go wrong (design §2.3), the one-JSON-a-line framing and 登记's six digits. No android.*
 * here: the whole core runs in JVM unit tests.
 */

const val DEFAULT_PORT = 47390

/** The usb route: the gateway's cable follower keeps an adb reverse from the phone's 127.0.0.1:47398 to the gateway. */
const val USB_PORT = 47398

const val ALPN_PAIR = "rl-phone-pair/1"
const val ALPN_CONTROL = "rl-phone/1"
const val ALPN_DATA = "rl-phone-data/1"

/** 登记's label: not Link's rungic-link-pair-v1, so the two kinds of digits never agree. */
const val REGISTER_LABEL = "rungic-link-phone-v1"

/** One line at most 1 MiB (docs/123 §5). */
const val MAX_LINE = 1 shl 20

/** The four 本机服务 a gateway may open, on 127.0.0.1 (docs/129 §1, §3.3); nothing else. */
val SERVICE_PORTS: Map<String, Int> = mapOf(
    "com.rungic.calls.v1" to 24860,
    "com.rungic.device.v1" to 24861,
    "com.rungic.clipboard.v1" to 24862,
    "scrcpy_72756e67" to 24863,
)

/** What the user typed in 「网关地址」: an IP or a name, an optional `:port` (47390 without one). */
data class GatewayAddress(val host: String, val port: Int = DEFAULT_PORT) {
    /** As shown in the 网关 row: without the default port. */
    val shown: String get() = if (port == DEFAULT_PORT) hostShown else "$hostShown:$port"

    /** As shown on 登记好了 and the 登记 page: always with the port. */
    val full: String get() = "$hostShown:$port"

    private val hostShown: String get() = if (':' in host) "[$host]" else host

    override fun toString(): String = full

    companion object {
        /** Null when it is no address: empty, spaces inside, a port outside 1..65535. */
        fun parse(text: String): GatewayAddress? {
            val s = text.trim()
            if (s.isEmpty() || s.any { it.isWhitespace() } || '/' in s || '@' in s) return null
            if (s.startsWith("[")) {
                val end = s.indexOf(']')
                if (end < 2) return null
                val host = s.substring(1, end)
                val rest = s.substring(end + 1)
                if (rest.isEmpty()) return GatewayAddress(host)
                if (!rest.startsWith(":")) return null
                return port(rest.substring(1))?.let { GatewayAddress(host, it) }
            }
            val colons = s.count { it == ':' }
            if (colons > 1) return GatewayAddress(s) // a bare IPv6 address
            if (colons == 0) return GatewayAddress(s)
            val host = s.substringBefore(':')
            if (host.isEmpty()) return null
            return port(s.substringAfter(':'))?.let { GatewayAddress(host, it) }
        }

        private fun port(text: String): Int? = text.toIntOrNull()?.takeIf { it in 1..65535 && text.all(Char::isDigit) }
    }
}

enum class Via(val wire: String) { USB("usb"), WIFI("wifi") }

data class Route(val via: Via, val host: String, val port: Int) {
    companion object {
        val usb = Route(Via.USB, "127.0.0.1", USB_PORT)
        fun wifi(address: GatewayAddress) = Route(Via.WIFI, address.host, address.port)

        /** The cable first (it fails at once when not plugged into the gateway's computer), then the address. */
        fun all(address: GatewayAddress): List<Route> = listOf(usb, wifi(address))
    }
}

/** What went wrong, one per row of design §2.3; the pages word them (lib/src/gateway_words.dart). */
sealed class Problem(val code: String) {
    /** The phone has no network at all. */
    data object NoNetwork : Problem("no_network")
    /** No TCP connection within 10 s (or no route to the address). */
    data class NoAnswer(val host: String) : Problem("no_answer")
    /** The name does not resolve (say, a VPN-only name while the phone is off that VPN). */
    data class NameNotFound(val host: String) : Problem("name_not_found")
    /** The host is there, nothing listens on the port. */
    data class Refused(val host: String, val port: Int) : Problem("refused")
    /** TLS did not come up, or not with rl-phone ALPNs: not a gateway that takes phones. */
    data class NotPhoneGateway(val host: String, val port: Int) : Problem("not_phone_gateway")
    /** register.begin: the gateway is not waiting for a phone (no pair-phone / install running). */
    data object NotPairing : Problem("not_pairing")
    /** register.begin: another phone is registered there. */
    data class HasPhone(val phone: String?) : Problem("has_phone")
    /** register.begin: another registration, or too many failures (wait 10 minutes). */
    data object Busy : Problem("busy")
    /** The gateway answered N (or did not answer within 120 s), or the user pressed 不一致. */
    data object Declined : Problem("declined")
    /** The gateway's certificate is not the one registered: stop, no reconnect, 重新登记. */
    data object Mismatch : Problem("mismatch")
    /** The gateway refuses this phone's certificate, or said `forgotten`: 不认这台手机了. */
    data object NotRecognized : Problem("not_recognized")
    /** The control connection went quiet for 45 s, or broke. */
    data object Lost : Problem("lost")
    /** Anything else (a protocol error): the message is for the log and the page's small print. */
    data class Other(val message: String) : Problem("other")

    /** For the pages: the code and the names they put into the sentence. */
    fun toMap(): Map<String, Any?> = when (this) {
        is NoAnswer -> mapOf("code" to code, "host" to host)
        is NameNotFound -> mapOf("code" to code, "host" to host)
        is Refused -> mapOf("code" to code, "host" to host, "port" to port)
        is NotPhoneGateway -> mapOf("code" to code, "host" to host, "port" to port)
        is HasPhone -> mapOf("code" to code, "phone" to phone)
        is Other -> mapOf("code" to code, "message" to message)
        else -> mapOf("code" to code)
    }
}

class GatewayException(val problem: Problem, cause: Throwable? = null) :
    IOException(problem.toString(), cause)

/**
 * One JSON object a line over a socket (docs/123 §5). Reads go through a buffer of its own (the
 * control connection only carries lines); [readRaw] reads byte by byte so a data connection's
 * first line takes nothing that follows it.
 */
class LineChannel(val socket: Socket) {
    private val input: InputStream = socket.getInputStream()
    private val output: OutputStream = socket.getOutputStream()
    private val buffer = ByteArray(16 * 1024)
    private var start = 0
    private var end = 0
    private val writeLock = Any()

    /** The next line as an object; null at the end of the stream. */
    fun read(): JSONObject? {
        val line = readLineBuffered() ?: return null
        return JSONObject(line)
    }

    private fun readLineBuffered(): String? {
        val out = ByteArrayOutputStream()
        while (true) {
            if (start == end) {
                val n = input.read(buffer)
                if (n < 0) {
                    if (out.size() == 0) return null
                    throw EOFException("the line was cut off")
                }
                start = 0
                end = n
            }
            val nl = (start until end).firstOrNull { buffer[it] == '\n'.code.toByte() }
            if (nl != null) {
                out.write(buffer, start, nl - start)
                start = nl + 1
                return out.toString(Charsets.UTF_8.name())
            }
            out.write(buffer, start, end - start)
            start = end
            if (out.size() > MAX_LINE) throw IOException("line over ${MAX_LINE} bytes")
        }
    }

    fun write(frame: JSONObject) {
        val bytes = (frame.toString() + "\n").toByteArray(Charsets.UTF_8)
        synchronized(writeLock) {
            output.write(bytes)
            output.flush()
        }
    }

    fun close() {
        runCatching { socket.close() }
    }

    companion object {
        /** A line read a byte at a time (null at the end of the stream before any byte). */
        fun readRaw(input: InputStream, max: Int): String? {
            val out = ByteArrayOutputStream()
            while (true) {
                val b = input.read()
                if (b < 0) return if (out.size() == 0) null else throw EOFException("the line was cut off")
                if (b == '\n'.code) return out.toString(Charsets.UTF_8.name())
                out.write(b)
                if (out.size() > max) throw IOException("line over $max bytes")
            }
        }
    }
}

/** A request frame: `{"id":n,"op":op,...}`. */
fun requestFrame(id: Int, op: String, fields: Map<String, Any?> = emptyMap()): JSONObject =
    JSONObject().apply {
        put("id", id)
        put("op", op)
        // Android's JSONObject writes a List with toString(): arrays go in as JSONArray.
        for ((k, v) in fields) put(k, if (v is Collection<*>) JSONArray(v) else v ?: JSONObject.NULL)
    }

/**
 * A string field: null when it is missing, JSON null or empty. Not optString: Android's org.json
 * gives "null" for a JSON null (the JVM's org.json gives ""), which the pages then showed (a peer
 * that never connected: "host-b，null · 不在线", X70 2026-12-23).
 */
fun JSONObject.stringOrNull(key: String): String? = if (isNull(key)) null else optString(key).ifEmpty { null }

/** The strings of an array, without JSON nulls and empty ones (Android's optString again). */
fun JSONArray?.strings(): List<String> =
    if (this == null) emptyList() else (0 until length()).mapNotNull { if (isNull(it)) null else optString(it).ifEmpty { null } }

/** The error code of a `{"ok":false,"error":{...}}` answer; null when ok. */
fun JSONObject.errorCode(): String? {
    if (optBoolean("ok", false)) return null
    val error = opt("error")
    return when (error) {
        is JSONObject -> error.stringOrNull("code") ?: "failed"
        is String -> error
        else -> "failed"
    }
}

/**
 * 登记's six digits (docs/129 §3.1):
 * uint32_be(SHA-256("rungic-link-phone-v1" ‖ gatewayId ‖ phoneId ‖ nG ‖ nH)[0..4]) mod 1000000,
 * zero-padded; the ids are the 32-byte digests themselves, the nonces 32 raw bytes.
 */
fun registerCode(gatewayId: ByteArray, phoneId: ByteArray, nG: ByteArray, nH: ByteArray): String {
    require(gatewayId.size == 32 && phoneId.size == 32 && nG.size == 32 && nH.size == 32)
    val digest = sha256(REGISTER_LABEL.toByteArray(Charsets.US_ASCII) + gatewayId + phoneId + nG + nH)
    val value = ByteBuffer.wrap(digest, 0, 4).int.toLong() and 0xffffffffL
    return (value % 1_000_000).toString().padStart(6, '0')
}
