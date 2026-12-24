package com.rungic.helper

import android.app.RemoteInput
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.SystemClock
import android.util.Log
import io.github.muntashirakon.adb.android.AdbMdns
import java.net.InetAddress

/**
 * The helper's foreground service: it holds the ongoing notification while the link is on, and
 * does every adb step on one worker thread, one at a time:
 *
 * - pairing: the code from the notification's reply field, then this phone's pairing port by
 *   mDNS, then libadb-android's pairing;
 * - starting the link (after pairing, after a reboot, on request): wait for Wi-Fi, switch wireless
 *   debugging on with WRITE_SECURE_SETTINGS when it is off, connect to this phone's own adbd, grant
 *   WRITE_SECURE_SETTINGS the first time, start the shell-uid services and check them;
 * - closing the link: stop the services, take the grant back, switch wireless debugging off, and
 *   forget the key.
 *
 * A second thread watches the services' ports, so a long step on the first one neither hides
 * what runs nor holds back a recovery: every 60 s, and soon after a change of USB state (a USB
 * function switch takes them down with adbd, WatchSchedule).
 *
 * Only the helper's own activity, boot receiver and notifications start it (not exported).
 */
class HelperService : Service() {
    private lateinit var notifications: HelperNotifications
    private lateinit var worker: Handler
    private val thread = HandlerThread("rungic-helper-adb")
    private lateinit var watcher: Handler
    private val watchThread = HandlerThread("rungic-helper-watch")
    /** When the watch looks next and what it does then (watch thread only). */
    private val schedule = WatchSchedule(WATCH_MS, WATCH_RECHECK_MS)
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null
    /** While the pairing notification is up: this phone's pairing port, once Settings advertises it. */
    private var pairingWatch: AdbMdns? = null
    @Volatile private var pairingPort: Pair<InetAddress, Int>? = null

    /** The watch's one look: posted on the watch thread only, so looks never overlap. */
    private val watch = object : Runnable {
        override fun run() {
            watcher.postDelayed(this, checkServices())
        }
    }

