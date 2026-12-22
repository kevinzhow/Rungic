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
 * CHANGE_WIFI_MULTICAST_STATE (bonsoir's discovery declares it as well). While a call's audio runs
 * the type gains `microphone`, without which Android silences the microphone once the app leaves
 * the screen; Android 14 allows adding it only while the app may use the microphone in the
 * foreground (a call taken from the screen or the notification's 接听 qualifies), so a refusal
 * leaves the connectedDevice type and the call goes on.
 *
 * START_NOT_STICKY, as SessionService: if Android kills the process nothing restarts it; the user
 * opens Link again.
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
        // startForeground first in any case: a service started with startForegroundService must.
        if (!enterForeground() || !kept) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun enterForeground(): Boolean {
        val connected = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        if (microphone) {
            try {
                startForeground(NOTIFICATION_ID, build(this), connected or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
                return true
            } catch (e: Exception) {
                Log.w(TAG, "microphone type refused: $e")
            }
        }
        return try {
            startForeground(NOTIFICATION_ID, build(this), connected)
            true
        } catch (e: Exception) {
            Log.w(TAG, "startForeground refused: $e")
            false
        }
    }

    companion object {
        private const val TAG = "rl-service"
        const val NOTIFICATION_ID = 1

        private var running: LinkService? = null
        private var kept = false
        private var microphone = false
        private var title = ""
        private var tooltip = ""
        private var online = false

        /** Dart's `status`: the presence's text, and whether the service should run ([paired]
         * null: Dart does not send it yet, see PresenceText.keep). */
        fun update(context: Context, title: String, tooltip: String, online: Boolean, paired: Boolean?) {
            this.title = title
            this.tooltip = tooltip
            this.online = online
            kept = PresenceText.keep(paired, online, kept)
            val service = running
            when {
                kept && service == null -> start(context)
                kept && service != null -> context.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, build(context))
                !kept && service != null -> {
                    service.stopForeground(STOP_FOREGROUND_REMOVE)
                    service.stopSelf()
                }
            }
        }

        private fun start(context: Context) {
            try {
                context.startForegroundService(Intent(context, LinkService::class.java))
            } catch (e: IllegalStateException) {
                // ForegroundServiceStartNotAllowedException (12+): the app is in the background.
                // The next `status` while Link is on screen starts it.
                Log.w(TAG, "cannot start from the background: $e")
            }
        }

        /** A call's audio starts or stops: the service's type follows (see the class comment). */
        fun setMicrophone(on: Boolean) {
            if (microphone == on) return
            microphone = on
            running?.enterForeground()
        }

        private fun build(context: Context): Notification {
            val open = PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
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
