package com.rungic.link

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * One call's audio on this Android device (docs/123 §6), the counterpart of
 * macos/Runner/CallAudioEngine.swift: the microphone as 24 kHz mono s16le in 960-byte chunks for
 * the uplink, and the phone's downlink played back.
 *
 * Capture is AudioRecord on VOICE_COMMUNICATION, the source Android tunes for calls, with the
 * platform's AcousticEchoCanceler, NoiseSuppressor and AutomaticGainControl attached to its
 * session when the device has them: together Android's counterpart of Apple's voice processing,
 * switched on and off without reopening the microphone. Playback is a streaming AudioTrack for
 * voice communication; the audio mode is MODE_IN_COMMUNICATION while the call's audio runs, so
 * the echo canceller gets its reference and routing follows a call's (earpiece or headset; the
 * speaker on request).
 *
 * Without a microphone (none, refused, or it failed) the uplink is silence at the same pace: the
 * phone's CallDaemon gives up on a call whose uplink stops. Chunks reach [start]'s sink on the
 * main thread.
 */
class CallAudio(context: Context, private val telecomRoutes: () -> Boolean = { false }) {
    private val main = Handler(Looper.getMainLooper())
    private val audioManager = context.getSystemService(AudioManager::class.java)
    private var record: AudioRecord? = null
    private var track: AudioTrack? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var gainControl: AutomaticGainControl? = null
    private var capture: Thread? = null
    @Volatile private var capturing = false
    private var silence: ScheduledExecutorService? = null
    private var sink: ((ByteArray) -> Unit)? = null
    private val chunker = Chunker()
    private var generation = 0
    private var savedMode: Int? = null
    private var speaker = false
    private var wanted = true
    private var failure: String? = null

    /** Latency counters (docs/123 通话延迟), named as CallAudioEngine.swift's stats() where they mean the same. */
    private var captureBuffers = 0
    private var captureFrames = 0
    private var captureAgeMs = 0.0
    private var captureAgeMaxMs = 0.0
    private var writtenFrames = 0L
    private var overflowBytes = 0L

    /** Whether the microphone is being read (false: the uplink is silence). */
    var usesMicrophone = false
        private set

    /** Whether voice processing is on: asked for, with the microphone open. Which effects the
     * device actually has is in [diagnostics]. */
    val voiceProcessing: Boolean get() = usesMicrophone && wanted

    /**
     * Starts a call's audio (stopping any before). [microphone]: the caller checked RECORD_AUDIO.
     * Returns whether the microphone opened; when it did not, the uplink is silence.
     */
    fun start(microphone: Boolean, voiceProcessing: Boolean, sink: (ByteArray) -> Unit): Boolean {
        stop()
        val gen = ++generation
        this.sink = sink
        wanted = voiceProcessing
        // While Telecom has the call (TelecomCalls) it sets the audio mode itself, and putting back
        // an old mode at the end could break a SIM call that took over.
        if (!telecomRoutes()) {
            savedMode = audioManager.mode
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        }
        track = openTrack()?.also { it.play() }
        val opened = microphone && openRecord(gen)
        if (!opened) startSilence(gen)
        return opened
    }

