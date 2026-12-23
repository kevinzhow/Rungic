package com.rungic.link

import android.media.AudioDeviceInfo

// The parts of the Android runner that are plain logic, kept free of Android calls so the JVM unit
// tests (android/app/src/test) run them without a device. AudioDeviceInfo's TYPE_* are compile-time
// constants and are inlined.

/**
 * Cuts the microphone's samples into the uplink's chunks: docs/123 §6, rl-audio/1 is 24 kHz mono
 * s16le sent 20 ms at a time, 960 bytes. AudioRecord's reads are usually exactly one chunk; this
 * keeps the size exact whatever a read returns.
 */
class Chunker(private val size: Int = CHUNK_BYTES) {
    private var buffer = ByteArray(size)
    private var filled = 0

    /** Bytes waiting for the rest of their chunk. */
    val pendingBytes: Int get() = filled

    fun add(data: ByteArray, length: Int = data.size, emit: (ByteArray) -> Unit) {
        var offset = 0
        while (offset < length) {
            val n = minOf(size - filled, length - offset)
            System.arraycopy(data, offset, buffer, filled, n)
            filled += n
            offset += n
            if (filled == size) {
                val chunk = buffer
                buffer = ByteArray(size)
                filled = 0
                emit(chunk)
            }
        }
    }

    fun reset() { filled = 0 }

    companion object {
        const val SAMPLE_RATE = 24000
        const val CHUNK_BYTES = SAMPLE_RATE / 50 * 2
    }
}

/**
 * The always-visible presence (macOS: the menu-bar item with the battery beside the icon and the
 * phone's state on hover). On Android it is the foreground service's ongoing notification.
 */
object PresenceText {
    const val APP = "Rungic Link"

    /** The notification's title: the app, then what macOS shows beside the icon (the battery). */
    fun title(title: String): String = if (title.isBlank()) APP else "$APP · ${title.trim()}"

    /** The notification's text: macOS's tooltip (the phone's name and how it is reached). */
    fun text(tooltip: String): String = tooltip.trim()

    /**
     * Whether the foreground service should run. Dart's `status` carries `paired` once it sends it;
     * until then the first `online` starts the service and nothing stops it ([wasKept] stays).
     */
    fun keep(paired: Boolean?, online: Boolean, wasKept: Boolean): Boolean = paired ?: (online || wasKept)
}

/** What people call this device: the name set in Settings, else its maker and model, tidied. */
object DeviceNames {
    fun of(setting: String?, manufacturer: String, model: String): String {
        setting?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        val maker = manufacturer.trim().replaceFirstChar { it.titlecase() }
        val device = model.trim()
        val name = when {
            maker.isEmpty() -> device
            device.isEmpty() -> maker
            device.startsWith(maker, ignoreCase = true) -> device
            else -> "$maker $device"
        }
        return name.ifEmpty { "Android" }
    }
}

/** Android's audio inputs in the words the Swift side uses for CoreAudio's (audio_debug.dart). */
object AudioTransport {
    /** `builtIn`, `usb`, `bluetooth`, `virtual`, … like CallAudioEngine.swift's transport(); `wired`,
     * `telephony`, `line`, `fm` have no CoreAudio counterpart. */
    fun of(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "builtIn"
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_ACCESSORY -> "usb"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET -> "bluetooth"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired"
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "virtual"
        AudioDeviceInfo.TYPE_TELEPHONY -> "telephony"
        AudioDeviceInfo.TYPE_HDMI, AudioDeviceInfo.TYPE_HDMI_ARC, AudioDeviceInfo.TYPE_HDMI_EARC -> "display"
        AudioDeviceInfo.TYPE_LINE_ANALOG, AudioDeviceInfo.TYPE_LINE_DIGITAL -> "line"
        AudioDeviceInfo.TYPE_FM_TUNER -> "fm"
        AudioDeviceInfo.TYPE_BUS -> "bus"
        else -> "type$type"
    }

