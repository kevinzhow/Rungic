package com.rungic.helper

import android.content.Context
import android.content.IntentFilter
import android.os.Build

/** 有线授权: whether the phone is plugged by USB into a computer with USB debugging on. */
object WiredHost {
    /**
     * From the sticky USB_STATE broadcast (UsbManager's extras "connected" and "adb"). Whether that
     * computer is a host this phone is registered on only the host knows; it says so by asking
     * GrantProvider (wired_start).
     */
    fun plugged(context: Context): Boolean {
        val filter = IntentFilter(ACTION_USB_STATE)
        val state = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(null, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(null, filter)
        } ?: return false
        return state.getBooleanExtra("connected", false) && state.getBooleanExtra("adb", false)
    }

    const val ACTION_USB_STATE = "android.hardware.usb.action.USB_STATE"
}
