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
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = HelperChannel(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onResume() {
        super.onResume()
        channel?.refresh()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        channel?.refresh()
    }
}
