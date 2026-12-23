package com.rungic.link

import org.json.JSONObject
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// What the phone gateway seals into a push (docs/125 §7) and what the app makes of a push: plain
// logic (javax.crypto and org.json only), run by the JVM tests. The Android counterpart of
// ios/Shared/PushSeal.swift and ios/NotificationService/NotificationService.swift.

/** This app's identity id (docs/123 §1, the gateway's name for this device) and its 32-byte key. */
class PushSecret(val device: String, val key: ByteArray) {
    /** As kept in SecretStore: `<device>:<base64 key>`. */
    fun encoded(): String = device + ":" + Base64.getEncoder().encodeToString(key)

    companion object {
        const val KEY_BYTES = 32

        fun decode(stored: String?): PushSecret? {
            val parts = stored?.split(':') ?: return null
            if (parts.size != 2 || parts[0].isEmpty()) return null
            val key = try { Base64.getDecoder().decode(parts[1]) } catch (e: IllegalArgumentException) { return null }
            return if (key.size == KEY_BYTES) PushSecret(parts[0], key) else null
        }

        fun create(device: String, random: SecureRandom = SecureRandom()): PushSecret =
            PushSecret(device, ByteArray(KEY_BYTES).also(random::nextBytes))
    }
}

/**
 * AES-256-GCM in CryptoKit's combined form, base64(nonce 12 ‖ ciphertext ‖ tag 16), the associated
 * data the device id in ASCII: what push.py's `seal` writes and PushSeal.swift opens.
 */
object PushSeal {
    private const val NONCE_BYTES = 12
    private const val TAG_BITS = 128

    /** The plaintext, or null when [sealed] does not open with [secret] (another key, damaged). */
    fun open(sealed: String, secret: PushSecret): ByteArray? = try {
        val raw = Base64.getDecoder().decode(sealed)
        if (raw.size < NONCE_BYTES + TAG_BITS / 8) null else {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(secret.key, "AES"), GCMParameterSpec(TAG_BITS, raw, 0, NONCE_BYTES))
            cipher.updateAAD(secret.device.toByteArray(Charsets.US_ASCII))
            cipher.doFinal(raw, NONCE_BYTES, raw.size - NONCE_BYTES)
        }
    } catch (e: Exception) {
        null
    }
}

/** One FCM data message from the relay (services/rungic-push-relay AndroidNotifications). */
sealed interface PushMessage {
    /** A ringing call: [number] from the sealed payload, null when it could not be opened. */
    data class Call(val id: String, val number: String?) : PushMessage

    /** A text, shown as iOS's notification service shows it. */
    data class Text(val title: String, val subtitle: String?, val body: String) : PushMessage

    data object Unknown : PushMessage
}

object PushMessages {
    /** The relay's `data` (all strings): `v`, `kind` (`call` or `sms`), `call` or `count`, `sealed`. */
    fun read(data: Map<String, String>, secret: PushSecret?): PushMessage {
        if (data["v"] != "1") return PushMessage.Unknown
        val opened = data["sealed"]?.let { sealed -> secret?.let { PushSeal.open(sealed, it) } }
            ?.let { bytes -> try { JSONObject(String(bytes, Charsets.UTF_8)) } catch (e: Exception) { null } }
        return when (data["kind"]) {
            "call" -> PushMessage.Call(data["call"] ?: "", opened?.optString("number", null as String?))
            "sms" -> text(opened, data["count"]?.toIntOrNull() ?: 1)
            else -> PushMessage.Unknown
        }
    }

    /**
     * Who wrote and what, as NotificationService.swift: the contact's name as title and the number
     * under it, else the number as title; unopened, what the relay sends iOS (“Rungic Link /
     * 新短信”), so a text that cannot be opened still says one came.
     */
    private fun text(opened: JSONObject?, count: Int): PushMessage.Text {
        if (opened == null || !opened.has("text")) {
            return PushMessage.Text("Rungic Link", null, if (count == 1) "新短信" else "$count 条新短信")
        }
        val from = opened.optString("from", "")
        val name = opened.optString("name", "")
        val body = opened.optString("text", "")
        return if (name.isNotEmpty()) PushMessage.Text(name, from, body)
        else PushMessage.Text(from.ifEmpty { "新短信" }, null, body)
    }
}
