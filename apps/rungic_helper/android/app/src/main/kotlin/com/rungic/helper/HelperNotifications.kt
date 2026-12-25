package com.rungic.helper

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.text.format.DateFormat

/**
 * The helper's notifications (design note v4.1: 36 pairing code, 38 ongoing, 40 paused, 40b neither): the
 * ongoing one HelperService runs under, the pairing-code one with a reply field so the user types
 * the code without leaving Settings' pairing dialog (the code is void once the dialog closes), and
 * the one that needs the user after a reboot. Framework Notification and RemoteInput only.
 *
 * 网关模式 adds no ongoing notification of its own (Kevin 2026-12-23, F): GatewayService runs under
 * the same one (the same id: Android keeps a notification two foreground services share until
 * neither uses it), with the 网关连接 as its first line; with HelperService not running it is the
 * 网关连接 alone. The only other one is a Link computer's pairing request (PairingPrompt).
 */
class HelperNotifications(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    init {
        // GatewayService's own ongoing channel in the first 网关模式 builds (2026-12-23 10:2x).
        manager.deleteNotificationChannel("gateway")
        manager.createNotificationChannels(listOf(
            NotificationChannel(CHANNEL_ONGOING, context.getString(R.string.channel_ongoing), NotificationManager.IMPORTANCE_LOW),
            // High: the pairing-code field pops up over Settings' pairing dialog.
            NotificationChannel(CHANNEL_PAIRING, context.getString(R.string.channel_pairing), NotificationManager.IMPORTANCE_HIGH),
            NotificationChannel(CHANNEL_ATTENTION, context.getString(R.string.channel_attention), NotificationManager.IMPORTANCE_HIGH),
        ))
    }

    /**
     * The one ongoing notification: the 本机服务 as HelperService has them, the 网关连接 on top while a
     * gateway is registered; the 网关连接 alone when HelperService does not run.
     */
    fun ongoing(state: LinkState): Notification {
        val gateway = GatewayHub.notice(context)
        val (title, text) = if (gateway != null && !HelperService.alive) gateway else {
            val (servicesTitle, servicesText) = servicesLines(state)
            servicesTitle to (if (gateway == null) servicesText else
                listOfNotNull(context.getString(R.string.gateway_line, gateway.first, gateway.second), servicesText).joinToString("\n"))
        }
        return Notification.Builder(context, CHANNEL_ONGOING)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(openApp())
            .addAction(Notification.Action.Builder(null, context.getString(R.string.action_view), openApp()).build())
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    private fun servicesLines(state: LinkState): Pair<String, String?> {
        return when (state) {
            is LinkState.Running -> context.getString(R.string.running_title) to
                DateFormat.format("MM-dd HH:mm", state.since).let { since ->
                    when (state.by) {
                        GrantProvider.BY_WIRED -> context.getString(R.string.running_text_wired, since, state.host)
                        GrantProvider.BY_WIRELESS -> context.getString(R.string.running_text_wireless, since)
                        else -> context.getString(R.string.running_text)
                    }
                }
            LinkState.WaitingForWired -> context.getString(R.string.waiting_wired_title) to context.getString(R.string.waiting_wired_text)
            LinkState.StoppedByUser -> context.getString(R.string.stopped_title) to context.getString(R.string.stopped_text)
            LinkState.WaitingForWifi -> context.getString(R.string.waiting_wifi_title) to context.getString(R.string.waiting_wifi_text)
            LinkState.Paused -> context.getString(R.string.paused_title, GrantSettings(context).hostName(context)) to context.getString(R.string.paused_text)
            is LinkState.Failed -> context.getString(R.string.failed_title) to state.message
            LinkState.Closing -> context.getString(R.string.closing_title) to null
            is LinkState.Pairing -> context.getString(if (state.working) R.string.pairing_working else R.string.pairing_title) to null
            LinkState.Starting, LinkState.Off -> context.getString(R.string.starting_title) to context.getString(R.string.starting_text)
        }
    }

    /** 36: the reply field for the 6-digit code; [message] replaces the text after a failure. */
    fun showPairing(working: Boolean, message: String? = null, alert: Boolean = false) {
        val builder = Notification.Builder(context, CHANNEL_PAIRING)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(context.getString(if (working) R.string.pairing_working else R.string.pairing_title))
            .setContentText(message ?: context.getString(R.string.pairing_text))
            .setStyle(Notification.BigTextStyle().bigText(message ?: context.getString(R.string.pairing_text)))
            .setOngoing(true)
            // Alerts (heads-up) when first posted and when the pairing dialog opens (alert), not on other updates.
            .setOnlyAlertOnce(!alert)
        if (!working) {
            val input = RemoteInput.Builder(KEY_PAIRING_CODE).setLabel(context.getString(R.string.pairing_input)).build()
            // Mutable: the system fills in the typed code. Explicit to HelperService, not exported.
            val reply = PendingIntent.getForegroundService(context, REQUEST_PAIRING_CODE,
                Intent(context, HelperService::class.java).setAction(HelperService.ACTION_PAIRING_CODE),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            builder.addAction(Notification.Action.Builder(null, context.getString(R.string.pairing_send), reply)
                .addRemoteInput(input)
                .setAllowGeneratedReplies(false)
                .build())
        }
        manager.notify(ID_PAIRING, builder.build())
    }

    fun hidePairing() = manager.cancel(ID_PAIRING)

    /** 40: after a reboot on a Wi-Fi network wireless debugging was not allowed on. */
    fun showPaused() {
        val again = PendingIntent.getForegroundService(context, REQUEST_PROMPT_AGAIN,
            Intent(context, HelperService::class.java).setAction(HelperService.ACTION_PROMPT_AGAIN),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val dismiss = PendingIntent.getForegroundService(context, REQUEST_NOT_THIS_WIFI,
            Intent(context, HelperService::class.java).setAction(HelperService.ACTION_NOT_THIS_WIFI),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(ID_ATTENTION, Notification.Builder(context, CHANNEL_ATTENTION)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(context.getString(R.string.paused_title, GrantSettings(context).hostName(context)))
            .setContentText(context.getString(R.string.paused_text))
            .setStyle(Notification.BigTextStyle().bigText(context.getString(R.string.paused_text)))
            .setContentIntent(openApp())
            .addAction(Notification.Action.Builder(null, context.getString(R.string.action_prompt_again), again).build())
            .addAction(Notification.Action.Builder(null, context.getString(R.string.action_not_this_wifi), dismiss).build())
            .build())
    }

    /**
     * 40b: neither 授权方式 can start the 本机服务 (after a reboot, or when they stopped): not
     * plugged into a host, and not on Wi-Fi, or (只用有线授权, [wiredOnly]) not plugged in.
     */
    fun showNeither(wiredOnly: Boolean) {
        val host = GrantSettings(context).hostName(context)
        val title = context.getString(if (wiredOnly) R.string.unplugged_title else R.string.neither_title, host)
        val text = context.getString(if (wiredOnly) R.string.unplugged_text else R.string.neither_text, host)
        val builder = Notification.Builder(context, CHANNEL_ATTENTION)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(openApp())
        if (!wiredOnly) {
            val wifi = PendingIntent.getActivity(context, REQUEST_WIFI_SETTINGS,
                Intent(Settings.ACTION_WIFI_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(Notification.Action.Builder(null, context.getString(R.string.action_wifi_settings), wifi).build())
        }
        manager.notify(ID_ATTENTION, builder.build())
    }

    /** After a reboot the system did not let the helper start itself (moto's 应用自启 off, for one). */
    fun showNotStarted() {
        val connect = PendingIntent.getForegroundService(context, REQUEST_CONNECT,
            Intent(context, HelperService::class.java).setAction(HelperService.ACTION_START),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(ID_ATTENTION, Notification.Builder(context, CHANNEL_ATTENTION)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(context.getString(R.string.not_started_title))
            .setContentText(context.getString(R.string.not_started_text))
            .setStyle(Notification.BigTextStyle().bigText(context.getString(R.string.not_started_text)))
            .setContentIntent(openApp())
            .addAction(Notification.Action.Builder(null, context.getString(R.string.action_connect), connect).build())
            .build())
    }

    /** The system restarted the 网关连接 in the background and did not let it into the foreground (GatewayService). */
    fun showGatewayStopped() {
        val connect = PendingIntent.getForegroundService(context, REQUEST_GATEWAY_START,
            Intent(context, GatewayService::class.java).setAction(GatewayService.ACTION_START),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(ID_GATEWAY_STOPPED, Notification.Builder(context, CHANNEL_ATTENTION)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(context.getString(R.string.gateway_stopped_title))
            .setContentText(context.getString(R.string.gateway_stopped_text))
            .setStyle(Notification.BigTextStyle().bigText(context.getString(R.string.gateway_stopped_text)))
            .setContentIntent(openApp())
            .addAction(Notification.Action.Builder(null, context.getString(R.string.action_connect), connect).build())
            .build())
    }

    fun hideGatewayStopped() = manager.cancel(ID_GATEWAY_STOPPED)

    fun hideAttention() = manager.cancel(ID_ATTENTION)

    fun updateOngoing(state: LinkState) = manager.notify(ID_ONGOING, ongoing(state))

    private fun openApp(): PendingIntent = PendingIntent.getActivity(context, REQUEST_OPEN,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_IMMUTABLE)

    companion object {
        const val ID_ONGOING = 1
        const val ID_PAIRING = 2
        const val ID_ATTENTION = 3
        const val ID_GATEWAY_STOPPED = 5      // 4: PairingPrompt
        const val KEY_PAIRING_CODE = "pairing_code"
        private const val CHANNEL_ONGOING = "ongoing"
        private const val CHANNEL_PAIRING = "pairing"
        private const val CHANNEL_ATTENTION = "attention"
        private const val REQUEST_OPEN = 1
        private const val REQUEST_PAIRING_CODE = 2
        private const val REQUEST_PROMPT_AGAIN = 3
        private const val REQUEST_NOT_THIS_WIFI = 4
        private const val REQUEST_CONNECT = 5
        private const val REQUEST_WIFI_SETTINGS = 6
        private const val REQUEST_GATEWAY_START = 8   // 7: PairingPrompt
    }
}
