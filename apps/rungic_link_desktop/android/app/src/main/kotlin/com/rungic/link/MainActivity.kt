package com.rungic.link

import android.content.Intent
import android.os.Bundle
import android.view.SurfaceView
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode

/**
 * The window onto LinkApplication's engine. It never owns the engine: closing it leaves Dart and
 * the link running (behind LinkService's notification while a phone is paired).
 *
 * The window setup for the remote desktop (transparency, background, render mode, the video
 * view below Flutter) is RemoteSurface's MainActivity (android/app/src/main/kotlin/dev/
 * kevinzhow/rdp_client/MainActivity.kt at ef31d89); its comments say why each is so.
 *
 * Notification presses that open the app (接听, a tap) arrive here and go on to Dart; Android's
 * full-screen call screen opens it too. Only for a call does the activity show over the lock
 * screen and turn the screen on, until the call ends (LinkApplication.callEnded).
 */
class MainActivity : FlutterActivity() {
    private val app: LinkApplication get() = application as LinkApplication

    override fun getCachedEngineId(): String = LinkApplication.ENGINE_ID

    override fun shouldDestroyEngineWithHost(): Boolean = false

    // From RemoteSurface's MainActivity: the desktop's video is a SurfaceView below Flutter, which
    // shows through a transparent Flutter surface and a translucent window.
    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun getRenderMode(): RenderMode = RenderMode.surface

    override fun onCreate(savedInstanceState: Bundle?) {
        app.attach(this)
        super.onCreate(savedInstanceState)
        handle(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    override fun onResume() {
        super.onResume()
        app.activityResumed(this, true)
    }

    override fun onPause() {
        app.activityResumed(this, false)
        super.onPause()
    }

    override fun onDestroy() {
        app.detach(this)
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        app.permissions.onResult(requestCode, grantResults)
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        app.rdp?.excludeEdgeGesturesFrom(window.decorView)
    }

    private fun handle(intent: Intent?) {
        if (intent == null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val press = LinkNotifications.press(intent) ?: return
        // Consumed: a later recreation of the activity must not press it again.
        setIntent(Intent(this, MainActivity::class.java))
        if (press.kind == "call") showForCall(true)
        when (press.action) {
            LinkNotifications.ANSWER -> {
                app.answered = press.id
                app.notifications.cancel(press.id)
                // Telecom answers first (holding a SIM call in progress), then Dart on the phone.
                val forward = { app.native.notificationAction(press.id, press.action, null, press.info) }
                press.info["call"]?.let { app.telecom.pressAnswer(it, forward) } ?: forward()
            }
            LinkNotifications.OPEN -> app.native.notificationAction(press.id, press.action, null, press.info)
        }
    }

    fun showForCall(on: Boolean) {
        setShowWhenLocked(on)
        setTurnScreenOn(on)
    }

    /** A SurfaceView behind Flutter's view, only while a desktop session shows video
     * (RemoteSurface's MainActivity.createVideoView). */
    fun createVideoView(): SurfaceView {
        val content = findViewById<ViewGroup>(android.R.id.content)
        val video = SurfaceView(this)
        video.setZOrderMediaOverlay(true)
        video.isClickable = false
        video.isFocusable = false
        video.isFocusableInTouchMode = false
        content.addView(
            video,
            0,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        return video
    }
}
