package com.rungic.helper

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings

/**
 * This phone's wireless debugging as the helper sees and drives it: the settings Android keeps it
 * in (readable by any app; writable with WRITE_SECURE_SETTINGS, which the helper gets from its own
 * adb session), and the Settings pages the user turns it on in.
 */
object WirelessDebugging {
    /** Settings.Global.ADB_WIFI_ENABLED, hidden in the SDK; what Settings › Wireless debugging writes. */
    const val ADB_WIFI_ENABLED = "adb_wifi_enabled"

    fun developerOptionsOn(context: Context): Boolean =
        Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1

    fun on(context: Context): Boolean = Settings.Global.getInt(context.contentResolver, ADB_WIFI_ENABLED, 0) == 1

    fun canSwitch(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    /** Switches wireless debugging; false without WRITE_SECURE_SETTINGS. On a Wi-Fi network it has
     * not been allowed on, Android asks the user first and opens the port only after "Allow". */
    fun switch(context: Context, on: Boolean): Boolean = canSwitch(context) &&
        Settings.Global.putInt(context.contentResolver, ADB_WIFI_ENABLED, if (on) 1 else 0)

    /** Settings › About phone, where tapping the build number turns developer options on. */
    fun aboutPhone(): Intent = Intent(Settings.ACTION_DEVICE_INFO_SETTINGS).addFlags(FRESH_TASK)

    /** Developer options, scrolled to and highlighting the Wireless debugging row (its preference
     * key in AOSP Settings); a Settings app that ignores the extra still opens developer options. */
    fun developerOptions(): Intent = Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
        .putExtra(":settings:fragment_args_key", "toggle_adb_wireless")
        .addFlags(FRESH_TASK)

    // Without CLEAR_TASK an open Settings task only comes to the front, on whatever page the user
    // left it (seen on the X70: the button showed an accessibility page).
    private const val FRESH_TASK = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK
}
