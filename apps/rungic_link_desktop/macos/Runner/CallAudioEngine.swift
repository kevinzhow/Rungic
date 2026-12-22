import AudioToolbox
import AVFoundation
import CoreAudio

/// One call's audio on this Mac (docs/123 §6): the microphone to 24 kHz mono s16le in 20 ms chunks
/// for the call's uplink, and the phone's downlink played back. Voice processing on the engine's
/// input node is Apple's echo canceller: without it the other party hears themselves.
///
/// Without a microphone (a Mac mini has none built in, or access was refused) the downlink still
/// plays and the uplink is silence at the same pace: the phone's CallDaemon gives up on a call
/// whose uplink stops (docs/123, 实现).
final class CallAudioEngine {
  private let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
  private let playback = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var toPlayback: AVAudioConverter?
  private var pending = Data()
  private var silence: DispatchSourceTimer?
  private let chunkBytes = 960

  /// Once started with the microphone: the format the input node delivers and the device it
  /// reads (with voice processing on, Apple's aggregate device), for 麦克风测试.
  private(set) var captureFormat: AVAudioFormat?
  private(set) var captureDevice: AudioDeviceID?
  private var sink: ((Data) -> Void)?
  /// 麦克风测试's experiment: what binding the input to the default input device returned.
  private var pinResult: String?

  /// [sink] is called on the main queue with each uplink chunk. A call decides [voiceProcessing]
  /// by its input device; 麦克风测试 can force it, and with [pinInput] (`before` or `after`
  /// enabling voice processing) bind the input to the system's default input explicitly.
  func start(microphone: Bool, voiceProcessing: Bool = true, pinInput: String = "none",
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
    if microphone { captureDevice = AudioInputs.current(of: engine.inputNode) }  // VPIO picks its devices on start
    player.play()
    silence?.resume()
    self.engine = engine
    self.player = player
    self.toPlayback = toPlayback
  }

  private func tapMicrophone(of engine: AVAudioEngine, voiceProcessing: Bool, pinInput: String,
                             _ sink: @escaping (Data) -> Void) throws {
    let input = engine.inputNode
    var pinned: [String] = []
    if pinInput == "before" { pinned.append("开之前：" + pin(input)) }
    try input.setVoiceProcessingEnabled(voiceProcessing)
    if pinInput == "after" { pinned.append("开之后：" + pin(input)) }
    pinResult = pinned.isEmpty ? nil : pinned.joined(separator: "\n")
    let captured = input.outputFormat(forBus: 0)
    captureFormat = captured
    guard let toWire = AVAudioConverter(from: captured, to: wire) else {
      throw NSError(domain: "RungicLink", code: 1, userInfo: [NSLocalizedDescriptionKey: "unsupported audio format \(captured)"])
    }
    toWire.downmix = true
    input.installTap(onBus: 0, bufferSize: 2048, format: captured) { [weak self] buffer, _ in
      guard let self, let converted = self.convert(buffer, with: toWire, to: self.wire),
            let samples = converted.int16ChannelData else { return }
      let data = Data(bytes: samples[0], count: Int(converted.frameLength) * 2)
      DispatchQueue.main.async {
        self.pending.append(data)
        while self.pending.count >= self.chunkBytes {
          sink(Data(self.pending.prefix(self.chunkBytes)))
          self.pending.removeFirst(self.chunkBytes)
        }
      }
    }
    usesMicrophone = true
  }

  private var usesMicrophone = false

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

  /// 麦克风测试: the devices the running engine's I/O units are bound to, as (label, value) rows.
  /// With voice processing the input and output nodes share one AUVoiceIO unit, whose global
  /// CurrentDevice may name the output side only: so both elements, both nodes, the channel
  /// counts per direction, and an aggregate's active sub-devices.
  func diagnostics() -> [[String]] {
    guard let engine, usesMicrophone else { return [] }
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
  }

  /// Whether the microphone is tapped with voice processing on.
  var voiceProcessing: Bool { usesMicrophone && (engine?.inputNode.isVoiceProcessingEnabled ?? false) }

  /// The call card's 回声消除 switch, and the safety net when voice processing delivers nothing
  /// but zeros (measured on a virtual input device): the same capture again with [on], to the
  /// same sink, the call going on. Sound of the phone's already queued for playback is dropped.
  /// If the new setting cannot start, the old one comes back and the error is thrown.
  func setVoiceProcessing(_ on: Bool) throws {
    guard let sink, usesMicrophone, on != voiceProcessing else { return }
    do {
      try start(microphone: true, voiceProcessing: on, sink)
    } catch {
      try? start(microphone: true, voiceProcessing: !on, sink)
      throw error
    }
  }

