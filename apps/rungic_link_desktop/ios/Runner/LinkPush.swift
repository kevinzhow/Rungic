import Flutter
import PushKit
import UIKit

/// Pushes while the app is not in the foreground (docs/125 §5): the VoIP token (PushKit) for
/// calls, the APNs token for texts, both handed to the gateway by Flutter (`push.register`) with
/// this app's sealing key (PushSeal).
///
/// A VoIP push is reported to CallKit before its handler returns, as iOS requires (CallKitCalls
/// `reportPushed`, with the number when the push carries it sealed), and Flutter is told to
/// connect (`pushWake`). Going to the background and back is told to Flutter (`pushAway`), which
/// tells the gateway: while away the gateway pushes although the connection is still open, since
/// iOS suspends the app.
final class LinkPush: NSObject, PKPushRegistryDelegate {
  private let channel: FlutterMethodChannel
  private let calls: CallKitCalls
  private let registry = PKPushRegistry(queue: .main)
  private var voipToken: String?
  private var alertToken: String?
  private var observers: [NSObjectProtocol] = []

  /// The newest VoIP push, `{call, seq}`: one that launched the app arrives before Flutter listens
  /// (its `pushWake` is lost then), so Flutter asks for it at start (`pushWoken`).
  private(set) var lastWake: [String: Any]?

  /// Which APNs a token of this build belongs to: Info.plist `RLPushEnvironment`, from the build
  /// configuration (Debug: `sandbox`; Release and Profile: `production`, what TestFlight and the
  /// App Store install).
  private static var environment: String {
    Bundle.main.object(forInfoDictionaryKey: "RLPushEnvironment") as? String == "sandbox" ? "sandbox" : "production"
  }

  init(channel: FlutterMethodChannel, calls: CallKitCalls) {
    self.channel = channel
    self.calls = calls
    super.init()
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    UIApplication.shared.registerForRemoteNotifications()
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        self?.tellAway(true)
      },
      center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
        self?.tellAway(false)
      },
    ]
  }

  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  private static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }

  /// AppDelegate's `didRegisterForRemoteNotificationsWithDeviceToken`.
  func alertTokenArrived(_ token: Data) {
    let value = Self.hex(token)
    guard value != alertToken else { return }
    alertToken = value
    channel.invokeMethod("pushChanged", arguments: nil)
  }

  /// Flutter's `pushInfo`: what `push.register` carries, or nil before there is a token or when the
  /// key cannot be kept. The key is made at the first ask, token or not.
  func info(device: String) -> [String: Any]? {
    guard !device.isEmpty else { return nil }
    let secret: PushSecret
    do {
      secret = try PushSeal.secret(for: device)
    } catch {
      NSLog("Rungic Link push: the sealing key could not be stored: %@", "\(error)")
      return nil
    }
    guard voipToken != nil || alertToken != nil else { return nil }
    var info: [String: Any] = [
      "topic": Bundle.main.bundleIdentifier ?? "",
      "environment": Self.environment,
      "sealKey": secret.key.base64EncodedString(),
      "away": UIApplication.shared.applicationState == .background,
    ]
    if let voipToken { info["voipToken"] = voipToken }
    if let alertToken { info["alertToken"] = alertToken }
    return info
  }

  /// The app went to the background (or came back): Flutter tells the gateway while iOS still
  /// lets the app run, a few seconds at most.
  private func tellAway(_ away: Bool) {
    let application = UIApplication.shared
    var task = UIBackgroundTaskIdentifier.invalid
    let finish = {
      guard task != .invalid else { return }
      application.endBackgroundTask(task)
      task = .invalid
    }
    task = application.beginBackgroundTask(withName: "rungic-link-away", expirationHandler: finish)
    channel.invokeMethod("pushAway", arguments: ["away": away]) { _ in finish() }
  }

  // MARK: PKPushRegistryDelegate

  func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
    let value = Self.hex(pushCredentials.token)
    guard type == .voIP, value != voipToken else { return }
    voipToken = value
    channel.invokeMethod("pushChanged", arguments: nil)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    voipToken = nil
    channel.invokeMethod("pushChanged", arguments: nil)
  }

  func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                    for type: PKPushType, completion: @escaping () -> Void) {
    let rl = payload.dictionaryPayload["rl"] as? [String: Any] ?? [:]
    let callId = rl["call"] as? String ?? ""
    var number: String?
    if let sealed = rl["sealed"] as? String, let secret = PushSeal.load() {
      number = (try? PushSeal.open(SealedCall.self, sealed, with: secret))?.number
    }
    let seq = calls.reportPushed(callId: callId, number: number, completion: completion)
    lastWake = ["call": callId, "seq": seq]
    channel.invokeMethod("pushWake", arguments: lastWake)
  }
}
