package com.rungic.link

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Keeps the process, and with it Dart and the TLS link to the phone, running while a phone is
 * paired, so call.state and sms.received still arrive when the activity is gone (the engine lives
 * in LinkApplication). Its ongoing notification is the always-visible presence, macOS's menu-bar
 * item: the battery in the title, the phone and how it is reached in the text, the icon online or
 * not. Modelled on RemoteSurface's SessionService (android/app/src/main/kotlin/dev/kevinzhow/
 * rdp_client/SessionService.kt at ef31d89).
 *
 * Type `connectedDevice`: the app holds a live link to another device (the phone); Android 14
 * requires FOREGROUND_SERVICE_CONNECTED_DEVICE plus one of a listed set of permissions, here
 * CHANGE_WIFI_MULTICAST_STATE (bonsoir's discovery declares it as well). While a call is in
 * progress here (TelecomCalls) the notification is that call (CallStyle, with 挂断) and the type
 * gains `phoneCall`, as core-telecom asks of a calling app
 * (https://developer.android.com/develop/connectivity/telecom/voip-app/telecom, "Foreground
 * support"); while a call's audio runs it also gains `microphone`, without which Android silences
 * the microphone once the app leaves the screen. Android 14 allows `microphone` only while the app
 * may use the microphone in the foreground (a call taken from the screen or the notification's 接听
 * qualifies), so a refusal keeps the other types and the call goes on.
 *
 * It comes back by itself (docs/123 "Android：常驻"): START_STICKY, so Android restarts it after it
 * killed the process; [LinkBoot] starts it after a reboot or an update. Whether a phone is paired
 * ([kept]) is remembered across processes for that. connectedDevice is not among the types a
 * BOOT_COMPLETED receiver may not start on Android 15
 * (https://developer.android.com/about/versions/15/behavior-changes-15#fgs-boot-completed); phoneCall
 * and microphone are, and are only ever added during a call.
 */
class LinkService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
    }

    override fun onDestroy() {
        if (running === this) running = null
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // A null intent: Android restarted the service after killing the process (START_STICKY).
        Log.i(TAG, "start (${intent?.getStringExtra(EXTRA_WHY) ?: "restarted by Android"}), paired: ${kept(this)}")
        // startForeground first in any case: a service started with startForegroundService must.
        if (!enterForeground() || !kept(this)) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    private fun enterForeground(): Boolean {
        val connected = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        val phoneCall = if (call != null) ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL else 0
        // Most types first; each refusal drops the type Android is likeliest to refuse.
        val tries = listOfNotNull(
            if (microphone) connected or phoneCall or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else null,
            if (phoneCall != 0) connected or phoneCall else null,
            connected,
        )
        for (types in tries) {
            try {
                startForeground(NOTIFICATION_ID, build(this, types and ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL != 0), types)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "startForeground($types) refused: $e")
            }
        }
        return false
    }

    /** A call in progress here, shown in the notification ([notificationId]: its id in Dart's terms). */
    data class OngoingCall(val callId: String, val name: String, val notificationId: String)

    companion object {
        private const val TAG = "rl-service"
        const val NOTIFICATION_ID = 1
        private const val EXTRA_WHY = "why"
        private const val PREFS = "link-service"
        private const val KEY_KEPT = "kept"

        private var running: LinkService? = null
        private var keptKnown: Boolean? = null
        private var microphone = false
        private var call: OngoingCall? = null

        /** The call in progress here, as the notification shows it. */
        val ongoing: OngoingCall? get() = call
        private var title = ""
        private var tooltip = ""
        private var online = false

        /** Dart's `status`: the presence's text, and whether the service should run ([paired]
         * null: Dart does not send it yet, see PresenceText.keep). */
        fun update(context: Context, title: String, tooltip: String, online: Boolean, paired: Boolean?) {
            this.title = title
            this.tooltip = tooltip
            this.online = online
            val kept = PresenceText.keep(paired, online, kept(context))
            if (kept != keptKnown) {
                keptKnown = kept
                prefs(context).edit().putBoolean(KEY_KEPT, kept).apply()
            }
            val service = running
            when {
                kept && service == null -> start(context, "status")
                kept && service != null -> refresh(context)
                !kept && service != null -> {
                    service.stopForeground(STOP_FOREGROUND_REMOVE)
                    service.stopSelf()
                }
            }
        }

        /** Whether a phone is paired (or a pairing under way), as Dart last said, in this process or an earlier one. */
        fun kept(context: Context): Boolean =
            keptKnown ?: prefs(context).getBoolean(KEY_KEPT, false).also { keptKnown = it }

        private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        /** Starts the service when a phone is paired; [why] goes to the log (boot, an update, `status`). */
        fun start(context: Context, why: String) {
            try {
                context.startForegroundService(Intent(context, LinkService::class.java).putExtra(EXTRA_WHY, why))
            } catch (e: IllegalStateException) {
                // ForegroundServiceStartNotAllowedException (12+): the app is in the background and
                // none of Android's exemptions applies. The next `status` while Link is on screen starts it.
                Log.w(TAG, "cannot start from the background ($why): $e")
            }
        }

        /** A call's audio starts or stops: the service's type follows (see the class comment). */
        fun setMicrophone(on: Boolean) {
            if (microphone == on) return
            microphone = on
            running?.enterForeground()
        }

        /** A call in progress here begins or ends (TelecomCalls): the notification and type follow. */
        fun setCall(context: Context, ongoing: OngoingCall?) {
            if (call == ongoing) return
            call = ongoing
            val service = running
            if (service != null) service.enterForeground() else if (ongoing != null) start(context, "call")
        }

        private fun refresh(context: Context) {
            val service = running ?: return
            if (call != null) service.enterForeground()
            else context.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, build(context, false))
        }

        private fun build(context: Context, inCall: Boolean): Notification {
            val open = PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val ongoing = call
            if (inCall && ongoing != null) {
                val hangUp = (context.applicationContext as LinkApplication).notifications
                    .hangUpIntent(ongoing.notificationId, mapOf("call" to ongoing.callId))
                val builder = Notification.Builder(context, LinkNotifications.PRESENCE)
                    .setSmallIcon(R.drawable.ic_stat_phone)
                    .setContentTitle(ongoing.name)
                    .setContentText("通话中 · ${PresenceText.APP}")
                    .setContentIntent(open)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setUsesChronometer(true)
                    .setCategory(Notification.CATEGORY_CALL)
                    .setVisibility(Notification.VISIBILITY_PUBLIC)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    // The call in progress (CallStyle needs a foreground service or a full-screen intent).
                    val caller = android.app.Person.Builder().setName(ongoing.name).setImportant(true).build()
                    builder.setStyle(Notification.CallStyle.forOngoingCall(caller, hangUp))
                        .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                } else {
                    builder.addAction(Notification.Action.Builder(null as android.graphics.drawable.Icon?, "挂断", hangUp).build())
                }
                return builder.build()
            }
            val builder = Notification.Builder(context, LinkNotifications.PRESENCE)
                .setSmallIcon(if (online) R.drawable.ic_stat_phone else R.drawable.ic_stat_phone_off)
                .setContentTitle(PresenceText.title(title))
                .setContentText(PresenceText.text(tooltip))
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
            // Shown at once, like the menu-bar item, not after Android's 10-second grace period.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return builder.build()
        }
    }
}
