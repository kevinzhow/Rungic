package com.rungic.helper

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * After a reboot (or an update of the helper): HelperService restores the 本机服务 by the 启动方式
 * (a wired host first, then 无线授权; nothing after 停止). BOOT_COMPLETED and MY_PACKAGE_REPLACED are
 * protected broadcasts, and both may start a connectedDevice foreground service, unless the vendor
 * stops the app first: the moto X70 force-stops an app whose 应用自启 is off and delivers
 * BOOT_COMPLETED again later without that allowance (ForegroundServiceStartNotAllowedException).
 * Then a notification asks the user to connect, which may start the service.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (!HelperState.setUp(context)) return
        try {
            HelperService.start(context, HelperService.ACTION_RESTORE)
        } catch (e: IllegalStateException) {
            Log.w("RungicHelper", "not allowed to start after boot", e)
            HelperNotifications(context).showNotStarted()
        }
    }
}