  func play(_ pcm: Data) {
    guard let player, let toPlayback, pcm.count >= 2,
          let wireBuffer = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return }
    wireBuffer.frameLength = wireBuffer.frameCapacity
    pcm.withUnsafeBytes { raw in
      if let base = raw.baseAddress { memcpy(wireBuffer.int16ChannelData![0], base, Int(wireBuffer.frameLength) * 2) }
    }
    guard let buffer = convert(wireBuffer, with: toPlayback, to: playback) else { return }
    player.scheduleBuffer(buffer)
  }

  func stop() {
    silence?.cancel()
    silence = nil
    guard let engine else { return }
    if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
    player?.stop()
    engine.stop()
    if usesMicrophone { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    usesMicrophone = false
    captureFormat = nil
    captureDevice = nil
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

/// The Mac's audio inputs as CoreAudio sees them (麦克风测试).
enum AudioInputs {
  private static func address(_ selector: AudioObjectPropertySelector,
                              _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  static func defaultInput() -> AudioDeviceID? {
    var query = address(kAudioHardwarePropertyDefaultInputDevice)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &query, 0, nil, &size, &id)
    return status == noErr && id != kAudioObjectUnknown ? id : nil
  }

  /// Every device with at least one input channel.
  static func all() -> [AudioDeviceID] {
    var query = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &query, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &query, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.filter { inputChannels($0) > 0 }
  }

  /// The device an engine's input node reads (the unit's global CurrentDevice; with voice
  /// processing possibly its output side, see CallAudioEngine.diagnostics).
  static func current(of input: AVAudioInputNode) -> AudioDeviceID? {
    guard let unit = input.audioUnit else { return nil }
    var id = AudioDeviceID(kAudioObjectUnknown)
    return currentDevice(of: unit, element: 0, &id) == noErr && id != kAudioObjectUnknown ? id : nil
  }

  private static func currentDevice(of unit: AudioUnit, element: AudioUnitElement, _ id: inout AudioDeviceID) -> OSStatus {
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, element, &id, &size)
  }

  static func currentDescription(of unit: AudioUnit?, element: AudioUnitElement) -> String {
    guard let unit else { return "没有 unit" }
    var id = AudioDeviceID(kAudioObjectUnknown)
    let status = currentDevice(of: unit, element: element, &id)
    return status == noErr ? longDescription(id) : "OSStatus \(status)"
  }

  /// "Name · 入 2 / 出 0 · virtual", and for an aggregate its active sub-devices the same way.
  static func longDescription(_ id: AudioDeviceID) -> String {
    guard id != kAudioObjectUnknown else { return "无" }
    let own = "\(name(id) ?? "#\(id)") · 入 \(channels(id, kAudioObjectPropertyScopeInput)) / 出 \(channels(id, kAudioObjectPropertyScopeOutput)) · \(transport(id))"
    let subs = subDevices(id)
    guard !subs.isEmpty else { return own }
    return own + "\n子设备：" + subs.map { "\(name($0) ?? "#\($0)")（入 \(channels($0, kAudioObjectPropertyScopeInput)) / 出 \(channels($0, kAudioObjectPropertyScopeOutput))）" }.joined(separator: "，")
  }

  /// An aggregate device's active sub-devices (empty for any other device).
  static func subDevices(_ id: AudioDeviceID) -> [AudioObjectID] {
    var query = address(kAudioAggregateDevicePropertyActiveSubDeviceList)
    var size: UInt32 = 0
    guard AudioObjectHasProperty(id, &query), AudioObjectGetPropertyDataSize(id, &query, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &query, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
  }

  static func name(_ id: AudioDeviceID) -> String? {
    var query = address(kAudioObjectPropertyName)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &query, 0, nil, &size, $0) }
    guard status == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
  }

  static func inputChannels(_ id: AudioDeviceID) -> Int { channels(id, kAudioObjectPropertyScopeInput) }

  static func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
    var query = address(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &query, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &query, 0, nil, &size, raw) == noErr else { return 0 }
    let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
  }

  static func sampleRate(_ id: AudioDeviceID) -> Double {
    var query = address(kAudioDevicePropertyNominalSampleRate)
    var rate = Float64(0)
    var size = UInt32(MemoryLayout<Float64>.size)
    return AudioObjectGetPropertyData(id, &query, 0, nil, &size, &rate) == noErr ? rate : 0
  }

  static func transport(_ id: AudioDeviceID) -> String {
    var query = address(kAudioDevicePropertyTransportType)
    var type = UInt32(0)
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &query, 0, nil, &size, &type) == noErr else { return "" }
    switch type {
    case kAudioDeviceTransportTypeBuiltIn: return "builtIn"
    case kAudioDeviceTransportTypeUSB: return "usb"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
    case kAudioDeviceTransportTypeVirtual: return "virtual"
    case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: return "aggregate"
    case kAudioDeviceTransportTypePCI: return "pci"
    case kAudioDeviceTransportTypeFireWire: return "firewire"
    case kAudioDeviceTransportTypeThunderbolt: return "thunderbolt"
    case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
    case kAudioDeviceTransportTypeAirPlay: return "airplay"
    case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return "continuity"
    case 0: return ""
    default:
      let bytes = withUnsafeBytes(of: type.bigEndian) { Array($0) }
      return String(bytes: bytes, encoding: .ascii) ?? "\(type)"
    }
  }

  static func describe(_ id: AudioDeviceID) -> [String: Any] {
    ["id": Int(id), "name": name(id) ?? "\(id)", "sampleRate": sampleRate(id), "channels": inputChannels(id),
     "transport": transport(id)]
  }
}
