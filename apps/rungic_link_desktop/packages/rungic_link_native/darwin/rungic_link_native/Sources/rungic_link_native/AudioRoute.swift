#if os(iOS)
import AVFoundation

/// An iPhone's audio inputs as the audio session sees them (麦克风测试, the call's echo-cancellation
/// rule): the same shape AudioInputs gives on a Mac, so Flutter reads both alike.
enum AudioRoute {
  /// The session a call (and 麦克风测试) runs in: play and record, the receiver or a headset,
  /// Bluetooth hands-free allowed. `voiceChat` is the mode Apple's voice processing is tuned for.
  /// Every capture starts off the loudspeaker, as Flutter assumes (NativeCallAudio.speaker).
  static func configure(voiceChat: Bool) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: voiceChat ? .voiceChat : .default, options: [.allowBluetoothHFP])
    try? session.overrideOutputAudioPort(.none)
  }

  /// The call's sound on the loudspeaker, or back on the receiver (or the headset) (电话页的“扬声器”,
  /// LinkCapabilities.speakerChoice).
  static func setSpeaker(_ on: Bool) throws {
    try AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
  }

  static func defaultInput() -> AVAudioSessionPortDescription? {
    AVAudioSession.sharedInstance().currentRoute.inputs.first
  }

  static func all() -> [AVAudioSessionPortDescription] {
    AVAudioSession.sharedInstance().availableInputs ?? []
  }

  /// CoreAudio's transport words for the session's port types. A Bluetooth headset's microphone
  /// hears its own speaker no more than the receiver does, so it counts as an acoustic path.
  static func transport(_ type: AVAudioSession.Port) -> String {
    switch type {
    case .builtInMic: return "builtIn"
    case .headsetMic, .lineIn: return "wired"
    case .usbAudio: return "usb"
    case .bluetoothHFP, .bluetoothLE: return "bluetooth"
    case .carAudio: return "car"
    case .virtual: return "virtual"
    default: return type.rawValue
    }
  }

  static func describe(_ port: AVAudioSessionPortDescription) -> [String: Any] {
    ["id": port.uid, "name": port.portName, "sampleRate": AVAudioSession.sharedInstance().sampleRate,
     "channels": port.channels?.count ?? 0, "transport": transport(port.portType)]
  }

  /// 麦克风测试's rows for the running engine: the session and its route.
  static func rows() -> [[String]] {
    let session = AVAudioSession.sharedInstance()
    let route = session.currentRoute
    return [
      ["音频会话", "\(session.category.rawValue) · \(session.mode.rawValue)"],
      ["输入", route.inputs.map { "\($0.portName)（\($0.portType.rawValue)）" }.joined(separator: "，")],
      ["输出", route.outputs.map { "\($0.portName)（\($0.portType.rawValue)）" }.joined(separator: "，")],
      ["采样率 / IO 缓冲", "\(Int(session.sampleRate)) Hz / \(Int(session.ioBufferDuration * 1000)) ms"],
    ]
  }
}
#endif
