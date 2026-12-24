package com.rungic.helper

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * The confirm page alone (lib/main.dart confirmMain): a Rungic Link computer's six digits, 一致 /
 * 不一致 and what it may use, opened from PairingPrompt's notification, full screen when the system
 * allows. It shows over the lock screen (manifest: showWhenLocked, turnScreenOn) and offers nothing
 * else there; its channel takes only the pairing actions, and 一致 asks for the phone to be unlocked
 * first (HelperChannel). Its own task, out of the recents.
 */
class ConfirmActivity : FlutterActivity() {
    private var channel: HelperChannel? = null

    override fun getDartEntrypointFunctionName(): String = "confirmMain"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = HelperChannel(this, flutterEngine.dartExecutor.binaryMessenger, confirmOnly = true)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.dispose()
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        channel?.refresh()
        GatewayHub.front(this, shown = true)
    }

    override fun onPause() {
        super.onPause()
        GatewayHub.front(this, shown = false)
    }
}
