package com.rungic.helper

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Flutter pages' view of the helper (lib/src/native.dart): the status as one map, sent again
 * whenever the link's state, a setting the helper reads (wireless debugging, developer options) or
 * the USB state changes; and the actions, each handed to HelperService, GatewayHub, the pairing
 * source or Settings. [confirmOnly] (ConfirmActivity, also over the lock screen): only the pairing
 * actions of the confirm page.
 */
class HelperChannel(private val activity: Activity, messenger: BinaryMessenger, private val confirmOnly: Boolean = false) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private val linkListener: (LinkState) -> Unit = { send() }
    private val gatewayListener: () -> Unit = { send() }
    private val settingsObserver = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) = send()
    }
    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = send()
    }
    /** Rows that change with time alone (a host's heartbeat going quiet) need a fresh status now and then. */
    private val tick = object : Runnable {
        override fun run() {
            send()
            main.postDelayed(this, TICK_MS)
        }
    }

    init {
        MethodChannel(messenger, ACTIONS).setMethodCallHandler(this)
        EventChannel(messenger, STATUS).setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        val resolver = activity.contentResolver
        for (name in listOf(WirelessDebugging.ADB_WIFI_ENABLED, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED)) {
            resolver.registerContentObserver(Settings.Global.getUriFor(name), false, settingsObserver)
        }
        activity.registerReceiver(usbReceiver, IntentFilter(WiredHost.ACTION_USB_STATE), Context.RECEIVER_NOT_EXPORTED)
        main.postDelayed(tick, TICK_MS)
        GatewayHub.observe(gatewayListener)
        HelperState.observe(linkListener) // sends the first status
        if (confirmOnly) return
        Pairing.source.refreshPeers()
        Thread({ HelperState.reconcile(activity.applicationContext) }, "rungic-helper-reconcile").start()
    }

    override fun onCancel(arguments: Any?) {
        main.removeCallbacks(tick)
        HelperState.stopObserving(linkListener)
        GatewayHub.stopObserving(gatewayListener)
        activity.contentResolver.unregisterContentObserver(settingsObserver)
        activity.unregisterReceiver(usbReceiver)
        sink = null
    }

    /** The activity's engine goes (no cancel comes from Dart then): stop listening, so nothing keeps the activity. */
    fun dispose() {
        if (sink != null) onCancel(null)
    }

    /** Back from Settings (permissions, 开发者选项): what changed there has no callback. */
    fun refresh() = send()

    private fun send() {
        main.post { sink?.success(status()) }
    }

    private fun status(): Map<String, Any?> {
        val context = activity
        val link = HelperState.link
        val grant = GrantSettings(context)
        val running = link as? LinkState.Running
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        return mapOf(
            "phase" to phase(link),
            "pairingWorking" to ((link as? LinkState.Pairing)?.working ?: false),
            "message" to ((link as? LinkState.Pairing)?.message ?: (link as? LinkState.Failed)?.message ?: running?.problem),
            "paired" to HelperState.paired(context),
            "developerOptions" to WirelessDebugging.developerOptionsOn(context),
            "wirelessDebugging" to WirelessDebugging.on(context),
            "secureSettings" to WirelessDebugging.canSwitch(context),
            "notifications" to (context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED),
            "onWifi" to (connectivity.getNetworkCapabilities(connectivity.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true),
            "startMode" to grant.startMode.code,
            "stoppedByUser" to grant.stoppedByUser,
            "pluggedIntoHost" to WiredHost.plugged(context),
            "hosts" to grant.hosts.toList(),
            "refusedHosts" to grant.refusedHosts.toList(),
            "startedBy" to (running?.by ?: grant.lastStartBy),
            "startedByHost" to (if (running != null) running.host else grant.lastStartHost),
            "startedAt" to (running?.since ?: grant.lastStartAt),
            "servicesBundled" to ServicesApk.bundled,
            "introSeen" to grant.introSeen,
            "wiredSilent" to grant.wiredSilent(context),
            "heartbeatHost" to grant.lastHeartbeatHost,
            "heartbeatAt" to grant.lastHeartbeatAt,
            "gateway" to GatewayHub.toMap(context),
            "pairing" to Pairing.source.pairingMap(context),
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = activity
        if (confirmOnly && call.method !in CONFIRM_METHODS) return result.notImplemented()
        when (call.method) {
            "openAboutPhone" -> context.startActivity(WirelessDebugging.aboutPhone())
            "openWirelessDebugging" -> context.startActivity(WirelessDebugging.developerOptions())
            "startPairing" -> {
                HelperService.start(context, HelperService.ACTION_PAIR)
                context.startActivity(WirelessDebugging.developerOptions())
            }
            "requestNotifications" -> requestNotifications()
            "promptAgain" -> HelperService.start(context, HelperService.ACTION_PROMPT_AGAIN)
            "start" -> HelperService.start(context, HelperService.ACTION_START)
            "stop" -> HelperService.start(context, HelperService.ACTION_STOP)
            "stopAndRevoke" -> HelperService.start(context, HelperService.ACTION_CLOSE)
            "setStartMode" -> context.startForegroundService(Intent(context, HelperService::class.java)
                .setAction(HelperService.ACTION_START_MODE)
                .putExtra(HelperService.EXTRA_START_MODE, call.argument<String>("mode")))
            "refuseHost" -> call.argument<String>("host")?.let { GrantSettings(context).refuse(it) }
            "allowHost" -> call.argument<String>("host")?.let { GrantSettings(context).allow(it) }
            // moto's 应用自启 page (com.motorola.deviceguard AutoRunMainActivity) is not exported:
            // the app's own page in Settings, the pages say where to go from there.
            "openAutostart" -> context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.packageName, null)))
            "setIntroSeen" -> GrantSettings(context).introSeen = true
            // 网关模式 (docs/129, GatewayHub).
            "gatewayRegister" -> GatewayHub.register(context, call.argument<String>("address").orEmpty())
            "gatewayConfirmRegister" -> GatewayHub.confirmRegistration(context)
            "gatewayCancelRegister" -> GatewayHub.cancelRegistration(differ = call.argument<Boolean>("differ") == true)
            "gatewayClearRegister" -> GatewayHub.clearRegistration()
            "gatewayRetry" -> GatewayHub.retry(context)
            "gatewayLeave" -> GatewayHub.leave(context, forgetIdentity = call.argument<Boolean>("forgetIdentity") == true)
            // A Link computer's pairing and the 配对连接 list (PairingSource).
            "pairConfirm" -> confirmPairing(call.argument<Int>("request") ?: -1, call.argument<Boolean>("accept") == true,
                call.argument<List<String>>("grants").orEmpty())
            "pairResume" -> Pairing.source.resume()
            "pairDone" -> Pairing.source.done()
            "pairForget" -> call.argument<String>("peer")?.let { Pairing.source.forget(it) }
            "pairGrant" -> call.argument<String>("peer")?.let {
                Pairing.source.grant(it, call.argument<String>("grant").orEmpty(), call.argument<Boolean>("allow") == true)
            }
            else -> return result.notImplemented()
        }
        send()
        result.success(null)
    }

    /**
     * 一致 only on an unlocked phone (Kevin 2026-12-23): over the lock screen the system asks for the
     * unlock first and 一致 goes once it succeeded (cancelled: nothing goes, the page stays). 不一致
     * needs no unlock.
     */
    private fun confirmPairing(request: Int, accept: Boolean, grants: List<String>) {
        val keyguard = activity.getSystemService(KeyguardManager::class.java)
        if (!accept || keyguard?.isKeyguardLocked != true) {
            Pairing.source.confirm(request, accept, grants)
            return
        }
        keyguard.requestDismissKeyguard(activity, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() {
                Pairing.source.confirm(request, true, grants)
            }
        })
    }

    /** Android's prompt; after two refusals Android stops showing it, so then the app's notification settings. */
    private fun requestNotifications() {
        val grant = GrantSettings(activity)
        if (grant.notificationPrompts < 2) {
            grant.notificationPrompts += 1
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
        } else {
            activity.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName))
        }
    }

    private fun phase(link: LinkState): String = when (link) {
        LinkState.Off -> "off"
        is LinkState.Pairing -> "pairing"
        LinkState.Starting -> "starting"
        is LinkState.Running -> "running"
        LinkState.WaitingForWifi -> "waitingWifi"
        LinkState.WaitingForWired -> "waitingWired"
        LinkState.StoppedByUser -> "stoppedByUser"
        LinkState.Paused -> "paused"
        is LinkState.Failed -> "failed"
        LinkState.Closing -> "closing"
    }

    companion object {
        const val ACTIONS = "com.rungic.helper/actions"
        const val STATUS = "com.rungic.helper/status"
        private const val REQUEST_NOTIFICATIONS = 1
        private const val TICK_MS = 30_000L
        private val CONFIRM_METHODS = setOf("pairConfirm", "pairDone")
    }
}
