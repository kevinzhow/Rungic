package com.rungic.link

import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Pushes while the link is down (docs/125), the Android counterpart of ios/Runner/LinkPush.swift,
 * with the same Dart contract on `rungic_link/native` so PushRegistration is shared:
 *
 * - `pushInfo {device}`: what `push.register` carries: `platform: android`, the FCM registration
 *   token, the package as `topic`, and this identity's sealing key (made at the first ask, kept in
 *   SecretStore); null before Firebase has given a token.
 * - `pushChanged`: the token arrived or changed; Flutter registers again.
 * - `pushWake {call, seq}`: a call push rang a call (TelecomCalls.pushed); Flutter connects now
 *   and asks the phone for its calls again. `pushWoken`: the newest one, for a push that started
 *   the process before Flutter listened.
 *
 * Data messages only (the relay's FCM messages carry no notification block): a text is shown here,
 * opened with the key as iOS's notification service shows it; a call rings through Telecom.
 * Firebase Messaging is the official SDK (BoM, google-services.json): see docs/123 for why a native
 * FirebaseMessagingService and not the FlutterFire plugin.
 */
class LinkPush(private val app: LinkApplication) {
    private val store = SecretStore(app)
    @Volatile private var token: String? = null
    private var texts = 0

    /** The newest call push, `{call, seq}`. */
    var lastWake: Map<String, Any>? = null
        private set

    fun start() {
        try {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                if (task.isSuccessful && task.result != null) tokenArrived(task.result)
                else Log.w(TAG, "no FCM token: ${task.exception}")
            }
        } catch (e: IllegalStateException) {
            // No FirebaseApp: a build without google-services.json. Pushes are off; the link works.
            Log.w(TAG, "Firebase is not set up in this build: $e")
        }
    }

    /** On the main thread: a new token from Firebase (at start, or onNewToken). */
    fun tokenArrived(value: String) {
        if (value == token) return
        token = value
        Log.i(TAG, "FCM token ${mask(value)}")
        app.native.pushChanged()
    }

    /** `pushInfo`, off the main thread (Keystore). */
    fun info(device: String): Map<String, Any>? {
        if (device.isEmpty()) return null
        val secret = secret(device) ?: return null
        val token = token ?: return null
        return mapOf(
            "platform" to "android",
            "fcmToken" to token,
            "topic" to app.packageName,
            "sealKey" to java.util.Base64.getEncoder().encodeToString(secret.key),
            // The link stays up in the background here (LinkService): never away while connected.
            "away" to false,
        )
    }

    private fun secret(device: String): PushSecret? = try {
        PushSecret.decode(store.read(SECRET))?.takeIf { it.device == device }
            ?: PushSecret.create(device).also { store.write(SECRET, it.encoded()) }
    } catch (e: Exception) {
        Log.w(TAG, "the sealing key could not be stored: $e")
        null
    }

    /** On the main thread: one data message (LinkMessagingService). */
    fun received(data: Map<String, String>) {
        when (val message = PushMessages.read(data, PushSecret.decode(store.read(SECRET)))) {
            is PushMessage.Call -> {
                val seq = app.telecom.pushed(message.id, message.number)
                val wake = mapOf<String, Any>("call" to message.id, "seq" to seq)
                lastWake = wake
                app.native.pushWake(wake)
            }
            is PushMessage.Text -> {
                texts += 1
                app.notifications.notify("sms-push-${System.currentTimeMillis()}-$texts", "push-sms",
                                         message.title, message.body, emptyMap(), subtitle = message.subtitle)
            }
            PushMessage.Unknown -> Log.w(TAG, "an FCM message this build does not know: kind ${data["kind"]}")
        }
    }

    companion object {
        private const val TAG = "rl-push"
        private const val SECRET = "push-seal"

        /** Tokens in the log: the first and last 6 characters only. */
        fun mask(token: String) = if (token.length <= 16) "…" else token.take(6) + "…" + token.takeLast(6)
    }
}

/**
 * FCM's entry into the app. A high-priority message lets an app in the background start a
 * foreground service ("Your app receives a high-priority message using FCM":
 * https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start), so the
 * link is started first, then the message is handled on the main thread. The process may have been
 * started for this message: LinkApplication has already made the Flutter engine, Dart connects.
 */
class LinkMessagingService : FirebaseMessagingService() {
    private val main = Handler(Looper.getMainLooper())

    override fun onNewToken(token: String) {
        main.post { (application as LinkApplication).push.tokenArrived(token) }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = HashMap(message.data)
        Log.i(TAG, "FCM ${data["kind"]}: priority ${message.priority} (sent ${message.originalPriority})")
        if (LinkService.kept(this)) LinkService.start(this, "push")
        main.post { (application as LinkApplication).push.received(data) }
    }

    private companion object {
        const val TAG = "rl-push"
    }
}