    /** USB_STATE, delivered on the watch thread (registered with [watcher]): a change brings the
     * watch's next look forward (WatchSchedule.usbState). */
    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val extras = intent.extras ?: return
            @Suppress("DEPRECATION")
            val state = extras.keySet().mapNotNull { key -> (extras.get(key) as? Boolean)?.let { key to it } }.toMap()
            val change = schedule.usbState(SystemClock.uptimeMillis(), state) ?: return
            val lookIn = change.lookInMs
            Log.i(TAG, "USB state changed ${change.changed}: " +
                if (lookIn != null) "the watch looks in $lookIn ms" else "the watch's planned look comes first")
            if (lookIn != null) {
                // The one planned look moves; it is never there twice.
                watcher.removeCallbacks(watch)
                watcher.postDelayed(watch, lookIn)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        notifications = HelperNotifications(this)
        thread.start()
        worker = Handler(thread.looper)
        watchThread.start()
        watcher = Handler(watchThread.looper)
        watcher.postDelayed(watch, schedule.started(SystemClock.uptimeMillis()))
        registerReceiver(usbReceiver, IntentFilter(WiredHost.ACTION_USB_STATE), null, watcher, Context.RECEIVER_NOT_EXPORTED)
        alive = true
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(HelperNotifications.ID_ONGOING, notifications.ongoing(HelperState.link),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        when (intent?.action) {
            ACTION_PAIR -> {
                set(LinkState.Pairing(working = false))
                notifications.showPairing(working = false)
                worker.post { watchPairingPort() }
            }
            ACTION_PAIRING_CODE -> {
                val code = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(HelperNotifications.KEY_PAIRING_CODE)
                worker.post { pair(code?.toString().orEmpty()) }
            }
            // The user asks (helper's page, a notification): this also ends 停止.
            ACTION_START, ACTION_PROMPT_AGAIN -> {
                GrantSettings(this).stoppedByUser = false
                worker.post { startLink(promptAgain = intent.action == ACTION_PROMPT_AGAIN, unattended = false) }
            }
            // After a reboot or an update: the 启动方式 and 停止 decide.
            ACTION_RESTORE -> worker.post { startLink(promptAgain = false, unattended = true) }
            // The page opened without this service (MainActivity): as after a crash, nothing
            // starts what someone stopped.
            ACTION_RESUME -> worker.post { startLink(promptAgain = false, unattended = true, recovery = true) }
            ACTION_START_MODE -> setStartMode(StartMode.of(intent.getStringExtra(EXTRA_START_MODE)))
            ACTION_NOT_THIS_WIFI -> notifications.hideAttention()
            // 停止 counts from the moment the user chose it, even while a start is under way on
            // the worker: that start sees it and gives up (stopAsked), and nothing starts them again.
            ACTION_STOP, ACTION_CLOSE -> {
                GrantSettings(this).stoppedByUser = true
                set(LinkState.Closing)
                worker.post { stopServices(revoke = intent.action == ACTION_CLOSE) }
            }
            else -> worker.post { startLink(promptAgain = false, unattended = true) }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        alive = false
        // GatewayService still runs under the same notification: the 网关连接 alone from now on.
        if (GatewayService.alive) notifications.updateOngoing(HelperState.link)
        unregisterReceiver(usbReceiver)
        watcher.removeCallbacks(watch)
        stopWaitingForWifi()
        stopWatchingPairingPort()
        watchThread.quitSafely()
        thread.quitSafely()
        super.onDestroy()
    }

    private fun set(state: LinkState) {
        HelperState.set(state)
        notifications.updateOngoing(state)
    }

    /** When Settings opens its pairing dialog, the pairing notification alerts again, so its reply
     * field pops up over the dialog (the user need not pull the shade down). */
    private fun watchPairingPort() {
        if (pairingWatch != null) return
        val identity = HelperIdentity(this).loadOrCreate()
        pairingWatch = SelfAdb(this, identity).watchPairingPort { found ->
            val opened = found != null && pairingPort?.second != found.second
            pairingPort = found
            Log.i(TAG, "pairing port: ${found?.second ?: "gone"}")
            if (opened) notifications.showPairing(working = false, alert = true)
        }
    }

    private fun stopWatchingPairingPort() {
        pairingWatch?.stop()
        pairingWatch = null
        pairingPort = null
    }

    private fun pair(code: String) {
        if (!Regex("\\d{6}").matches(code.trim())) {
            notifications.showPairing(working = false, message = getString(R.string.pairing_bad_code))
            return
        }
        notifications.showPairing(working = true)
        set(LinkState.Pairing(working = true))
        val failure = try {
            val adb = SelfAdb(this, HelperIdentity(this).loadOrCreate())
            val (host, port) = pairingPort ?: adb.findPairingPort(PAIRING_PORT_TIMEOUT_MS)
                ?: throw IllegalStateException("no pairing port")
            Log.i(TAG, "pairing with $host:$port")
            adb.pairWith(host, port, code.trim())
            null
        } catch (e: Exception) {
            Log.w(TAG, "pairing failed", e)
            e.message ?: e.javaClass.simpleName
        }
        if (failure != null) {
            set(LinkState.Pairing(working = false, message = failure))
            notifications.showPairing(working = false, message = getString(R.string.pairing_failed, failure))
            return
        }
        Log.i(TAG, "paired")
        stopWatchingPairingPort()
        HelperState.setPaired(this, true)
        notifications.hidePairing()
        startLink(promptAgain = false, unattended = false)
    }

    /** The user chose 停止 (now or earlier, see onStartCommand). */
    private fun stopAsked(): Boolean = GrantSettings(this).stoppedByUser

    /** [recovery]: the watch found the services gone; they start again only after a crash. */
    private fun startLink(promptAgain: Boolean, unattended: Boolean, recovery: Boolean = false) {
        val grant = GrantSettings(this)
        if (grant.stoppedByUser) {
            if (HelperState.link !is LinkState.Closing) set(LinkState.StoppedByUser)
            return
        }
        // Already running (after an update of the helper, or back before a recovery got here): say
        // so at once rather than wait 60 s for a host to start what runs.
        if (unattended && ServicesApk.listening()) {
            HelperState.observed(this, listening = true)?.let { notifications.updateOngoing(it) }
            readMissingToken()
            return
        }
        if (grant.startMode == StartMode.WIRED) {
            // 只用有线授权: the phone's wireless debugging stays off (Kevin's rule, design 4.1).
            if (WirelessDebugging.on(this) && WirelessDebugging.canSwitch(this)) WirelessDebugging.switch(this, false)
            set(LinkState.WaitingForWired)
            if (unattended && !WiredHost.plugged(this)) notifications.showNeither(wiredOnly = true)
            return
        }
        if (unattended && grant.startMode == StartMode.AUTO && WiredHost.plugged(this) && waitForWiredHost()) return
        if (stopAsked()) return
        val identity = HelperIdentity(this).load()
        if (!HelperState.paired(this) || identity == null) {
            set(LinkState.Off)
            stopSelf()
            return
        }
        if (!onWifi()) {
            set(LinkState.WaitingForWifi)
            waitForWifi()
            if (unattended && !WiredHost.plugged(this)) notifications.showNeither(wiredOnly = false)
            return
        }
        set(LinkState.Starting)
        if (promptAgain) WirelessDebugging.switch(this, false)
        val switchedOn = !WirelessDebugging.on(this) && WirelessDebugging.switch(this, true)
        Log.i(TAG, "start: wireless debugging on=${WirelessDebugging.on(this)} switchedOn=$switchedOn")
        val outcome = withSelfAdb(identity) { adb -> startServices(adb, recovery) }
        // A 停止 that came in meanwhile is next on the worker: it shows what happens then.
        if (stopAsked()) return
        set(outcome)
        // Wireless debugging is on only while the helper needs it (coordinator 2026-12-23): off
        // again once the services answer; they keep running (hlp-ev 20261223T042058Z-s14).
        if (outcome is LinkState.Running || outcome == LinkState.Off) switchWirelessDebuggingOff()
    }

    /**
     * Runs [steps] on a fresh connection to this phone's own adbd, once more on another one when
     * a command got no answer (libadb-android's missed answer, SelfAdb.run); every step is safe to
     * repeat. Failures come back as LinkState.Failed.
     */
    private fun withSelfAdb(identity: HelperIdentity.Loaded, steps: (SelfAdb) -> LinkState): LinkState {
        for (attempt in 1..START_ATTEMPTS) {
            val adb = SelfAdb(this, identity)
            try {
                return steps(adb)
            } catch (e: SelfAdb.NoAnswer) {
                Log.w(TAG, "attempt $attempt: ${e.message}")
                if (attempt == START_ATTEMPTS) return LinkState.Failed(e.message ?: "no answer")
            } catch (e: Exception) {
                Log.w(TAG, "adb steps failed", e)
                return LinkState.Failed(e.message ?: e.javaClass.simpleName)
            } finally {
                runCatching { adb.disconnect() }
            }
        }
        return LinkState.Failed("no answer")
    }

    /**
     * The launcher hands the services' token over on every start (GrantProvider); a start while
     * the helper was not running (force-stopped, being installed) does not reach it. Then the
     * helper reads it itself (ServicesRules.readsMissingToken): wireless debugging on for that and
     * off again, whatever happened.
     */
    private fun readMissingToken() {
        val tokens = ServicesToken(this)
        val identity = HelperIdentity(this).load() ?: return
        if (!ServicesRules.readsMissingToken(tokens.token() != null, tokens.readTried, HelperState.paired(this),
                GrantSettings(this).startMode, onWifi()) || !WirelessDebugging.canSwitch(this)) return
        tokens.readTried = true
        val wasOn = WirelessDebugging.on(this)
        Log.i(TAG, "reading the missing services token (wireless debugging on=$wasOn)")
        try {
            if (!wasOn) WirelessDebugging.switch(this, true)
            withSelfAdb(identity) { adb ->
                if (adb.connectSelf(CONNECT_TIMEOUT_MS)) takeServicesToken(adb) else Log.w(TAG, "no wireless-debugging port for the token")
                HelperState.link
            }
        } finally {
            if (!wasOn) switchWirelessDebuggingOff()
        }
    }

    /** The token as the launcher prints it, kept like a handed-over one; never logged. */
    private fun takeServicesToken(adb: SelfAdb) {
        val read = adb.run(FixedCommand.SERVICES_TOKEN)
        val token = read.output.trim()
        if (read.ok && GrantRules.servicesToken(token)) {
            ServicesToken(this).store(token)
            Log.i(TAG, "services token read from the launcher")
        } else {
            Log.w(TAG, "no services token from the launcher (exit ${read.exitStatus})")
        }
    }

    private fun switchWirelessDebuggingOff() {
        val off = WirelessDebugging.switch(this, false)
        Log.i(TAG, "wireless debugging off again: $off")
    }

    /**
     * Connects to this phone's own adbd, grants WRITE_SECURE_SETTINGS if needed and starts the
     * 本机服务 unless they already answer (whoever started them): first the bundled services APK
     * when the phone has none or only the helper's own older copy (GrantRules.putsServicesApk),
     * then the launcher's start, then its status until every service answers.
     */
    private fun startServices(adb: SelfAdb, recovery: Boolean): LinkState {
        if (!adb.connectSelf(CONNECT_TIMEOUT_MS)) {
            // Wireless debugging did not open its port: on a Wi-Fi network it was never allowed on,
            // Android is waiting for the user's "Allow" (design 40).
            Log.w(TAG, "no wireless-debugging port (on=${WirelessDebugging.on(this)})")
            notifications.showPaused()
            return LinkState.Paused
        }
        notifications.hideAttention()
        if (!WirelessDebugging.canSwitch(this)) {
            Log.i(TAG, "grant: ${adb.run(FixedCommand.GRANT_SECURE_SETTINGS)}")
        }
        val before = ServicesStatus.parse(adb.run(FixedCommand.SERVICES_STATUS))
        Log.i(TAG, "services status before: $before")
        if (before.answering) {
            takeServicesToken(adb)
            return running(before)
        }
        // Gone after the launcher's stop (another starter, or a host for the user): not a crash.
        if (recovery && !ServicesRules.recovers(stopAsked(), adb.run(FixedCommand.SERVICES_ENABLED).ok)) {
            Log.i(TAG, "the services were stopped on purpose: not starting them again")
            return LinkState.Off
        }
        if (stopAsked()) return LinkState.StoppedByUser
        if (!ServicesApk.bundled) return LinkState.Failed(getString(R.string.failed_no_services_apk))
        val onPhone = adb.run(FixedCommand.SERVICES_APK_SHA256).output.trim()
        val settings = GrantSettings(this)
        if (GrantRules.putsServicesApk(onPhone, BuildConfig.SERVICES_APK_SHA256, settings.servicesApkPut)) {
            val put = ServicesApk.open(this).use { adb.upload(FixedUpload.SERVICES_APK, it, BuildConfig.SERVICES_APK_SIZE) }
            Log.i(TAG, "services APK put on the phone (was ${onPhone.ifEmpty { "missing" }}): $put")
            if (!put.ok) return LinkState.Failed(put.output.ifEmpty { "could not put the services APK on the phone" })
            settings.servicesApkPut = BuildConfig.SERVICES_APK_SHA256
            // A supervisor that still runs holds the old file: stop it so the start uses the new one.
            if (before.running) Log.i(TAG, "services stop for the new APK: ${adb.run(FixedCommand.SERVICES_STOP)}")
        }
        if (stopAsked()) return LinkState.StoppedByUser
        val started = adb.run(FixedCommand.SERVICES_START)
        Log.i(TAG, "services start: $started")
        if (!started.ok) return LinkState.Failed(started.output.ifEmpty { "services start exit ${started.exitStatus}" })
        // start returns once the supervisor runs; the services answer a moment later (docs/126 §4).
        var status = ServicesStatus.parse(adb.run(FixedCommand.SERVICES_STATUS))
        val until = System.currentTimeMillis() + ANSWER_WAIT_MS
        while (!status.answering && System.currentTimeMillis() < until) {
            Thread.sleep(ANSWER_POLL_MS)
            status = ServicesStatus.parse(adb.run(FixedCommand.SERVICES_STATUS))
        }
        Log.i(TAG, "services status: $status")
        if (!status.answering) return LinkState.Failed(getString(R.string.failed_not_answering, ANSWER_WAIT_MS / 1000))
        takeServicesToken(adb)
        return running(status)
    }

    /** The running services as the launcher's status names them: by whom (grant, starter), since when. */
    private fun running(status: ServicesStatus): LinkState.Running {
        val by = if (status.grant == GrantProvider.BY_WIRED) GrantProvider.BY_WIRED else GrantProvider.BY_WIRELESS
        val host = status.starter.takeIf { by == GrantProvider.BY_WIRED }
        val since = status.since ?: System.currentTimeMillis()
        GrantSettings(this).recordStart(by, host, since)
        return LinkState.Running(since, by, host)
    }

    /**
     * The watch's look at the 本机服务's ports (the helper keeps wireless debugging off, so it
     * cannot ask the launcher): what is shown follows them (ServicesRules.shown), and when they
     * went quiet twice while the helper had them running and the user did not press 停止, the
     * helper starts them again as after a reboot (design 4.1, fallback 2: 被杀后), if they crashed
     * (startServices). Returns when to look next (WatchSchedule).
     */
    private fun checkServices(): Long {
        val listening = ServicesApk.listening()
        val look = schedule.look(SystemClock.uptimeMillis(), HelperState.link is LinkState.Running, listening, stopAsked())
        when (look.action) {
            ServicesRules.Watch.LOOK_AGAIN -> Log.i(TAG, "the services' ports are quiet: looking again in ${look.nextMs} ms")
            ServicesRules.Watch.RECOVER -> {
                Log.w(TAG, "the services' ports went quiet: starting them again if they crashed")
                set(LinkState.Off)
                worker.post { startLink(promptAgain = false, unattended = true, recovery = true) }
            }
            ServicesRules.Watch.FINE -> HelperState.observed(this, listening)?.let { notifications.updateOngoing(it) }
        }
        return look.nextMs
    }

    /** 自动（有线优先） after a reboot while plugged into a host with USB debugging: the host gets
     * [WIRED_WAIT_MS] to start the 本机服务 (it reports through GrantProvider) before 无线授权. */
    private fun waitForWiredHost(): Boolean {
        set(LinkState.WaitingForWired)
        val until = System.currentTimeMillis() + WIRED_WAIT_MS
        while (System.currentTimeMillis() < until) {
            if (stopAsked()) return true
            val link = HelperState.link
            if (link is LinkState.Running && link.by == GrantProvider.BY_WIRED) {
                notifications.updateOngoing(link)
                notifications.hideAttention()
                return true
            }
            Thread.sleep(1_000)
        }
        Log.i(TAG, "no wired host started the services within ${WIRED_WAIT_MS} ms: 无线授权")
        return false
    }

    private fun setStartMode(mode: StartMode) {
        GrantSettings(this).startMode = mode
        Log.i(TAG, "start mode: ${mode.code}")
        if (mode == StartMode.WIRED && WirelessDebugging.on(this) && WirelessDebugging.canSwitch(this)) WirelessDebugging.switch(this, false)
        if (HelperState.link !is LinkState.Running) worker.post { startLink(promptAgain = false, unattended = true) }
    }

    /**
     * 停止 (design 39): the 本机服务 stop, and neither a host nor the helper starts them again until
     * the user does in the helper (recorded in onStartCommand). With [revoke] (停止并撤销) the
     * helper also takes its grant back, switches wireless debugging off and forgets its adb key.
     * What is shown afterwards is what the launcher (or, without an answer, the ports) says: if
     * they still run, they show as running with why the stop did not work, and 停止 can be tried
     * again; the grant and the key stay until a stop works.
     */
    private fun stopServices(revoke: Boolean) {
        val identity = HelperIdentity(this).load()
        if (identity == null) {
            // Without a key (有线授权 only) the host stops them: it reads stopped_by_user.
            set(stillRunningOr(getString(R.string.stop_waits_for_host)))
            return
        }
        if (!WirelessDebugging.on(this)) WirelessDebugging.switch(this, true)
        var problem: String? = null
        val outcome = withSelfAdb(identity) { adb ->
            if (!adb.connectSelf(CONNECT_TIMEOUT_MS)) throw IllegalStateException(getString(R.string.no_wireless_port))
            val stop = adb.run(FixedCommand.SERVICES_STOP)
            Log.i(TAG, "services stop: $stop")
            val after = ServicesStatus.parse(adb.run(FixedCommand.SERVICES_STATUS))
            Log.i(TAG, "services status after the stop: $after")
            if (!ServicesRules.stopped(stop, after)) {
                problem = getString(R.string.stop_left_running, stop.exitStatus?.toString() ?: "?")
                val host = after.starter.takeIf { after.grant == GrantProvider.BY_WIRED }
                return@withSelfAdb LinkState.Running(after.since ?: 0, after.grant.orEmpty(), host, problem)
            }
            if (revoke) {
                Log.i(TAG, "revoke: ${adb.run(FixedCommand.REVOKE_SECURE_SETTINGS)}")
                // The last command: adbd drops this session when wireless debugging goes off.
                Log.i(TAG, "wireless debugging off: ${runCatching { adb.run(FixedCommand.WIRELESS_DEBUGGING_OFF) }}")
            }
            LinkState.StoppedByUser
        }
        if (outcome != LinkState.StoppedByUser) {
            // No answer, or they still run: keep the key, wireless debugging off again.
            switchWirelessDebuggingOff()
            set(if (outcome is LinkState.Failed) stillRunningOr(getString(R.string.stop_failed, outcome.message)) else outcome)
            Log.w(TAG, "stop did not stop the services: ${problem ?: outcome}")
            return
        }
        if (revoke) HelperIdentity(this).forget() else switchWirelessDebuggingOff()
        set(LinkState.StoppedByUser)
        if (!revoke) return
        HelperState.setPaired(this, false)
        notifications.hidePairing()
        notifications.hideAttention()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** After a stop the helper could not check with the launcher: what the ports say. */
    private fun stillRunningOr(problem: String): LinkState {
        if (!ServicesApk.listening()) return LinkState.StoppedByUser
        val grant = GrantSettings(this)
        return LinkState.Running(grant.lastStartAt, grant.lastStartBy.orEmpty(), grant.lastStartHost, problem)
    }

    private fun onWifi(): Boolean {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val caps = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
        return caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    }

    /** Starts the link again once a Wi-Fi network is up (after a reboot without Wi-Fi). */
    private fun waitForWifi() {
        if (wifiCallback != null) return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                stopWaitingForWifi()
                worker.post { startLink(promptAgain = false, unattended = true) }
            }
        }
        wifiCallback = callback
        getSystemService(ConnectivityManager::class.java).registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), callback, worker)
    }

    private fun stopWaitingForWifi() {
        wifiCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        wifiCallback = null
    }

    companion object {
        private const val TAG = "RungicHelper"
        const val ACTION_PAIR = "com.rungic.helper.PAIR"
        const val ACTION_PAIRING_CODE = "com.rungic.helper.PAIRING_CODE"
        const val ACTION_START = "com.rungic.helper.START"
        const val ACTION_PROMPT_AGAIN = "com.rungic.helper.PROMPT_AGAIN"
        const val ACTION_NOT_THIS_WIFI = "com.rungic.helper.NOT_THIS_WIFI"
        const val ACTION_CLOSE = "com.rungic.helper.CLOSE"
        const val ACTION_STOP = "com.rungic.helper.STOP"
        const val ACTION_RESTORE = "com.rungic.helper.RESTORE"
        const val ACTION_RESUME = "com.rungic.helper.RESUME"
        const val ACTION_START_MODE = "com.rungic.helper.START_MODE"
        const val EXTRA_START_MODE = "start_mode"
        private const val PAIRING_PORT_TIMEOUT_MS = 15_000L
        private const val CONNECT_TIMEOUT_MS = 30_000L
        private const val START_ATTEMPTS = 2
        private const val WIRED_WAIT_MS = 60_000L
        /** How long the services get to answer status after start (X70: within seconds, docs/126 §8). */
        private const val ANSWER_WAIT_MS = 30_000L
        private const val ANSWER_POLL_MS = 1_000L
        private const val WATCH_MS = 60_000L
        private const val WATCH_RECHECK_MS = 15_000L

        /** Between onCreate and onDestroy, in this process. */
        @Volatile var alive = false
            private set

        fun start(context: Context, action: String) {
            context.startForegroundService(Intent(context, HelperService::class.java).setAction(action))
        }
    }
}
