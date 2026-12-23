package com.rungic.link

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * The Android half of `rungic_link/native` (lib/src/platform/native.dart), answering what
 * macos/Runner/RungicLinkNative.swift answers on the Mac, so the Dart side stays shared:
 *
 * - `status`: the foreground service's ongoing notification (the menu-bar item), and whether that
 *   service runs at all (LinkService).
 * - `showWindow`, `hideWindow`, `windowMode`: nothing to do (the activity is the window; the
 *   system opens and closes it). `windowHidden` is never sent.
 * - `keychainRead`, `keychainWrite`: SecretStore (Android Keystore).
 * - `notify`, `unnotify`: LinkNotifications; presses come back as `notificationAction`.
 * - `audio*`, `mic*`: CallAudio, with the microphone on the event channel `rungic_link/microphone`.
 * - `deviceName`: what the device is called, for pairing (macOS uses the host name).
 * - `calls`: the live calls for Android's call system (TelecomCalls, as CallKit on iOS).
 * - `backgroundInfo`, `backgroundAsk`, `openAppSettings`: staying connected in the background
 *   (BackgroundCare: battery optimisation, the maker's autostart setting), Settings' 后台运行.
 * - `pushInfo`, `pushWoken`; `pushChanged` and `pushWake` to Dart: FCM pushes (LinkPush), as iOS.
 * - `edgeGestures`: the left and right edges go to the remote desktop's picture instead of the
 *   system's back gesture while DesktopPage is on screen (EdgeGestures).
 *
 * Registered once on the application's engine (LinkApplication), not per activity.
 */
class LinkNative(private val app: LinkApplication, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val channel = MethodChannel(messenger, "rungic_link/native")
    private val main = Handler(Looper.getMainLooper())

    /** Keystore work off the main thread, one at a time, in order. */
    private val secrets = Executors.newSingleThreadExecutor { Thread(it, "rl-secrets") }
    private val store = SecretStore(app)
    private val audio = CallAudio(app) { app.telecom.ownsAudio }
    private var microphoneSink: EventChannel.EventSink? = null
    private val edges = EdgeGestures()

    init {
        channel.setMethodCallHandler(this)
        EventChannel(messenger, "rungic_link/microphone").setStreamHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> {
                val online = call.argument<Boolean>("online") ?: false
                LinkService.update(app, call.argument<String>("title").orEmpty(), call.argument<String>("tooltip").orEmpty(),
                                   online, call.argument<Boolean>("paired"))
                if (online) app.permissions.wantNotifications()
                result.success(null)
            }
            "showWindow", "hideWindow", "windowMode" -> result.success(null)
            "deviceName" -> result.success(DeviceNames.of(
                Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME), Build.MANUFACTURER, Build.MODEL))
            "keychainRead" -> {
                val key = call.argument<String>("key").orEmpty()
                secrets.execute {
                    val value = store.read(key)
                    main.post { result.success(value) }
                }
            }
            "keychainWrite" -> {
                val key = call.argument<String>("key").orEmpty()
                val value = call.argument<String>("value").orEmpty()
                secrets.execute {
                    val error = try { store.write(key, value); null } catch (e: Exception) { e }
                    main.post {
                        if (error == null) result.success(null) else result.error("keychain", error.toString(), null)
                    }
                }
            }
            "notify" -> {
                app.permissions.wantNotifications()
                app.notifications.notify(
                    call.argument<String>("id") ?: java.util.UUID.randomUUID().toString(),
                    call.argument<String>("kind").orEmpty(),
                    call.argument<String>("title").orEmpty(),
                    call.argument<String>("body").orEmpty(),
                    strings(call.argument<Map<*, *>>("info")),
                )
                result.success(null)
            }
            "unnotify" -> {
                val id = call.argument<String>("id").orEmpty()
                app.notifications.cancel(id)
                if (id.startsWith("call-") && id != app.answered) app.callEnded()
                result.success(null)
            }
            "audioStart" -> audioStart(call, result)
            "audioSetVoiceProcessing" -> {
                audio.setVoiceProcessing(call.argument<Boolean>("on") ?: true)
                result.success(captureInfo(true, null, null))
            }
            "audioPlay" -> result.success(audio.play(call.argument<ByteArray>("pcm") ?: ByteArray(0)))
            "audioStats" -> result.success(audio.stats())
            "audioStop" -> {
                audio.stop()
                LinkService.setMicrophone(false)
                app.callEnded()
                result.success(null)
            }
            // Not on macOS: the call's sound on the loudspeaker instead of the earpiece; through
            // Telecom's endpoints while Telecom has the call.
            "audioSpeaker" -> {
                val on = call.argument<Boolean>("on") ?: false
                result.success(app.telecom.setSpeaker(on) ?: audio.setSpeaker(on))
            }
            // The live calls for the system (LinkCapabilities.systemCallUi): TelecomCalls.
            "calls" -> {
                app.telecom.report(CallPlan.parse(call.argument<List<*>>("calls")),
                                   online = call.argument<Boolean>("online") ?: true, seen = call.argument<Int>("seen") ?: 0)
                result.success(null)
            }
            "pushInfo" -> {
                val device = call.argument<String>("device") ?: ""
                secrets.execute {
                    val info = app.push.info(device)
                    main.post { result.success(info) }
                }
            }
            "pushWoken" -> result.success(app.push.lastWake)
            "edgeGestures" -> {
                edges.set(app.activity, call.argument<Boolean>("picture") == true)
                result.success(null)
            }
            "backgroundInfo" -> result.success(app.background.info())
            "backgroundAsk" -> result.success(app.background.openBatterySettings())
            "openAppSettings" -> {
                app.background.openAppDetails()
                result.success(null)
            }
            "micInfo" -> result.success(microphoneInfo())
            "micRequestAccess" -> app.permissions.request(Manifest.permission.RECORD_AUDIO) { result.success(it) }
            "micOpenSettings" -> {
                app.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app.packageName, null))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Asks for the microphone at this moment if it was never granted (as macOS's requestAccess
     * does); without one, or refused, the call still starts and its uplink is silence. */
    private fun audioStart(call: MethodCall, result: MethodChannel.Result) {
        val voiceProcessing = call.argument<Boolean>("voiceProcessing") ?: true
        val pinInput = call.argument<String>("pinInput")
        fun begin(microphone: Boolean, reason: String?) {
            try {
                if (microphone) LinkService.setMicrophone(true)
                val opened = audio.start(microphone, voiceProcessing) { chunk -> microphoneSink?.success(chunk) }
                if (!opened) LinkService.setMicrophone(false)
                result.success(captureInfo(opened, if (microphone && !opened) "noDevice" else reason, pinInput))
            } catch (e: Exception) {
                Log.w(TAG, "audioStart: $e")
                result.error("audio", e.toString(), null)
            }
        }
        if (!hasMicrophone()) {
            begin(false, "noDevice")
        } else {
            app.permissions.request(Manifest.permission.RECORD_AUDIO) { granted -> begin(granted, if (granted) null else "denied") }
        }
    }

    private fun captureInfo(microphone: Boolean, reason: String?, pinInput: String?): Map<String, Any?> {
        val info = mutableMapOf<String, Any?>("microphone" to microphone, "voiceProcessing" to audio.voiceProcessing)
        if (reason != null) info["reason"] = reason
        if (audio.usesMicrophone) {
            info["format"] = "${Chunker.SAMPLE_RATE} Hz, 1 ch"
            audio.deviceName()?.let { info["device"] = it }
        }
        info["diagnostics"] = audio.diagnostics(pinInput)
        return info
    }

    private fun hasMicrophone(): Boolean =
        app.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE) && microphones().isNotEmpty()

    private fun microphones(): List<AudioDeviceInfo> =
        app.getSystemService(AudioManager::class.java).getDevices(AudioManager.GET_DEVICES_INPUTS).toList()

    /** 麦克风测试: the permission, the input a call would read and every input Android lists. */
    private fun microphoneInfo(): Map<String, Any?> {
        val inputs = microphones()
        val communication = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            app.getSystemService(AudioManager::class.java).communicationDevice?.type
        } else null
        val default = AudioTransport.pickDefault(inputs.map { it.type }, communication)?.let { inputs[it] }
        val permission = Manifest.permission.RECORD_AUDIO
        val authorization = when {
            app.permissions.granted(permission) -> "authorized"
            app.permissions.asked(permission) -> "denied"
            else -> "notDetermined"
        }
        return mapOf(
            "authorization" to authorization,
            "captureDefault" to if (hasMicrophone()) default?.let(CallAudio::describe) else null,
            "defaultInput" to default?.let(::describe),
            "inputs" to inputs.map(::describe),
        )
    }

    private fun describe(device: AudioDeviceInfo): Map<String, Any> = mapOf(
        "id" to device.id,
        "name" to listOf(device.productName?.toString().orEmpty(), device.address.orEmpty()).filter { it.isNotBlank() }
            .joinToString(" · ").ifEmpty { "#${device.id}" },
        // Empty lists mean "any"; the highest listed is the device's native rate on most.
        "sampleRate" to (device.sampleRates.maxOrNull() ?: 0).toDouble(),
        "channels" to (device.channelCounts.maxOrNull() ?: 0),
        "transport" to AudioTransport.of(device.type),
    )

    /** Telecom held the call (a SIM call took over): the microphone and the speaker stop at once. */
    fun stopCallAudio() {
        audio.stop()
        LinkService.setMicrophone(false)
    }

    /** A push token arrived or changed (LinkPush): Flutter registers again. */
    fun pushChanged() = channel.invokeMethod("pushChanged", null)

    /** A call push rang a call: Flutter connects now (PushRegistration, shared with iOS). */
    fun pushWake(wake: Map<String, Any>) = channel.invokeMethod("pushWake", wake)

    /** A press on a notification, for NativeBridge.notificationActions. */
    fun notificationAction(id: String, action: String, text: String?, info: Map<String, String>) {
        val args = hashMapOf<String, Any>("id" to id, "action" to action, "info" to info)
        if (text != null) args["text"] = text
        channel.invokeMethod("notificationAction", args)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { microphoneSink = events }

    override fun onCancel(arguments: Any?) { microphoneSink = null }

    private fun strings(map: Map<*, *>?): Map<String, String> =
        map?.entries?.associate { (key, value) -> "$key" to "${value ?: ""}" } ?: emptyMap()

    private companion object { const val TAG = "rl-native" }
}
