// From Myoland/RemoteSurface, android/app/src/main/kotlin/dev/kevinzhow/rdp_client/Diagnostics.kt
// at commit ef31d89bb0802c76e6580324ec17fc170198924b, reduced to the two calls RdpTexturePlugin.kt
// and VideoTextures.kt make (i, w). RemoteSurface's diagnostics ring (nativeStart/nativeAppend
// into the app's files) and its zip export with the share sheet (DiagnosticsProvider) are not
// part of Rungic Link: here the lines go to logcat only.

package dev.kevinzhow.rdp_client

import android.util.Log

object Diagnostics {
    fun i(tag: String, message: String) { Log.i(tag, message) }
    fun w(tag: String, message: String) { Log.w(tag, message) }
}
