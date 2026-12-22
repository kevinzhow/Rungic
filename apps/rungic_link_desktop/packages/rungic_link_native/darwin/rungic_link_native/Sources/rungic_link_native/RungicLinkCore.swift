import AVFoundation
import Foundation
#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif

/// Registered by Flutter in both runners so this module is linked in; the channels belong to each
/// runner's RungicLinkNative, which hands the shared methods to [RungicLinkCore].
public final class RungicLinkNativePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {}
}

#if os(iOS)
/// Who owns the iPhone's audio session while a call's sound runs here: CallKit activates it for
/// a call, and the engine must only start once it has (ios/Runner/CallKitCalls.swift).
public protocol AudioSessionOwner: AnyObject {
  /// Calls [ready] on the main queue once the engine may start (nil), or with why it may not.
  func audioWillStart(_ ready: @escaping (Error?) -> Void)
  func audioDidStop()
}
#endif

/// The methods of `rungic_link/native` that are the same on a Mac and an iPhone (docs/123 电脑端):
/// the keychain, notifications, call audio and the microphone, plus the `rungic_link/microphone`
/// event channel. The runner's handler asks [handle] first and answers the rest itself.
public final class RungicLinkCore: NSObject, FlutterStreamHandler {
  public let notifications = LinkNotifications()
  public let audio = CallAudioEngine()
  private let microphone: FlutterEventChannel
  private var microphoneSink: FlutterEventSink?
  #if os(iOS)
  public weak var audioSessionOwner: AudioSessionOwner?
  #endif

  public init(messenger: FlutterBinaryMessenger) {
    microphone = FlutterEventChannel(name: "rungic_link/microphone", binaryMessenger: messenger)
    super.init()
    microphone.setStreamHandler(self)
    notifications.setUp()
  }

