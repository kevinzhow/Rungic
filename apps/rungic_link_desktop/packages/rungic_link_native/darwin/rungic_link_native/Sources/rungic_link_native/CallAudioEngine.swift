import AVFoundation
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

/// One call's audio on this device (docs/123 §6), shared by the Mac and the iPhone: the microphone to 24 kHz mono s16le in 20 ms chunks
/// for the call's uplink, and the phone's downlink played back. Voice processing on the engine's
/// input node is Apple's echo canceller: without it the other party hears themselves.
///
/// Without a microphone (a Mac mini has none built in, or access was refused) the downlink still
/// plays and the uplink is silence at the same pace: the phone's CallDaemon gives up on a call
/// whose uplink stops (docs/123, 实现).
///
/// On an iPhone the audio session (category, mode, activation) belongs to the caller: CallKit
/// activates it for a call (ios/Runner/CallKitCalls.swift); the engine only runs inside it.
public final class CallAudioEngine {
  public init() {}

  /// The microphone's input has no usable format: the caller starts again without it.
  public static let noInput = NSError(domain: "RungicLink", code: 2, userInfo: [NSLocalizedDescriptionKey: "the input has no usable format"])

  private let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
  private let playback = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var toPlayback: AVAudioConverter?
  private var pending = Data()
  private var silence: DispatchSourceTimer?
  private let chunkBytes = 960

  /// Latency counters (docs/123 通话延迟), read by [stats]. Capture: the buffers the input
  /// delivers (their size, in the capture's frames) and how old a buffer's first sample is when it
  /// reaches the main queue, where the uplink chunks are cut. Playback: frames scheduled and frames
  /// the player has rendered; the difference is the phone's sound waiting in the player (the
  /// output's own latency, outputLatencyMs, comes on top).
  private var captureBuffers = 0
  private var captureFrames = 0
  private var captureAgeMs = 0.0
  private var captureAgeMaxMs = 0.0
  private var scheduledFrames: Int64 = 0
  private let playedLock = NSLock()
  private var playedFrames: Int64 = 0
  private var generation = 0
  /// The input's buffers come from a tap (AVAudioEngine delivers ≥ 100 ms per buffer) or from a
  /// sink node (the I/O cycle's own buffers). `defaults write … captureNode sink` for 麦克风测试's
  /// comparison until measured on the Mac (docs/123 通话延迟).
  private var sinkNode: AVAudioSinkNode?
  private var captureNode: String { UserDefaults.standard.string(forKey: "captureNode") == "sink" ? "sink" : "tap" }

  /// Once started with the microphone: the format the input node delivers and the device it
  /// reads (with voice processing on, Apple's aggregate device), for 麦克风测试.
  public private(set) var captureFormat: AVAudioFormat?
  #if os(macOS)
  public private(set) var captureDevice: AudioDeviceID?
  #endif
  private var sink: ((Data) -> Void)?
  /// 麦克风测试's experiment: what binding the input to the default input device returned.
  private var pinResult: String?

