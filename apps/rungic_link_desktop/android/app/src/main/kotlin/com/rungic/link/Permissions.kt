package com.rungic.link

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build

/**
 * Runtime permissions, asked at the moment they first matter (the microphone when a call's audio
 * or 麦克风测试 starts, notifications when the phone first comes online or the first notification
 * is posted). Asking needs the activity on screen: without it a microphone request answers false
 * at once and the notification request waits for the activity to come back.
 */
class Permissions(private val app: LinkApplication) {
    private val prefs = app.getSharedPreferences("permissions", Context.MODE_PRIVATE)
    private val waiting = HashMap<Int, Pair<String, MutableList<(Boolean) -> Unit>>>()
    private var nextCode = 0x524c
    private var notificationsWanted = false
    private var notificationsAsked = false

    fun granted(permission: String): Boolean = app.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /** Whether this app ever asked for [permission] (so not granted means refused). */
    fun asked(permission: String): Boolean = prefs.getBoolean(permission, false)

    fun request(permission: String, done: (Boolean) -> Unit) {
        if (granted(permission)) return done(true)
        val activity = app.resumedActivity ?: return done(false)
        // One dialog per permission: a second request joins the one on screen.
        waiting.values.firstOrNull { it.first == permission }?.let { it.second += done; return }
        val code = nextCode++
        waiting[code] = permission to mutableListOf(done)
        prefs.edit().putBoolean(permission, true).apply()
        activity.requestPermissions(arrayOf(permission), code)
    }

    fun onResult(code: Int, results: IntArray) {
        val (_, callbacks) = waiting.remove(code) ?: return
        val granted = results.firstOrNull() == PackageManager.PERMISSION_GRANTED
        callbacks.forEach { it(granted) }
    }

    /** The activity went away with dialogs open: their requests answer false. */
    fun activityGone() {
        val callbacks = waiting.values.flatMap { it.second }
        waiting.clear()
        callbacks.forEach { it(false) }
    }

    /** POST_NOTIFICATIONS (Android 13+), once per process run: now, or when the activity is next on screen. */
    fun wantNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || notificationsAsked) return
        if (granted(Manifest.permission.POST_NOTIFICATIONS)) return
        notificationsWanted = true
        askNotificationsIfWanted()
    }

    fun activityResumed() = askNotificationsIfWanted()

    private fun askNotificationsIfWanted() {
        if (!notificationsWanted || notificationsAsked || app.resumedActivity == null) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        notificationsAsked = true
        request(Manifest.permission.POST_NOTIFICATIONS) { }
    }
}
