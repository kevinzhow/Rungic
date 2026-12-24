package com.rungic.helper

import android.content.Context

/**
 * The 本机服务's token as the launcher handed it over (GrantProvider, set_services_token) or as the
 * helper read it with `Launcher token` over its own adb (HelperService): in the
 * helper's private storage, which no other app reads and which is not backed up
 * (allowBackup=false). Never logged. ServicesTokenProvider serves it to Rungic's own Appine build.
 */
class ServicesToken(context: Context) {
    private val prefs = context.getSharedPreferences("services", Context.MODE_PRIVATE)

    fun store(token: String) = check(prefs.edit().putString(KEY, token).remove(READ_TRIED).commit())

    /** Null until a launcher has handed one over. */
    fun token(): String? = prefs.getString(KEY, null)

    /** The helper switched wireless debugging on to read the missing token (once per missing token). */
    var readTried: Boolean
        get() = prefs.getBoolean(READ_TRIED, false)
        set(value) = check(prefs.edit().putBoolean(READ_TRIED, value).commit())

    private companion object {
        const val KEY = "token"
        const val READ_TRIED = "read_tried"
    }
}
