package com.rungic.link

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log

/**
 * Staying connected while Link is not on screen (docs/123 "Android：常驻"), beyond LinkService
 * itself: Android's battery optimisation (Doze and App Standby cut the network of an app that is
 * not exempt; https://developer.android.com/training/monitoring-device-state/doze-standby), and the
 * autostart setting some makers add on top ([Autostart]). Settings' 后台运行 (Dart,
 * lib/src/app/background_care.dart) shows them; this side reports and opens the system's own
 * pages, nothing else.
 *
 * Calls and texts reach a Link whose connection Android cut through FCM (LinkPush), so the app no
 * longer asks for the exemption itself: Google Play lets only apps that cannot use FCM ask with
 * ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
 * (https://developer.android.com/training/monitoring-device-state/doze-standby#exemption-cases).
 * 后台运行 opens the system's list (ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS), where the person
 * can exempt Link to keep the link itself up.
 */
class BackgroundCare(private val app: LinkApplication) {
    private val power = app.getSystemService(PowerManager::class.java)

    fun batteryExempt(): Boolean = power.isIgnoringBatteryOptimizations(app.packageName)

    fun info(): Map<String, Any?> = mapOf(
        "batteryExempt" to batteryExempt(),
        "autostart" to Autostart.pointer(Build.MANUFACTURER, Build.BRAND),
    )

    /** The system's battery-optimisation list; false when it could not be opened. */
    fun openBatterySettings(): Boolean = open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))

    /** The app's page in Settings, where the makers keep their autostart switches. */
    fun openAppDetails() {
        open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app.packageName, null)))
    }

    private fun open(intent: Intent): Boolean = try {
        val activity = app.resumedActivity
        if (activity != null) activity.startActivity(intent) else app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: Exception) {
        Log.w(TAG, "cannot open ${intent.action}: $e")
        false
    }

    private companion object {
        const val TAG = "rl-background"
    }
}

/**
 * After a reboot (once the person has unlocked: the link's keys are in credential-protected
 * storage) and after Link is updated, LinkService comes back when a phone is paired; its start
 * starts the process, whose Flutter engine (LinkApplication) connects again. Both broadcasts are
 * exemptions from Android 12's limits on starting a foreground service from the background
 * (https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start).
 */
class LinkBoot : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val why = when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED -> "boot"
            Intent.ACTION_MY_PACKAGE_REPLACED -> "update"
            else -> return
        }
        if (LinkService.kept(context)) LinkService.start(context, why)
    }
}