    /**
     * Which of [inputs] (AudioDeviceInfo types) a VOICE_COMMUNICATION capture reads when none is
     * running: the input belonging to the call's output device when Android names it
     * ([communicationOutput], API 31+), else a headset before the built-in microphone. Null when
     * there is no microphone at all (telephony, FM, submix are not one).
     */
    fun pickDefault(inputs: List<Int>, communicationOutput: Int?): Int? {
        val matching = when (communicationOutput) {
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> AudioDeviceInfo.TYPE_BLUETOOTH_SCO
            AudioDeviceInfo.TYPE_BLE_HEADSET -> AudioDeviceInfo.TYPE_BLE_HEADSET
            AudioDeviceInfo.TYPE_WIRED_HEADSET -> AudioDeviceInfo.TYPE_WIRED_HEADSET
            AudioDeviceInfo.TYPE_USB_HEADSET -> AudioDeviceInfo.TYPE_USB_HEADSET
            null -> null
            else -> AudioDeviceInfo.TYPE_BUILTIN_MIC
        }
        if (matching != null) inputs.indexOf(matching).takeIf { it >= 0 }?.let { return it }
        for (type in PREFERENCE) inputs.indexOf(type).takeIf { it >= 0 }?.let { return it }
        return inputs.indexOfFirst { it !in NOT_A_MICROPHONE }.takeIf { it >= 0 }
    }

    private val PREFERENCE = listOf(
        AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_BUILTIN_MIC,
    )
    private val NOT_A_MICROPHONE = setOf(
        AudioDeviceInfo.TYPE_TELEPHONY, AudioDeviceInfo.TYPE_REMOTE_SUBMIX, AudioDeviceInfo.TYPE_FM_TUNER,
        AudioDeviceInfo.TYPE_BUS,
    )
}

/**
 * Some makers stop an app's background start and keep-alive with a setting of their own that stock
 * Android does not have: where it is, in plain words, for the person to switch on by hand
 * (BackgroundCare shows it beside a button to the app's settings page). Only system pages are
 * opened, never a maker's private activity. Null for makers not known to need it. The menu names
 * differ between versions; they are the ones the makers' help pages use.
 */
object Autostart {
    fun pointer(manufacturer: String, brand: String): String? {
        val maker = "$manufacturer $brand".lowercase()
        fun any(vararg names: String) = names.any { it in maker }
        return when {
            any("oppo", "oneplus", "realme") ->
                "ColorOS 还要在应用信息里打开“耗电管理”（有的版本叫“电池”），允许“自动启动”和“后台运行”；有“关联启动”也一并允许。"
            any("xiaomi", "redmi", "poco") ->
                "MIUI / HyperOS 还要在应用信息里打开“自启动”，并把“省电策略”设为“无限制”。"
            any("huawei", "honor") ->
                "EMUI / 鸿蒙 / MagicOS 还要在应用信息里打开“耗电详情”下的“启动管理”（或在“应用启动管理”里找到 Rungic Link），关掉“自动管理”，允许“自启动”“关联启动”和“后台活动”。"
            else -> null
        }
    }
}

/**
 * Where the remote desktop's picture keeps the edges from the system's back gesture (EdgeGestures):
 * the middle [edge] px of the left and the right edge (Android honours at most 200dp per edge),
 * [edge] px deep but no more than a third of the width; the bands RemoteSurface's
 * RdpTexturePlugin.applyEdgeGestureExclusion uses. Each is (left, top, right, bottom); none while
 * the view is not laid out.
 */
object EdgeBands {
    const val EDGE_DP = 200f

    fun of(width: Int, height: Int, edge: Int): List<IntArray> {
        if (width <= 0 || height <= 0) return emptyList()
        val e = edge.coerceAtLeast(1)
        val band = e.coerceAtMost(height)
        val top = (height - band) / 2
        val thickness = e.coerceAtMost(width / 3).coerceAtLeast(1)
        return listOf(
            intArrayOf(0, top, thickness, top + band),
            intArrayOf(width - thickness, top, width, top + band),
        )
    }
}
