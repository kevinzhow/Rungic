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

  /// [sink] is called on the main queue with each uplink chunk. A call always has
  /// [voiceProcessing]; 麦克风测试 turns it off to compare.
  func start(microphone: Bool, voiceProcessing: Bool = true, _ sink: @escaping (Data) -> Void) throws {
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
      try tapMicrophone(of: engine, voiceProcessing: voiceProcessing, sink)
    } else {
      let timer = DispatchSource.makeTimerSource(queue: .main)
      let chunk = Data(count: chunkBytes)              // 20 ms of silence
      timer.schedule(deadline: .now(), repeating: .milliseconds(20))
      timer.setEventHandler { sink(chunk) }
      silence = timer
    }
    engine.prepare()
    try engine.start()
    player.play()
    silence?.resume()
    self.engine = engine
    self.player = player
    self.toPlayback = toPlayback
  }

  private func tapMicrophone(of engine: AVAudioEngine, voiceProcessing: Bool, _ sink: @escaping (Data) -> Void) throws {
    let input = engine.inputNode
    try input.setVoiceProcessingEnabled(voiceProcessing)
    let captured = input.outputFormat(forBus: 0)
    captureFormat = captured
    captureDevice = AudioInputs.current(of: input)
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

  /// The device an engine's input node reads.
  static func current(of input: AVAudioInputNode) -> AudioDeviceID? {
    guard let unit = input.audioUnit else { return nil }
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
    return status == noErr && id != kAudioObjectUnknown ? id : nil
  }

  static func name(_ id: AudioDeviceID) -> String? {
    var query = address(kAudioObjectPropertyName)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &query, 0, nil, &size, $0) }
    guard status == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
  }

  static func inputChannels(_ id: AudioDeviceID) -> Int {
    var query = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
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
