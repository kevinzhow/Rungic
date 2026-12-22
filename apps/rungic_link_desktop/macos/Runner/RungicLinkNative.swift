import AVFoundation
import Cocoa
import FlutterMacOS
import Security
import UserNotifications

/// The macOS half of Rungic Link (docs/123): the menu-bar item, the system notifications for new
/// SMS and incoming calls, the keychain item holding this computer's identity, and call audio.
/// Everything else (the protocol, the screens) is Flutter, shared with the later Windows and
/// Linux builds. One method channel, plus an event channel for the microphone.
final class RungicLinkNative: NSObject, UNUserNotificationCenterDelegate, FlutterStreamHandler {
  private let channel: FlutterMethodChannel
  private let microphone: FlutterEventChannel
  private weak var window: NSWindow?
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let audio = CallAudioEngine()
  private var microphoneSink: FlutterEventSink?
  private var large = false

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    channel = FlutterMethodChannel(name: "rungic_link/native", binaryMessenger: messenger)
    microphone = FlutterEventChannel(name: "rungic_link/microphone", binaryMessenger: messenger)
    self.window = window
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    microphone.setStreamHandler(self)
    setUpStatusItem()
    setUpNotifications()
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "status":
      setStatus(title: args["title"] as? String ?? "", tooltip: args["tooltip"] as? String ?? "",
                online: args["online"] as? Bool ?? false)
      result(nil)
    case "showWindow":
      showWindow()
      result(nil)
    case "hideWindow":
      hideWindow()
      result(nil)
    case "windowMode":
      setLarge(args["large"] as? Bool ?? false)
      result(nil)
    case "keychainRead":
      result(Keychain.read(args["key"] as? String ?? ""))
    case "keychainWrite":
      let status = Keychain.write(args["key"] as? String ?? "", args["value"] as? String ?? "")
      result(status == errSecSuccess ? nil : FlutterError(code: "keychain", message: SecCopyErrorMessageString(status, nil) as String?, details: Int(status)))
    case "notify":
      notify(id: args["id"] as? String ?? UUID().uuidString, kind: args["kind"] as? String ?? "",
             title: args["title"] as? String ?? "", body: args["body"] as? String ?? "",
             info: args["info"] as? [String: String] ?? [:])
      result(nil)
    case "unnotify":
      let ids = [args["id"] as? String ?? ""]
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
      UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
      result(nil)
    case "audioStart":
      // No input device (a Mac mini) or no access: the call still plays here, the uplink is silence.
      // 麦克风测试 starts the same way, optionally without voice processing.
      let voiceProcessing = args["voiceProcessing"] as? Bool ?? true
      let pinInput = args["pinInput"] as? String ?? "none"
      let begin: (Bool, String?) -> Void = { [weak self] microphone, reason in
        DispatchQueue.main.async {
          guard let self else { return }
          do {
            try self.audio.start(microphone: microphone, voiceProcessing: voiceProcessing, pinInput: pinInput) { [weak self] chunk in
              self?.microphoneSink?(FlutterStandardTypedData(bytes: chunk))
            }
            result(self.captureInfo(microphone: microphone, reason: reason))
          } catch {
            result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
          }
        }
      }
      if AVCaptureDevice.default(for: .audio) == nil {
        begin(false, "noDevice")
      } else {
        AVCaptureDevice.requestAccess(for: .audio) { granted in begin(granted, granted ? nil : "denied") }
      }
    case "audioSetVoiceProcessing":
      do {
        try audio.setVoiceProcessing(args["on"] as? Bool ?? true)
        result(captureInfo(microphone: true, reason: nil))
      } catch {
        result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
      }
    case "micInfo":
      let authorization = switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .notDetermined: "notDetermined"
      case .denied: "denied"
      case .restricted: "restricted"
      case .authorized: "authorized"
      @unknown default: "unknown"
      }
      result([
        "authorization": authorization,
        "captureDefault": AVCaptureDevice.default(for: .audio)?.localizedName ?? NSNull(),
        "defaultInput": AudioInputs.defaultInput().map(AudioInputs.describe) ?? NSNull(),
        "inputs": AudioInputs.all().map(AudioInputs.describe),
      ] as [String: Any])
    case "micRequestAccess":
      AVCaptureDevice.requestAccess(for: .audio) { granted in DispatchQueue.main.async { result(granted) } }
    case "micOpenSettings":
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
        NSWorkspace.shared.open(url)
      }
      result(nil)
    case "audioPlay":
      result(audio.play((args["pcm"] as? FlutterStandardTypedData)?.data ?? Data()))
    case "audioStats":
      result(audio.stats())
    case "audioStop":
      audio.stop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// What a call's capture reads, for 麦克风测试 and the call's hint.
  private func captureInfo(microphone: Bool, reason: String?) -> [String: Any] {
    var info: [String: Any] = ["microphone": microphone, "voiceProcessing": audio.voiceProcessing]
    if let reason { info["reason"] = reason }
    if let format = audio.captureFormat { info["format"] = "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch" }
    if let device = audio.captureDevice { info["device"] = AudioInputs.name(device) ?? "\(device)" }
    info["diagnostics"] = audio.diagnostics()
    return info
  }

  // MARK: menu bar

  private func setUpStatusItem() {
    guard let button = statusItem.button else { return }
    button.image = NSImage(systemSymbolName: "iphone.slash", accessibilityDescription: "Rungic Link")
    button.imagePosition = .imageLeading
    button.toolTip = "Rungic Link"
    button.target = self
    button.action = #selector(statusItemClicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  private func setStatus(title: String, tooltip: String, online: Bool) {
    guard let button = statusItem.button else { return }
    button.image = NSImage(systemSymbolName: online ? "iphone" : "iphone.slash", accessibilityDescription: tooltip)
    button.title = title.isEmpty ? "" : " \(title)"
    button.toolTip = tooltip
  }

  @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      menu.addItem(withTitle: "打开 Rungic Link", action: #selector(openFromMenu), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(withTitle: "退出 Rungic Link", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      statusItem.menu = menu
      sender.performClick(nil)
      statusItem.menu = nil
      return
    }
    if let window, window.isVisible, NSApp.isActive { hideWindow() } else { showWindow() }
  }

  @objc private func openFromMenu() { showWindow() }

  /// The window appears in the Dock only while it is open (the app is an accessory otherwise).
  func showWindow() {
    guard let window else { return }
    NSApp.setActivationPolicy(.regular)
    if !large { placeUnderStatusItem(window) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  /// Flutter hears of it ("windowHidden"): the next click on the menu-bar item opens the panel.
  func hideWindow() {
    window?.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    channel.invokeMethod("windowHidden", arguments: nil)
  }

  /// The panel (pairing, status, entries) hangs under the menu-bar item at a fixed size; the main
  /// window (sidebar and pages) is resizable down to a phone's width: the layout follows the width
  /// (lib/src/ui/shell.dart, RungicWidth), so a narrow window shows what Link shows on a phone.
  static let panelSize = NSSize(width: 380, height: 560)
  static let mainSize = NSSize(width: 1100, height: 720)
  static let mainMinSize = NSSize(width: 360, height: 560)

  private func setLarge(_ value: Bool) {
    guard let window, value != large else { return }
    large = value
    if value {
      window.styleMask.insert(.resizable)
      window.contentMinSize = Self.mainMinSize
      window.setContentSize(Self.mainSize)
      window.center()
    } else {
      window.styleMask.remove(.resizable)
      window.contentMinSize = Self.panelSize
      window.setContentSize(Self.panelSize)
      placeUnderStatusItem(window)
    }
  }

  /// Right after launch the item has no place in the menu bar yet (its window sits at 0,0): the
  /// panel then goes to the screen's top-right corner. Either way it stays on the screen.
  private func placeUnderStatusItem(_ window: NSWindow) {
    let size = window.frame.size
    guard let visible = (statusItem.button?.window?.screen ?? NSScreen.main)?.visibleFrame else { return }
    var anchor = NSRect(x: visible.maxX - 8 - size.width / 2, y: visible.maxY + 6, width: 0, height: 0)
    if let button = statusItem.button, let buttonWindow = button.window, buttonWindow.frame.minY >= visible.maxY - 1 {
      anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }
    var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 6)
    origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
    origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
    window.setFrameOrigin(origin)
  }

  // MARK: notifications

  private func setUpNotifications() {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    let reply = UNTextInputNotificationAction(identifier: "reply", title: "回复", options: [],
                                              textInputButtonTitle: "发送", textInputPlaceholder: "短信")
    let answer = UNNotificationAction(identifier: "answer", title: "接听", options: [.foreground])
    let hangup = UNNotificationAction(identifier: "hangup", title: "挂断", options: [.destructive])
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "sms", actions: [reply], intentIdentifiers: []),
      UNNotificationCategory(identifier: "call", actions: [answer, hangup], intentIdentifiers: []),
    ])
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  private func notify(id: String, kind: String, title: String, body: String, info: [String: String]) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = kind
    content.userInfo = info
    content.sound = kind == "call" ? .defaultCritical : .default
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    var args: [String: Any] = [
      "id": response.notification.request.identifier,
      "action": response.actionIdentifier,
      "info": response.notification.request.content.userInfo,
    ]
    if let input = response as? UNTextInputNotificationResponse { args["text"] = input.userText }
    channel.invokeMethod("notificationAction", arguments: args)
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier || response.actionIdentifier == "answer" {
      showWindow()
    }
    completionHandler()
  }

  // MARK: microphone events

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    microphoneSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    microphoneSink = nil
    return nil
  }
}

/// This computer's identity as one generic-password item in the login keychain: local to this
/// Mac and never synchronised (docs/123 §1).
enum Keychain {
  private static let service = "com.rungic.link"

  private static func query(_ key: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
  }

  static func read(_ key: String) -> String? {
    var query = query(key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func write(_ key: String, _ value: String) -> OSStatus {
    SecItemDelete(query(key) as CFDictionary)
    var item = query(key)
    item[kSecValueData as String] = Data(value.utf8)
    item[kSecAttrSynchronizable as String] = false
    item[kSecAttrLabel as String] = "Rungic Link identity"
    return SecItemAdd(item as CFDictionary, nil)
  }
}
