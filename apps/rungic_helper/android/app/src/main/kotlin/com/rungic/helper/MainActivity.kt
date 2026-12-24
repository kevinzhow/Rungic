package com.rungic.helper

import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** The helper's pages (lib/), talking to the rest of the app through [HelperChannel]. */
class MainActivity : FlutterActivity() {
    private var channel: HelperChannel? = null

    /**
     * Opened while HelperService is not running (the helper was force-stopped, or the vendor
     * stopped it at boot): it comes back to watch the services and to take their token, which a
     * start meanwhile could not hand over (docs/126 §10). Not after 停止.
     */
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!HelperService.alive && HelperState.setUp(this) && !GrantSettings(this).stoppedByUser) {
            HelperService.start(this, HelperService.ACTION_RESUME)
        }
        if (!GatewayService.alive && GatewaySettings(this).configured) GatewayService.start(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = HelperChannel(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.dispose()
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        channel?.refresh()
        // In front, the page shows a Link computer's request itself: no pairing notification.
        GatewayHub.front(this, shown = true)
    }

    override fun onPause() {
        GatewayHub.front(this, shown = false)
        super.onPause()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        channel?.refresh()
    }
}
