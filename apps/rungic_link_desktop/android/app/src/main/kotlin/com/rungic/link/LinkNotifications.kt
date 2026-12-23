package com.rungic.link

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle

/**
 * New SMS and incoming calls as system notifications (macOS: UNUserNotificationCenter with the
 * `sms` and `call` categories in RungicLinkNative.swift).
 *
 * Dart names a notification with a string id (`sms-inbox-12`, `call-3`); Android's is the pair
 * (tag, int), so the id is the tag and the int is the same for all of them: no table to lose when
 * the process restarts, and `unnotify` still finds a notification posted by an earlier process.
 *
 * Presses go back to Dart as `notificationAction {id, action, text?, info}`: `reply` and `hangup`
 * through [NotificationActionReceiver] (no activity), `answer` and `open` (a tap on the
 * notification) by opening MainActivity, which forwards them.
 */
class LinkNotifications(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    private class Posted(val kind: String, val title: String, val body: String, val info: Map<String, String>)

    /** What this process posted, to post an SMS again after a reply (Android needs that to stop the
     * reply field's spinner). */
    private val posted = HashMap<String, Posted>()

    init {
        val ringtone = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        manager.createNotificationChannels(listOf(
            NotificationChannel(PRESENCE, "连接状态", NotificationManager.IMPORTANCE_LOW).apply {
                description = "手机是否在线。Rungic Link 在后台和手机保持连接时一直显示。"
                setShowBadge(false)
            },
            NotificationChannel(SMS, "短信", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "手机收到的新短信，可以直接回复。"
            },
            NotificationChannel(CALL, "来电", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "手机的来电，可以接听或挂断。"
                setSound(ringtone, AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build())
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 1000, 1000)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            },
            NotificationChannel(GENERAL, "其他", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "例如短信没有发出。"
            },
        ))
    }

    /**
     * [kind] `sms` (a text Dart shows, with 回复), `push-sms` (a text from a push, shown as iOS's
     * notification service shows it: [subtitle] under the title, no 回复), `call`, or anything else
     * (其他).
     */
    fun notify(id: String, kind: String, title: String, body: String, info: Map<String, String>, replied: String? = null,
               subtitle: String? = null) {
        val channel = when (kind) { "sms", "push-sms" -> SMS; "call" -> CALL; else -> GENERAL }
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_stat_phone)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setContentIntent(activity(id, kind, OPEN, info))
            .setShowWhen(true)
        if (subtitle != null) builder.setSubText(subtitle)
        when (kind) {
            "push-sms" -> builder.setCategory(Notification.CATEGORY_MESSAGE).setAutoCancel(true)
            "sms" -> {
                val input = RemoteInput.Builder(KEY_TEXT).setLabel("短信").build()
                builder.setCategory(Notification.CATEGORY_MESSAGE)
                    .setAutoCancel(true)
                    .addAction(Notification.Action.Builder(null as Icon?, "回复", broadcast(id, kind, REPLY, info, mutable = true))
                        .addRemoteInput(input)
                        .setAllowGeneratedReplies(false)
                        .build())
                if (replied != null) builder.setRemoteInputHistory(arrayOf(replied)).setOnlyAlertOnce(true)
            }
            "call" -> {
                val answer = activity(id, kind, ANSWER, info)
                val hangUp = broadcast(id, kind, HANGUP, info, mutable = false)
                builder.setCategory(Notification.CATEGORY_CALL)
                    .setOngoing(true)
                    .setVisibility(Notification.VISIBILITY_PUBLIC)
                // A full-screen call screen when Android lets this app have one (granted at install
                // before 14; on 14+ only if the user allows it); otherwise the high-importance
                // channel shows it as a heads-up notification.
                if (canUseFullScreen() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    // CallStyle (it requires the full-screen intent): Android treats it as a call. As a
                    // plain notification it was bundled with the texts in the shade and posted
                    // silent: no ringtone while a text sat there (emulator, API 36, 2026-12-22).
                    val caller = android.app.Person.Builder().setName(body).setImportant(true).build()
                    // The caller is the title; the line under it says what it is (来电), not the number again.
                    builder.setFullScreenIntent(activity(id, kind, FULL_SCREEN, info), true)
                        .setContentText(title)
                        .setStyle(Notification.CallStyle.forIncomingCall(caller, hangUp, answer))
                } else {
                    if (canUseFullScreen()) builder.setFullScreenIntent(activity(id, kind, FULL_SCREEN, info), true)
                    builder.addAction(Notification.Action.Builder(null as Icon?, "接听", answer).build())
                        .addAction(Notification.Action.Builder(null as Icon?, "挂断", hangUp).build())
                }
            }
            else -> builder.setAutoCancel(true)
        }
        val notification = builder.build()
        // The ringtone repeats until the call is answered, refused or withdrawn.
        if (kind == "call") notification.flags = notification.flags or Notification.FLAG_INSISTENT
        manager.notify(id, NOTIFICATION_ID, notification)
        posted[id] = Posted(kind, title, body, info)
    }

    fun cancel(id: String) {
        manager.cancel(id, NOTIFICATION_ID)
        posted.remove(id)
    }

    /** After a reply from the notification: post it again showing the text sent (or drop it when
     * this process did not post it). */
    fun replied(id: String, text: String) {
        val known = posted[id] ?: return cancel(id)
        notify(id, known.kind, known.title, known.body, known.info, replied = text)
    }

    /** 挂断 for [id]'s call, also on the call in progress (LinkService's notification). */
    fun hangUpIntent(id: String, info: Map<String, String>): PendingIntent = broadcast(id, "call", HANGUP, info, mutable = false)

    fun canUseFullScreen(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE || manager.canUseFullScreenIntent()

    private fun target(intent: Intent, id: String, kind: String, action: String, info: Map<String, String>): Intent =
        intent.setAction(ACTION)
            // Unique per notification and action, so PendingIntents never share extras.
            .setData(Uri.Builder().scheme("rungiclink").authority("notification").appendPath(id).appendPath(action).build())
            .putExtra(EXTRA_ID, id)
            .putExtra(EXTRA_KIND, kind)
            .putExtra(EXTRA_ACTION, action)
            .putExtra(EXTRA_INFO, Bundle().apply { info.forEach { (key, value) -> putString(key, value) } })

    private fun activity(id: String, kind: String, action: String, info: Map<String, String>): PendingIntent {
        val intent = target(Intent(context, MainActivity::class.java), id, kind, action, info)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    // The reply action's intent must be mutable (RemoteInput adds the text to it); it is explicit,
    // which Android 14 requires of mutable PendingIntents.
    private fun broadcast(id: String, kind: String, action: String, info: Map<String, String>, mutable: Boolean): PendingIntent {
        val intent = target(Intent(context, NotificationActionReceiver::class.java), id, kind, action, info)
        val mutability = if (mutable) PendingIntent.FLAG_MUTABLE else PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutability)
    }

    /** A press as Dart's NotificationAction wants it. */
    class Press(val id: String, val kind: String, val action: String, val info: Map<String, String>)

    companion object {
        const val PRESENCE = "presence"
        const val SMS = "sms"
        const val CALL = "call"
        const val GENERAL = "general"
        const val NOTIFICATION_ID = 100
        const val ACTION = "com.rungic.link.NOTIFICATION"
        const val KEY_TEXT = "text"
        const val REPLY = "reply"
        const val ANSWER = "answer"
        const val HANGUP = "hangup"
        const val OPEN = "open"

        /** The call screen opened by Android itself (no press: nothing goes to Dart). */
        const val FULL_SCREEN = "fullScreen"
        private const val EXTRA_ID = "id"
        private const val EXTRA_KIND = "kind"
        private const val EXTRA_ACTION = "action"
        private const val EXTRA_INFO = "info"

        fun press(intent: Intent?): Press? {
            if (intent?.action != ACTION) return null
            val id = intent.getStringExtra(EXTRA_ID) ?: return null
            val bundle = intent.getBundleExtra(EXTRA_INFO)
            val info = bundle?.keySet()?.associateWith { bundle.getString(it).orEmpty() } ?: emptyMap()
            return Press(id, intent.getStringExtra(EXTRA_KIND).orEmpty(), intent.getStringExtra(EXTRA_ACTION).orEmpty(), info)
        }
    }
}

/** 回复 and 挂断 on a notification: straight to Dart, no activity. */
class NotificationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as LinkApplication
        val press = LinkNotifications.press(intent) ?: return
        when (press.action) {
            LinkNotifications.REPLY -> {
                val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(LinkNotifications.KEY_TEXT)?.toString()
                app.native.notificationAction(press.id, press.action, text, press.info)
                app.notifications.replied(press.id, text.orEmpty())
            }
            LinkNotifications.HANGUP -> {
                // The ringing stops at once, and the call leaves Telecom; Dart hangs up on the phone.
                app.notifications.cancel(press.id)
                // A pushed call not listed yet: the hang-up goes to the phone once it lists the call.
                val held = press.info["call"]?.let(app.telecom::pressHangUp) ?: false
                if (!held) app.native.notificationAction(press.id, press.action, null, press.info)
            }
        }
    }
}
