package com.rungic.helper

import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.IBinder
import android.util.Log

/**
 * Holds the 网关连接 while a gateway is registered (网关模式): its own foreground service, so
 * HelperService's 授权方式 steps (which stop that service when there is nothing to do) stay as
 * they are. Both run under the one ongoing notification (HelperNotifications.ID_ONGOING: Android keeps
 * a notification two foreground services share until neither uses it), so 网关模式 adds none.
 *
 * It reconnects at once when the default network changes or the 本机服务's token changes; plugged in
 * (with USB debugging) it has the link try the cable, pulled while on the cable it reconnects.
 * Started by the app, after 登记, and at boot when a gateway is registered, and again by the system
 * after its process died (START_STICKY; if Android then keeps it out of the foreground, a notification
 * asks the user); nothing starts it otherwise, so with no gateway nothing dials.
 */
class GatewayService : Service() {
    private lateinit var notifications: HelperNotifications
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val plugged = intent.getBooleanExtra("connected", false) && intent.getBooleanExtra("adb", false)
            if (plugged != GatewayHub.usbPlugged) Log.i(TAG, "USB ${if (plugged) "plugged in (USB debugging on)" else "pulled"}")
            GatewayHub.usbChanged(plugged)
        }
    }
    private val tokenListener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key == "token") GatewayHub.routeChanged()
    }
    private val statusListener: () -> Unit = { notifyStatus() }
    private lateinit var servicesPrefs: SharedPreferences

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        notifications = HelperNotifications(this)
        alive = true
        networkCallback = object : ConnectivityManager.NetworkCallback() {
            private var current: Network? = null
            override fun onAvailable(network: Network) {
                if (current != null && current != network) GatewayHub.routeChanged() else GatewayHub.networkChanged()
                current = network
            }

            override fun onLost(network: Network) {
                if (network == current) current = null
                GatewayHub.networkChanged()
            }
        }.also { getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(it) }
        GatewayHub.usbNow(WiredHost.plugged(this))
        registerReceiver(usbReceiver, IntentFilter(WiredHost.ACTION_USB_STATE), Context.RECEIVER_NOT_EXPORTED)
        // ServicesToken's preferences: the same object in this process, so a new token is seen here.
        servicesPrefs = getSharedPreferences("services", Context.MODE_PRIVATE).also { it.registerOnSharedPreferenceChangeListener(tokenListener) }
        GatewayHub.observe(statusListener)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startForeground(HelperNotifications.ID_ONGOING, notifications.ongoing(HelperState.link), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: IllegalStateException) {
            // ForegroundServiceStartNotAllowedException: the system restarted this sticky service in
            // the background after its process died, and Android does not let it back into the
            // foreground by itself. Ask the user, rather than crash and be restarted (and crash) again.
            Log.w(TAG, "not allowed back into the foreground", e)
            if (intent?.action != ACTION_STOP && GatewaySettings(this).configured) notifications.showGatewayStopped()
            stopSelf()
            return START_NOT_STICKY
        }
        notifications.hideGatewayStopped()
        if (intent?.action == ACTION_STOP || !GatewaySettings(this).configured) {
            // The notification stays while HelperService still runs under it.
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        GatewayHub.startLink(this)
        return START_STICKY
    }

    override fun onDestroy() {
        alive = false
        GatewayHub.stopObserving(statusListener)
        networkCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        networkCallback = null
        unregisterReceiver(usbReceiver)
        servicesPrefs.unregisterOnSharedPreferenceChangeListener(tokenListener)
        GatewayHub.stopLink()
        // HelperService's notification without the 网关连接 line.
        if (HelperService.alive) notifications.updateOngoing(HelperState.link)
        super.onDestroy()
    }

    private fun notifyStatus() {
        if (alive && GatewaySettings(this).configured) notifications.updateOngoing(HelperState.link)
    }

    companion object {
        private const val TAG = "RungicGateway"
        const val ACTION_START = "com.rungic.helper.GATEWAY_START"
        const val ACTION_STOP = "com.rungic.helper.GATEWAY_STOP"

        @Volatile var alive = false
            private set

        fun start(context: Context) {
            context.startForegroundService(Intent(context, GatewayService::class.java).setAction(ACTION_START))
        }

        fun stop(context: Context) {
            if (alive) context.startService(Intent(context, GatewayService::class.java).setAction(ACTION_STOP))
        }
    }
}