  /// Answers [call] if it is one of the shared methods; false leaves it to the runner.
  public func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) -> Bool {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "keychainRead":
      result(Keychain.read(args["key"] as? String ?? ""))
    case "keychainWrite":
      let status = Keychain.write(args["key"] as? String ?? "", args["value"] as? String ?? "")
      result(status == errSecSuccess ? nil : FlutterError(code: "keychain", message: Keychain.message(status), details: Int(status)))
    case "notify":
      notifications.notify(id: args["id"] as? String ?? UUID().uuidString, kind: args["kind"] as? String ?? "",
                           title: args["title"] as? String ?? "", body: args["body"] as? String ?? "",
                           info: args["info"] as? [String: String] ?? [:])
      result(nil)
    case "unnotify":
      notifications.withdraw(args["id"] as? String ?? "")
      result(nil)
    case "audioStart":
      startAudio(voiceProcessing: args["voiceProcessing"] as? Bool ?? true, pinInput: args["pinInput"] as? String ?? "none", result)
    case "audioSetVoiceProcessing":
      do {
        try audio.setVoiceProcessing(args["on"] as? Bool ?? true)
        result(captureInfo(microphone: true, reason: nil))
      } catch {
        result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
      }
    case "micInfo":
      result(Self.microphoneInfo())
    case "micRequestAccess":
      AVCaptureDevice.requestAccess(for: .audio) { granted in DispatchQueue.main.async { result(granted) } }
    case "audioPlay":
      result(audio.play((args["pcm"] as? FlutterStandardTypedData)?.data ?? Data()))
    case "audioStats":
      result(audio.stats())
    #if os(iOS)
    case "audioSpeaker":
      let on = args["on"] as? Bool ?? false
      do {
        try AudioRoute.setSpeaker(on)
        result(on)
      } catch {
        result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
      }
    #endif
    case "audioStop":
      audio.stop()
      #if os(iOS)
      if let owner = audioSessionOwner { owner.audioDidStop() } else { Self.deactivateSession() }
      #endif
      result(nil)
    default:
      return false
    }
    return true
  }

  // MARK: call audio

  /// No input device (a Mac mini) or no access: the call still plays here, the uplink is silence.
  /// 麦克风测试 starts the same way, optionally without voice processing.
  private func startAudio(voiceProcessing: Bool, pinInput: String, _ result: @escaping FlutterResult) {
    let begin: (Bool, String?) -> Void = { [weak self] microphone, reason in
      DispatchQueue.main.async {
        guard let self else { return }
        self.inSession { [weak self] error in
          guard let self else { return }
          if let error {
            result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
            return
          }
          let sink: (Data) -> Void = { [weak self] chunk in self?.microphoneSink?(FlutterStandardTypedData(bytes: chunk)) }
          do {
            try self.audio.start(microphone: microphone, voiceProcessing: voiceProcessing, pinInput: pinInput, sink)
            result(self.captureInfo(microphone: microphone, reason: reason))
          } catch let error as NSError where microphone && error == CallAudioEngine.noInput {
            // No usable microphone after all: the call still plays here, the uplink is silence.
            do {
              try self.audio.start(microphone: false, voiceProcessing: voiceProcessing, pinInput: pinInput, sink)
              result(self.captureInfo(microphone: false, reason: "noDevice"))
            } catch {
              result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
            }
          } catch {
            result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
    #if os(iOS)
    do {
      try AudioRoute.configure(voiceChat: voiceProcessing)
    } catch {
      result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
      return
    }
    let hasInput = AVAudioSession.sharedInstance().isInputAvailable
    #else
    let hasInput = AVCaptureDevice.default(for: .audio) != nil
    #endif
    if !hasInput {
      begin(false, "noDevice")
    } else {
      AVCaptureDevice.requestAccess(for: .audio) { granted in begin(granted, granted ? nil : "denied") }
    }
  }

  /// Runs [body] once the audio may run: at once on a Mac; on an iPhone inside the active session.
  private func inSession(_ body: @escaping (Error?) -> Void) {
    #if os(iOS)
    if let owner = audioSessionOwner {
      owner.audioWillStart(body)
      return
    }
    do {
      try AVAudioSession.sharedInstance().setActive(true)
      body(nil)
    } catch {
      body(error)
    }
    #else
    body(nil)
    #endif
  }

  #if os(iOS)
  /// The session a call's sound runs in, set before CallKit activates it (an answer or a dial).
  public static func prepareCallSession() {
    try? AudioRoute.configure(voiceChat: true)
  }

  /// Gives the sound back to other apps once no call (and no 麦克风测试) needs it.
  public static func deactivateSession() {
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
  #endif

  /// What a call's capture reads, for 麦克风测试 and the call's hint.
  private func captureInfo(microphone: Bool, reason: String?) -> [String: Any] {
    var info: [String: Any] = ["microphone": microphone, "voiceProcessing": audio.voiceProcessing]
    if let reason { info["reason"] = reason }
    if let format = audio.captureFormat { info["format"] = "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch" }
    #if os(macOS)
    if let device = audio.captureDevice { info["device"] = AudioInputs.name(device) ?? "\(device)" }
    #else
    if microphone, let input = AudioRoute.defaultInput() { info["device"] = input.portName }
    #endif
    info["diagnostics"] = audio.diagnostics()
    return info
  }

  /// 麦克风测试: the permission, AVCaptureDevice's default and the system's inputs.
  static func microphoneInfo() -> [String: Any] {
    let authorization = switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined: "notDetermined"
    case .denied: "denied"
    case .restricted: "restricted"
    case .authorized: "authorized"
    @unknown default: "unknown"
    }
    #if os(macOS)
    let defaultInput: Any = AudioInputs.defaultInput().map(AudioInputs.describe) ?? NSNull()
    let inputs = AudioInputs.all().map(AudioInputs.describe)
    #else
    let defaultInput: Any = AudioRoute.defaultInput().map(AudioRoute.describe) ?? NSNull()
    let inputs = AudioRoute.all().map(AudioRoute.describe)
    #endif
    return [
      "authorization": authorization,
      "captureDefault": AVCaptureDevice.default(for: .audio)?.localizedName ?? NSNull(),
      "defaultInput": defaultInput,
      "inputs": inputs,
    ]
  }

  // MARK: microphone events

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    microphoneSink = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    microphoneSink = nil
    return nil
  }
}