  /// [sink] is called on the main queue with each uplink chunk. A call decides [voiceProcessing]
  /// by its input device; 麦克风测试 can force it, and with [pinInput] (`before` or `after`
  /// enabling voice processing) bind the input to the system's default input explicitly.
  public func start(microphone: Bool, voiceProcessing: Bool = true, pinInput: String = "none",
             _ sink: @escaping (Data) -> Void) throws {
    stop()
    self.sink = sink
    let engine = AVAudioEngine()
    guard let toPlayback = AVAudioConverter(from: wire, to: playback) else {
      throw NSError(domain: "RungicLink", code: 1, userInfo: [NSLocalizedDescriptionKey: "unsupported audio format"])
    }
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: playback)
    if microphone {
      try tapMicrophone(of: engine, voiceProcessing: voiceProcessing, pinInput: pinInput, sink)
    } else {
      let timer = DispatchSource.makeTimerSource(queue: .main)
      let chunk = Data(count: chunkBytes)              // 20 ms of silence
      timer.schedule(deadline: .now(), repeating: .milliseconds(20))
      timer.setEventHandler { sink(chunk) }
      silence = timer
    }
    engine.prepare()
    try engine.start()
    #if os(macOS)
    if microphone { captureDevice = AudioInputs.current(of: engine.inputNode) }  // VPIO picks its devices on start
    #endif
    player.play()
    silence?.resume()
    self.engine = engine
    self.player = player
    self.toPlayback = toPlayback
  }

  private func tapMicrophone(of engine: AVAudioEngine, voiceProcessing: Bool, pinInput: String,
                             _ sink: @escaping (Data) -> Void) throws {
    let input = engine.inputNode
    // An input without a usable format (the iOS simulator on a Mac without a microphone reports
    // 1 ch, 0 Hz) makes AVAudioEngine raise an Objective-C exception, which ends the app, as soon
    // as voice processing or a tap reconnects it: checked before either.
    let hardware = input.inputFormat(forBus: 0)
    guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw Self.noInput }
    var pinned: [String] = []
    if pinInput == "before" { pinned.append("开之前：" + pin(input)) }
    try input.setVoiceProcessingEnabled(voiceProcessing)
    if pinInput == "after" { pinned.append("开之后：" + pin(input)) }
    pinResult = pinned.isEmpty ? nil : pinned.joined(separator: "\n")
    let captured = input.outputFormat(forBus: 0)
    guard captured.sampleRate > 0, captured.channelCount > 0 else {
      try? input.setVoiceProcessingEnabled(false)
      throw Self.noInput
    }
    captureFormat = captured
    guard let toWire = AVAudioConverter(from: captured, to: wire) else {
      throw NSError(domain: "RungicLink", code: 1, userInfo: [NSLocalizedDescriptionKey: "unsupported audio format \(captured)"])
    }
    toWire.downmix = true
    // Runs on the audio thread: converts and hands the 24 kHz samples to the main queue, which cuts
    // them into the uplink's 20 ms chunks.
    let deliver: (AVAudioPCMBuffer, UInt64?) -> Void = { [weak self] buffer, hostTime in
      guard let self, let converted = self.convert(buffer, with: toWire, to: self.wire),
            let samples = converted.int16ChannelData else { return }
      let data = Data(bytes: samples[0], count: Int(converted.frameLength) * 2)
      let frames = Int(buffer.frameLength)
      DispatchQueue.main.async {
        self.counted(frames: frames, hostTime: hostTime)
        self.pending.append(data)
        while self.pending.count >= self.chunkBytes {
          sink(Data(self.pending.prefix(self.chunkBytes)))
          self.pending.removeFirst(self.chunkBytes)
        }
      }
    }
    if captureNode == "sink" {
      let node = AVAudioSinkNode { timestamp, frameCount, list in
        guard let buffer = AVAudioPCMBuffer(pcmFormat: captured, bufferListNoCopy: list, deallocator: nil) else { return noErr }
        buffer.frameLength = frameCount
        let time = timestamp.pointee
        deliver(buffer, time.mFlags.contains(.hostTimeValid) ? time.mHostTime : nil)
        return noErr
      }
      engine.attach(node)
      engine.connect(input, to: node, format: captured)
      sinkNode = node
    } else {
      input.installTap(onBus: 0, bufferSize: 2048, format: captured) { buffer, when in
        deliver(buffer, when.isHostTimeValid ? when.hostTime : nil)
      }
    }
    usesMicrophone = true
  }

  private func counted(frames: Int, hostTime: UInt64?) {
    captureBuffers += 1
    captureFrames = frames
    guard let hostTime else { return }
    let age = (AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: hostTime)) * 1000
    captureAgeMs = age
    captureAgeMaxMs = max(captureAgeMaxMs, age)
  }

  /// docs/123 通话延迟: this Mac's side of the call's latency, for the call's stats log.
  public func stats() -> [String: Any] {
    var stats: [String: Any] = ["captureNode": usesMicrophone ? (sinkNode != nil ? "sink" : "tap") : "none",
                                "captureBuffers": captureBuffers, "captureFrames": captureFrames,
                                "captureAgeMs": captureAgeMs, "captureAgeMaxMs": captureAgeMaxMs,
                                "captureRate": captureFormat?.sampleRate ?? 0, "pendingBytes": pending.count,
                                "playScheduledFrames": scheduledFrames, "playQueuedBytes": queuedBytes()]
    if let engine {
      if usesMicrophone { stats["inputLatencyMs"] = engine.inputNode.presentationLatency * 1000 }
      stats["outputLatencyMs"] = engine.outputNode.presentationLatency * 1000
    }
    return stats
  }

  /// The phone's sound scheduled here and not yet played back, in bytes of the wire format.
  private func queuedBytes() -> Int {
    playedLock.lock()
    defer { playedLock.unlock() }
    return Int(max(0, scheduledFrames - playedFrames)) * 2
  }

  private var usesMicrophone = false

  #if os(macOS)
  /// Binds [input] to the system's default input device both ways an I/O unit offers, and says
  /// what each returned.
  private func pin(_ input: AVAudioInputNode) -> String {
    guard let id = AudioInputs.defaultInput() else { return "没有默认输入" }
    let name = AudioInputs.name(id) ?? "\(id)"
    var results: [String] = []
    do {
      try input.auAudioUnit.setDeviceID(id)
      results.append("auAudioUnit.setDeviceID(\(name)) 成功")
    } catch {
      results.append("auAudioUnit.setDeviceID(\(name)) 失败：\((error as NSError).code)")
    }
    if let unit = input.audioUnit {
      var device = id
      let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                        &device, UInt32(MemoryLayout<AudioDeviceID>.size))
      results.append("CurrentDevice=\(name)：\(status == noErr ? "成功" : "OSStatus \(status)")")
    }
    return results.joined(separator: "；")
  }

  #else
  /// An iPhone's input follows the audio session's route; there is no device to bind.
  private func pin(_ input: AVAudioInputNode) -> String { "iPhone 的输入跟音频会话的线路走，不能指定" }
  #endif

  /// 麦克风测试: the devices the running engine's I/O units are bound to, as (label, value) rows.
  /// With voice processing the input and output nodes share one AUVoiceIO unit, whose global
  /// CurrentDevice may name the output side only: so both elements, both nodes, the channel
  /// counts per direction, and an aggregate's active sub-devices.
  public func diagnostics() -> [[String]] {
    guard let engine, usesMicrophone else { return [] }
    #if os(iOS)
    var rows = AudioRoute.rows()
    rows.append(["输入节点格式", "\(engine.inputNode.outputFormat(forBus: 0))"])
    rows.append(["输入节点硬件格式", "\(engine.inputNode.inputFormat(forBus: 0))"])
    if let pinResult { rows.append(["指定输入的结果", pinResult]) }
    return rows
    #else
    let input = engine.inputNode
    let output = engine.outputNode
    var rows: [[String]] = []
    for (label, unit) in [("输入节点", input.audioUnit), ("输出节点", output.audioUnit)] {
      for element: AudioUnitElement in [0, 1] {
        rows.append(["\(label) CurrentDevice（元素 \(element)）", AudioInputs.currentDescription(of: unit, element: element)])
      }
    }
    rows.append(["输入输出同一个 unit", input.audioUnit == output.audioUnit ? "是" : "否"])
    rows.append(["输入节点 auAudioUnit.deviceID", AudioInputs.longDescription(input.auAudioUnit.deviceID)])
    rows.append(["输出节点 auAudioUnit.deviceID", AudioInputs.longDescription(output.auAudioUnit.deviceID)])
    rows.append(["输入节点格式", "\(input.outputFormat(forBus: 0))"])
    rows.append(["输入节点硬件格式", "\(input.inputFormat(forBus: 0))"])
    if let pinResult { rows.append(["指定输入的结果", pinResult]) }
    return rows
    #endif
  }

  /// Whether the microphone is tapped with voice processing on.
  public var voiceProcessing: Bool { usesMicrophone && (engine?.inputNode.isVoiceProcessingEnabled ?? false) }

  /// The call card's 回声消除 switch, and the safety net when voice processing delivers nothing
  /// but zeros (measured on a virtual input device): the same capture again with [on], to the
  /// same sink, the call going on. Sound of the phone's already queued for playback is dropped.
  /// If the new setting cannot start, the old one comes back and the error is thrown.
  public func setVoiceProcessing(_ on: Bool) throws {
    guard let sink, usesMicrophone, on != voiceProcessing else { return }
    do {
      try start(microphone: true, voiceProcessing: on, sink)
    } catch {
      try? start(microphone: true, voiceProcessing: !on, sink)
      throw error
    }
  }

  /// Schedules [pcm] (whole samples) and says how many bytes of the phone's sound now wait to be
  /// played (empty [pcm]: only says that), for CallAudio's playout bound (docs/123 通话延迟).
  public func play(_ pcm: Data) -> Int {
    guard let player, let toPlayback, pcm.count >= 2,
          let wireBuffer = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return queuedBytes() }
    wireBuffer.frameLength = wireBuffer.frameCapacity
    pcm.withUnsafeBytes { raw in
      if let base = raw.baseAddress { memcpy(wireBuffer.int16ChannelData![0], base, Int(wireBuffer.frameLength) * 2) }
    }
    guard let buffer = convert(wireBuffer, with: toPlayback, to: playback) else { return queuedBytes() }
    let frames = Int64(buffer.frameLength)
    let scheduledIn = generation
    playedLock.lock()
    scheduledFrames += frames
    playedLock.unlock()
    // .dataRendered: the player's own queue. .dataPlayedBack would also count the engine's and
    // the device's output pipeline, a floor the bound can never get under (measured 2026-12-22:
    // it then cut the downlink every few seconds).
    player.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self] _ in
      guard let self else { return }
      self.playedLock.lock()
      if self.generation == scheduledIn { self.playedFrames += frames }
      self.playedLock.unlock()
    }
    return queuedBytes()
  }

  public func stop() {
    silence?.cancel()
    silence = nil
    playedLock.lock()
    generation += 1
    scheduledFrames = 0
    playedFrames = 0
    playedLock.unlock()
    captureBuffers = 0
    captureFrames = 0
    captureAgeMs = 0
    captureAgeMaxMs = 0
    guard let engine else { return }
    if usesMicrophone && sinkNode == nil { engine.inputNode.removeTap(onBus: 0) }
    player?.stop()
    engine.stop()
    if usesMicrophone { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    usesMicrophone = false
    if let sinkNode { engine.detach(sinkNode) }
    sinkNode = nil
    captureFormat = nil
    #if os(macOS)
    captureDevice = nil
    #endif
    sink = nil
    self.engine = nil
    player = nil
    toPlayback = nil
    pending.removeAll()
  }

  private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    var given = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
      if given {
        status.pointee = .noDataNow
        return nil
      }
      given = true
      status.pointee = .haveData
      return buffer
    }
    return error == nil && output.frameLength > 0 ? output : nil
  }
}

