import Cocoa
import FlutterMacOS
import rungic_link_native

/// The macOS half of Rungic Link (docs/123): the menu-bar item and the window. The system
/// notifications for new SMS and incoming calls, the keychain item holding this computer's
/// identity, call audio and the microphone are RungicLinkCore's (packages/rungic_link_native,
/// shared with the iPhone). Everything else (the protocol, the screens) is Flutter. One method
/// channel, plus an event channel for the microphone.
final class RungicLinkNative: NSObject {
  private let channel: FlutterMethodChannel
  private let core: RungicLinkCore
  private weak var window: NSWindow?
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var large = false

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    channel = FlutterMethodChannel(name: "rungic_link/native", binaryMessenger: messenger)
    core = RungicLinkCore(messenger: messenger)
    self.window = window
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    core.notifications.onAction = { [weak self] args in
      guard let self else { return }
      self.channel.invokeMethod("notificationAction", arguments: args)
      if LinkNotifications.opens(args) { self.showWindow() }
    }
    setUpStatusItem()
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if core.handle(call, result) { return }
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
    case "micOpenSettings":
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
        NSWorkspace.shared.open(url)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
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
}