    private fun openTrack(): AudioTrack? = try {
        val minimum = AudioTrack.getMinBufferSize(Chunker.SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val created = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build())
            .setAudioFormat(AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(Chunker.SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            // Room for a second of the phone's sound: CallAudio's playout bound in Dart keeps the
            // queue far below that (docs/123 通话延迟), so a non-blocking write never overflows.
            .setBufferSizeInBytes(maxOf(minimum, PLAY_BUFFER_BYTES))
            .build()
        if (created.state == AudioTrack.STATE_INITIALIZED) created else { created.release(); null }
    } catch (e: Exception) {
        Log.w(TAG, "AudioTrack: $e")
        null
    }

    // RECORD_AUDIO is checked by the caller (LinkNative's audioStart) before microphone is true.
    @SuppressLint("MissingPermission")
    private fun openRecord(gen: Int): Boolean {
        val minimum = AudioRecord.getMinBufferSize(Chunker.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (minimum <= 0) { failure = "AudioRecord.getMinBufferSize $minimum"; return false }
        val opened = try {
            AudioRecord.Builder()
                .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
                .setAudioFormat(AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(Chunker.SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                    .build())
                .setBufferSizeInBytes(maxOf(minimum, Chunker.CHUNK_BYTES * 8))
                .build()
        } catch (e: Exception) {
            failure = "AudioRecord: $e"
            return false
        }
        if (opened.state != AudioRecord.STATE_INITIALIZED) {
            opened.release()
            failure = "AudioRecord 没有初始化"
            return false
        }
        attachEffects(opened.audioSessionId)
        try {
            opened.startRecording()
        } catch (e: IllegalStateException) {
            failure = "startRecording: $e"
        }
        if (opened.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            failure = failure ?: "麦克风被占用或不可用"
            releaseEffects()
            opened.release()
            return false
        }
        record = opened
        usesMicrophone = true
        capturing = true
        capture = Thread({ captureLoop(opened, gen) }, "rl-capture").also { it.start() }
        return true
    }

    /** The capture thread: blocking reads of one chunk, handed to the main thread with the age of
     * their first sample (AudioRecord's timestamp), where they are cut into the uplink's chunks. */
    private fun captureLoop(source: AudioRecord, gen: Int) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        val buffer = ByteArray(Chunker.CHUNK_BYTES)
        val stamp = AudioTimestamp()
        var frames = 0L
        while (capturing) {
            val n = source.read(buffer, 0, buffer.size)
            if (n < 0) {
                main.post { if (gen == generation) captureDied("AudioRecord.read $n") }
                return
            }
            if (n == 0) continue
            val first = frames
            frames += n / 2
            val captured = if (source.getTimestamp(stamp, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                stamp.nanoTime + (first - stamp.framePosition) * 1_000_000_000L / Chunker.SAMPLE_RATE
            } else 0L
            val data = buffer.copyOf(n)
            main.post { if (gen == generation) delivered(data, n / 2, captured) }
        }
    }

    private fun delivered(data: ByteArray, frames: Int, captured: Long) {
        captureBuffers++
        captureFrames = frames
        if (captured != 0L) {
            val age = (System.nanoTime() - captured) / 1e6
            captureAgeMs = age
            captureAgeMaxMs = maxOf(captureAgeMaxMs, age)
        }
        chunker.add(data) { chunk -> sink?.invoke(chunk) }
    }

    /** The microphone stopped delivering mid-call: the uplink goes on as silence. */
    private fun captureDied(reason: String) {
        Log.w(TAG, "capture stopped: $reason")
        failure = reason
        closeRecord()
        startSilence(generation)
    }

    private fun startSilence(gen: Int) {
        val timer = Executors.newSingleThreadScheduledExecutor { Thread(it, "rl-silence") }
        timer.scheduleAtFixedRate({
            main.post { if (gen == generation) sink?.invoke(SILENCE) }
        }, 0, 20, TimeUnit.MILLISECONDS)
        silence = timer
    }

    private fun attachEffects(session: Int) {
        fun <T : AudioEffect> make(available: Boolean, create: () -> T?): T? =
            if (!available) null else try { create() } catch (e: Exception) { Log.w(TAG, "effect: $e"); null }
        echoCanceler = make(AcousticEchoCanceler.isAvailable()) { AcousticEchoCanceler.create(session) }
        noiseSuppressor = make(NoiseSuppressor.isAvailable()) { NoiseSuppressor.create(session) }
        gainControl = make(AutomaticGainControl.isAvailable()) { AutomaticGainControl.create(session) }
        applyEffects()
    }

    private fun effects(): List<AudioEffect> = listOfNotNull(echoCanceler, noiseSuppressor, gainControl)

    private fun applyEffects() {
        for (effect in effects()) {
            try { effect.enabled = wanted } catch (e: Exception) { Log.w(TAG, "effect enable: $e") }
        }
    }

    private fun releaseEffects() {
        for (effect in effects()) effect.release()
        echoCanceler = null
        noiseSuppressor = null
        gainControl = null
    }

    /** The call card's 回声消除 switch: the effects on or off, the microphone kept open. */
    fun setVoiceProcessing(on: Boolean) {
        if (!usesMicrophone) return
        wanted = on
        applyEffects()
    }

    /**
     * Queues [pcm] (whole samples) without blocking and says how many bytes of the phone's sound
     * now wait to be played (empty [pcm]: only says that), for CallAudio's playout bound.
     */
    fun play(pcm: ByteArray): Int {
        val output = track ?: return 0
        val length = pcm.size and 1.inv()
        if (length > 0) {
            val written = output.write(pcm, 0, length, AudioTrack.WRITE_NON_BLOCKING)
            if (written > 0) writtenFrames += written / 2
            if (written < length) overflowBytes += length - maxOf(written, 0)
        }
        return queuedBytes()
    }

    /** Written frames the track has not played yet, in bytes of the wire format. */
    private fun queuedBytes(): Int {
        val output = track ?: return 0
        val head = output.playbackHeadPosition.toLong() and 0xffffffffL
        return (maxOf(0L, writtenFrames - head) * 2).toInt()
    }

    /** Speaker instead of the earpiece for the call's sound (a headset still wins when off). */
    fun setSpeaker(on: Boolean): Boolean {
        speaker = on
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (on) {
                val device = audioManager.availableCommunicationDevices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                device != null && audioManager.setCommunicationDevice(device)
            } else {
                audioManager.clearCommunicationDevice()
                true
            }
        } else {
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = on
            true
        }
    }

    fun stats(): Map<String, Any> = mapOf(
        "captureNode" to if (usesMicrophone) "audioRecord" else "none",
        "captureBuffers" to captureBuffers,
        "captureFrames" to captureFrames,
        "captureAgeMs" to captureAgeMs,
        "captureAgeMaxMs" to captureAgeMaxMs,
        "captureRate" to (record?.sampleRate ?: 0),
        "pendingBytes" to chunker.pendingBytes,
        "playScheduledFrames" to writtenFrames,
        "playHeadFrames" to ((track?.playbackHeadPosition?.toLong() ?: 0L) and 0xffffffffL),
        "playQueuedBytes" to queuedBytes(),
        "playOverflowBytes" to overflowBytes,
        "playUnderruns" to (track?.underrunCount ?: 0),
        "audioMode" to audioManager.mode,
    )

    /** The input the capture reads, for 麦克风测试. */
    fun deviceName(): String? = record?.routedDevice?.let(::describe)

    /** 麦克风测试's rows (label, value): what the capture and playback are bound to and which of
     * Android's effects exist and are on. */
    fun diagnostics(pinInput: String?): List<List<String>> {
        val rows = mutableListOf<List<String>>()
        rows += listOf("录音源", if (usesMicrophone) "VOICE_COMMUNICATION，${Chunker.SAMPLE_RATE} Hz 单声道" else "无（上行发静音）")
        record?.let { rows += listOf("实际输入设备", it.routedDevice?.let(::describe) ?: "未知") }
        rows += listOf("回声消除 AcousticEchoCanceler", effectState(AcousticEchoCanceler.isAvailable(), echoCanceler))
        rows += listOf("降噪 NoiseSuppressor", effectState(NoiseSuppressor.isAvailable(), noiseSuppressor))
        rows += listOf("自动增益 AutomaticGainControl", effectState(AutomaticGainControl.isAvailable(), gainControl))
        rows += listOf("音频模式", modeName(audioManager.mode))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            rows += listOf("通话输出设备", audioManager.communicationDevice?.let(::describe) ?: "未指定")
        }
        track?.let { rows += listOf("播放", "${it.routedDevice?.let(::describe) ?: "未知设备"}，缓冲 ${it.bufferSizeInFrames} 帧") }
        record?.let { rows += listOf("采集缓冲", "${it.bufferSizeInFrames} 帧") }
        failure?.let { rows += listOf("麦克风问题", it) }
        if (pinInput != null && pinInput != "none") rows += listOf("指定输入的结果", "Android 上不适用（输入由通话路由决定）")
        return rows
    }

    private fun effectState(available: Boolean, effect: AudioEffect?): String = when {
        !available -> "这台设备没有"
        !usesMicrophone -> "可用"
        effect == null -> "创建失败"
        else -> try { if (effect.enabled) "已开" else "已关" } catch (e: Exception) { "状态未知" }
    }

    private fun modeName(mode: Int): String = when (mode) {
        AudioManager.MODE_NORMAL -> "NORMAL"
        AudioManager.MODE_RINGTONE -> "RINGTONE"
        AudioManager.MODE_IN_CALL -> "IN_CALL"
        AudioManager.MODE_IN_COMMUNICATION -> "IN_COMMUNICATION"
        else -> "$mode"
    }

    private fun closeRecord() {
        capturing = false
        record?.let { runCatching { it.stop() } }
        capture?.let { if (it !== Thread.currentThread()) it.join(500) }
        capture = null
        record?.release()
        record = null
        releaseEffects()
        usesMicrophone = false
    }

    fun stop() {
        generation++
        silence?.shutdownNow()
        silence = null
        closeRecord()
        track?.let {
            runCatching { it.pause(); it.flush() }
            it.release()
        }
        track = null
        if (speaker) setSpeaker(false)
        savedMode?.let { audioManager.mode = it }
        savedMode = null
        sink = null
        chunker.reset()
        failure = null
        captureBuffers = 0
        captureFrames = 0
        captureAgeMs = 0.0
        captureAgeMaxMs = 0.0
        writtenFrames = 0
        overflowBytes = 0
    }

    companion object {
        private const val TAG = "rl-audio"
        private const val PLAY_BUFFER_BYTES = Chunker.SAMPLE_RATE * 2
        private val SILENCE = ByteArray(Chunker.CHUNK_BYTES)

        /** "Pixel 8 · bottom（builtIn）": the product, the address when there is one, the transport. */
        fun describe(device: AudioDeviceInfo): String {
            val name = listOf(device.productName?.toString().orEmpty(), device.address.orEmpty())
                .filter { it.isNotBlank() }.joinToString(" · ")
            return "${name.ifEmpty { "#${device.id}" }}（${AudioTransport.of(device.type)}）"
        }
    }
}
