package com.rungic.helper

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Bundle

/**
 * Gives the 本机服务's token (handed over by the launcher, GrantProvider set_services_token) to
 * Rungic's Appine build, so its gateway passes the services' handshake (docs/126 §10 B):
 *
 *     contentResolver.call(Uri.parse("content://com.rungic.helper.token"), "services_token", null, null)
 *         ?.getString("token")   // null until a launcher has handed one over
 *
 * Only apps signed with the helper's key hold com.rungic.helper.permission.SERVICES_TOKEN
 * (protectionLevel signature, the manifest's android:permission). The framework checks it when a
 * caller acquires the provider, not on call() itself, so call() checks it again.
 */
class ServicesTokenProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val context = requireNotNull(context)
        if (context.checkCallingPermission(PERMISSION) != PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("needs $PERMISSION")
        }
        require(method == METHOD_SERVICES_TOKEN) { "unknown method $method" }
        return Bundle().apply { ServicesToken(context).token()?.let { putString(EXTRA_TOKEN, it) } }
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException("use call")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("use call")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("use call")

    companion object {
        const val PERMISSION = "com.rungic.helper.permission.SERVICES_TOKEN"
        const val METHOD_SERVICES_TOKEN = "services_token"
        const val EXTRA_TOKEN = "token"
    }
}
