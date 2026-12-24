package com.rungic.helper

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import com.rungic.helper.gateway.PairingDesk

/**
 * A Rungic Link computer asks to pair (Kevin 2026-12-23, A): a heads-up notification on its own
 * high-importance channel, the six digits on it (also over the lock screen), whose tap opens
 * ConfirmActivity; a full-screen intent as well when the system lets the helper use one
 * (NotificationManager.canUseFullScreenIntent), once per request, else the heads-up alone. Nothing
 * while the helper's own page is in front: it shows the confirm page itself. No 一致 on the
 * notification: 一致 needs the phone unlocked (HelperChannel). Gone when the request ends.
 * Main thread only.
 */
object PairingPrompt {
    private const val CHANNEL = "pair_request"
    private const val ID = 4
    private const val REQUEST_OPEN = 7

    /** The request on the notification now, and the last one a full-screen intent went with. */
    private var posted: PairingDesk.Request? = null
    private var decided: Int? = null

    fun update(context: Context, request: PairingDesk.Request?, host: String, inFront: Boolean) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val firstLook = request != null && decided != request.id
        if (request != null) decided = request.id
        if (request == null || inFront) {
            if (posted != null) manager.cancel(ID)
            posted = null
            return
        }
        if (posted == request) return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.channel_pair_request),
            NotificationManager.IMPORTANCE_HIGH).apply { lockscreenVisibility = Notification.VISIBILITY_PUBLIC })
        val open = PendingIntent.getActivity(context, REQUEST_OPEN,
            Intent(context, ConfirmActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val name = request.name.ifEmpty { context.getString(R.string.pair_request_someone) }
        val text = context.getString(if (request.accepted) R.string.pair_request_accepted else R.string.pair_request_text,
            spaced(request.code), name)
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_helper)
            .setContentTitle(context.getString(R.string.pair_request_title, name, host))
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_STATUS)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            // The gateway gives up after 60 s; the desk ends it soon after, this is only a backstop.
            .setTimeoutAfter(PairingDesk.REQUEST_MS + PairingDesk.GRACE_MS * 2)
        // Only when the request first shows up, not when the helper's page goes to the back later.
        if (firstLook && fullScreenAllowed(manager)) builder.setFullScreenIntent(open, true)
        manager.notify(ID, builder.build())
        posted = request
    }

    private fun fullScreenAllowed(manager: NotificationManager): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE || manager.canUseFullScreenIntent()

    private fun spaced(code: String) = if (code.length == 6) "${code.substring(0, 3)} ${code.substring(3)}" else code
}
