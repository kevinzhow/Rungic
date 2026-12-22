import Flutter
import UIKit
import rungic_link_native

/// The iPhone half of Rungic Link (docs/123 “iPhone”), on the same channels as the Mac's
/// (macos/Runner/RungicLinkNative.swift) so the Flutter side is one: the keychain, notifications,
/// call audio and the microphone are RungicLinkCore's (packages/rungic_link_native); calls go to
/// CallKit (CallKitCalls); pushes while away come through LinkPush (docs/125). The Mac's window, menu bar, drag and drop and key capture have no
/// counterpart: they answer and do nothing, as on Android (lib/src/platform/capabilities.dart
/// keeps the pages from asking for most of them).
final class RungicLinkNative {
  private let channel: FlutterMethodChannel
  private let android: FlutterMethodChannel
  private let core: RungicLinkCore
  private var calls: CallKitCalls!
  private(set) var push: LinkPush!

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "rungic_link/native", binaryMessenger: messenger)
    android = FlutterMethodChannel(name: "rungic_link/android", binaryMessenger: messenger)
    core = RungicLinkCore(messenger: messenger)
    calls = CallKitCalls { [weak self] action, callId, text in
      var args: [String: Any] = ["id": "callkit-\(callId)", "action": action, "info": ["call": callId]]
      if let text { args["text"] = text }
      self?.channel.invokeMethod("notificationAction", arguments: args)
    }
    core.audioSessionOwner = calls
    calls.onPushFailed = { [weak self] callId in
      self?.core.notifications.notify(id: "push-call-\(callId)", kind: "", title: "Rungic Link",
                                      body: "连不上手机，这通来电没法在这里接", info: [:])
    }
    push = LinkPush(channel: channel, calls: calls)
    core.notifications.onAction = { [weak self] args in
      self?.channel.invokeMethod("notificationAction", arguments: args)
    }
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    android.setMethodCallHandler { call, result in Self.handleAndroid(call, result) }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if core.handle(call, result) { return }
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "calls":
      calls.report(args["calls"] as? [[String: Any]] ?? [], online: args["online"] as? Bool ?? true,
                   seen: args["seen"] as? Int ?? 0)
      result(nil)
    case "pushInfo":
      result(push.info(device: args["device"] as? String ?? ""))
    case "pushWoken":
      result(push.lastWake)
    case "deviceName":
      // Since iOS 16 this is the model ("iPhone") unless the app holds the user-assigned-device-name
      // entitlement, which Apple grants on request; the model is still a name the phone can show.
      result(UIDevice.current.name)
    case "micOpenSettings":
      if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
      result(nil)
    case "status", "showWindow", "hideWindow", "windowMode":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// `rungic_link/android` (docs/124 §7): only the pasteboard's change count means anything on an
  /// iPhone; the rest belongs to the Mac's window.
  private static func handleAndroid(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "pasteboardChangeCount":
      result(UIPasteboard.general.changeCount)
    case "keyCapture", "dropTarget", "revealFile":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
