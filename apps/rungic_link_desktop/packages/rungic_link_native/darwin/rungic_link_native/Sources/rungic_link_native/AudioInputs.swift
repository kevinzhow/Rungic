#if os(macOS)
import AudioToolbox
import AVFoundation
import CoreAudio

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
#endif
