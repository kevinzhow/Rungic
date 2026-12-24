package com.rungic.helper

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.util.Log

/**
 * How a wired host (有线授权: the phone plugged into a Linux host, whose own adb starts
 * the 本机服务) reads the helper's 授权方式 settings and tells it what it did, over adb:
 *
 *     adb shell content call --uri content://com.rungic.helper.grant --method state
 *     adb shell content call --uri content://com.rungic.helper.grant --method wired_start --arg host-a
 *     adb shell content call --uri content://com.rungic.helper.grant --method wired_started --arg host-a
 *     adb shell content call --uri content://com.rungic.helper.grant --method wired_heartbeat --arg host-a
 *     adb shell content call --uri content://com.rungic.helper.grant --method gateway_id
 *
 * gateway_id (网关模式, docs/129): `id` = the helper's gateway identity's id while a gateway is
 * registered, else an empty Bundle; the gateway's cable follower reads `id=<64 hex>` from what adb
 * prints (`Result: Bundle[{id=…}]`) to know which of its host's adb devices is its phone.
 *
 * The services launcher itself (shell uid) calls set_services_token on every start, with the
 * token in the extras Bundle (docs/126 §10 B); the helper keeps it in its private storage.
 *
 * wired_start comes before the host starts the 本机服务: the first call registers the host by the
 * name it gives, and the answer (allowed=true|false, reason) applies the user's choices: 启动方式,
 * 停止 in the helper, 取消 on the host's row. wired_started comes after a start, so the helper shows
 * who started them. wired_heartbeat comes every 60 s while the phone is in the host's adb, so the
 * helper can tell when a host it is plugged into stopped answering (GrantRules.wiredSilent). The
 * host keeps to the answer; the helper cannot stop an adb shell itself.
 *
 * Only callers with android.permission.DUMP get here (the manifest's android:permission): adb's
 * shell has it, and an app can only get it from adb. The framework checks that permission when a
 * caller acquires the provider, not on call() itself, so call() checks it again.
 */
class GrantProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val context = requireNotNull(context)
        if (context.checkCallingPermission(DUMP) != PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("needs $DUMP (adb shell)")
        }
        val settings = GrantSettings(context)
        return when (method) {
            METHOD_STATE -> settings.toBundle()
            METHOD_WIRED_START -> {
                val host = host(arg)
                if (host !in settings.refusedHosts) settings.register(host)
                val answer = GrantRules.wiredStart(settings.startMode, settings.stoppedByUser, host in settings.refusedHosts)
                Log.i(TAG, "wired host $host asks to start the services: ${answer.reason}")
                settings.toBundle().apply {
                    putBoolean("allowed", answer.allowed)
                    putString("reason", answer.reason)
                }
            }
            METHOD_WIRED_STARTED -> {
                val host = host(arg)
                val answer = GrantRules.wiredStart(settings.startMode, settings.stoppedByUser, host in settings.refusedHosts)
                if (answer.allowed) {
                    val now = System.currentTimeMillis()
                    settings.recordStart(BY_WIRED, host, now)
                    HelperState.servicesStartedByWiredHost(host, now)
                    HelperNotifications(context).run {
                        updateOngoing(HelperState.link)
                        hideAttention()
                    }
                }
                Log.i(TAG, "wired host $host started the services (recorded: ${answer.allowed})")
                settings.toBundle().apply { putBoolean("recorded", answer.allowed) }
            }
            // While the phone is in its adb, a host says so every 60 s; the 有线授权 row tells when it went quiet.
            METHOD_WIRED_HEARTBEAT -> {
                val host = host(arg)
                if (host !in settings.refusedHosts) settings.register(host)
                settings.heartbeat(host, System.currentTimeMillis())
                settings.toBundle().apply { putBoolean("ok", true) }
            }
            // docs/126 §10 B: the launcher hands over the 本机服务's token on every start, in the
            // Bundle (never on a command line); only a shell-uid or root caller may set it.
            METHOD_SET_SERVICES_TOKEN -> {
                val token = extras?.getString(EXTRA_TOKEN)
                require(GrantRules.acceptsServicesToken(Binder.getCallingUid(), token)) {
                    "only uid 2000 or 0, with \"$EXTRA_TOKEN\" in the extras (base64url)"
                }
                ServicesToken(context).store(token!!)
                Log.i(TAG, "services token set by uid ${Binder.getCallingUid()}")
                Bundle().apply { putBoolean("ok", true) }
            }
            METHOD_GATEWAY_ID -> Bundle().apply { GatewayHub.helperId(context)?.let { putString("id", it) } }
            else -> throw IllegalArgumentException("unknown method $method")
        }
    }

    private fun host(arg: String?): String {
        require(GrantRules.validHostName(arg)) { "--arg must be the host's name ([A-Za-z0-9._-], up to 64)" }
        return arg!!
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException("use call")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("use call")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("use call")

    companion object {
        private const val TAG = "RungicHelper"
        const val DUMP = "android.permission.DUMP"
        const val METHOD_STATE = "state"
        const val METHOD_WIRED_START = "wired_start"
        const val METHOD_WIRED_STARTED = "wired_started"
        const val METHOD_WIRED_HEARTBEAT = "wired_heartbeat"
        const val METHOD_SET_SERVICES_TOKEN = "set_services_token"
        const val METHOD_GATEWAY_ID = "gateway_id"
        const val EXTRA_TOKEN = "token"
        const val BY_WIRED = "wired"
        const val BY_WIRELESS = "wireless"
    }
}
