package com.rungic.link

import android.content.ActivityNotFoundException
import android.content.ClipboardManager
import android.content.Intent
import android.util.Log
import android.webkit.MimeTypeMap
import android.widget.Toast
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * `rungic_link/android` (docs/124 §7), the counterpart of macos/Runner/AndroidScreenNative.swift:
 *
 * - `keyCapture`, `dropTarget`: nothing to do here (no menu bar taking ⌘ keys, no files dragged
 *   onto the window); `drop` is never sent.
 * - `pasteboardChangeCount`: a counter like NSPasteboard.changeCount. Android tells an app about
 *   clipboard changes only while it is in the foreground, so the counter also moves when the
 *   clip's timestamp (ClipDescription, read without reading the content) differs from the last
 *   one seen: a copy made in another app counts once Link is back on screen.
 * - `revealFile`: opens a file brought from the phone in an app that views it (ACTION_VIEW through
 *   the FileProvider of AndroidManifest.xml, read-only grant). Android has no file manager to
 *   reveal a file in; when no app takes the file type a toast says so and the call still
 *   answers null, as on macOS (Dart calls it unawaited).
 */
class AndroidScreenNative(private val app: LinkApplication, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val clipboard = app.getSystemService(ClipboardManager::class.java)
    private var changes = 0
    private var lastStamp: Long? = null

    init {
        MethodChannel(messenger, "rungic_link/android").setMethodCallHandler(this)
        lastStamp = stamp()
        clipboard.addPrimaryClipChangedListener {
            if (!noticeStamp()) changes++
        }
    }

    /** The current clip's timestamp, or null when Android does not say (no clip, or in the background). */
    private fun stamp(): Long? = try { clipboard.primaryClipDescription?.timestamp } catch (e: Exception) { null }

    /** Counts a change if the clip's timestamp moved; whether it did. */
    private fun noticeStamp(): Boolean {
        val now = stamp() ?: return false
        if (now == lastStamp) return false
        lastStamp = now
        changes++
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "keyCapture", "dropTarget" -> result.success(null)
            "pasteboardChangeCount" -> {
                noticeStamp()
                result.success(changes)
            }
            "revealFile" -> revealFile(call.argument<String>("path"), result)
            else -> result.notImplemented()
        }
    }

    private fun revealFile(path: String?, result: MethodChannel.Result) {
        if (path == null) return result.success(null)
        try {
            val file = File(path).canonicalFile
            val uri = FileProvider.getUriForFile(app, "${app.packageName}.files", file)
            val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            (app.resumedActivity ?: app).startActivity(view)
            result.success(null)
        } catch (e: ActivityNotFoundException) {
            Toast.makeText(app, "没有能打开这个文件的应用", Toast.LENGTH_SHORT).show()
            result.success(null)
        } catch (e: IllegalArgumentException) {
            // Outside the FileProvider's paths (res/xml/file_paths.xml).
            Log.w(TAG, "revealFile $path: $e")
            Toast.makeText(app, "这个文件不能交给别的应用打开", Toast.LENGTH_SHORT).show()
            result.success(null)
        }
    }

    private companion object { const val TAG = "rl-android" }
}
