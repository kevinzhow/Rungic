import Cocoa
import FlutterMacOS

/// Android's screen in the remote desktop (docs/124 §7), on its own channel `rungic_link/android`:
/// ⌘ keys go to the picture before the menu bar while it holds the keyboard, files dropped on the
/// window go to Flutter, the pasteboard's change count (read without reading its content), and
/// 在 Finder 中显示 for a file brought from the phone.
final class AndroidScreenNative {
  private let channel: FlutterMethodChannel
  private let dropView: FileDropView

  /// Set by Flutter while Android's picture has the keyboard focus.
  private(set) var keyCapture = false

  init(messenger: FlutterBinaryMessenger, dropView: FileDropView) {
    channel = FlutterMethodChannel(name: "rungic_link/android", binaryMessenger: messenger)
    self.dropView = dropView
    dropView.onDrag = { [weak self] phase, paths in
      self?.channel.invokeMethod("drop", arguments: ["phase": phase, "paths": paths])
    }
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "keyCapture":
      keyCapture = args["on"] as? Bool ?? false
      result(nil)
    case "dropTarget":
      dropView.accepting = args["on"] as? Bool ?? false
      result(nil)
    case "pasteboardChangeCount":
      result(NSPasteboard.general.changeCount)
    case "revealFile":
      if let path = args["path"] as? String {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path).resolvingSymlinksInPath()])
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Whether the window should hand [event] to the picture rather than the menu bar: every ⌘ key
  /// while captured except Quit (⌘Q), Hide (⌘H, ⌘⌥H), Settings (⌘,), next window (⌘`) and full
  /// screen (⌃⌘F). ⌘⇧H is Android's Home, so only ⌘H without Shift stays with the system.
  func captures(_ event: NSEvent) -> Bool {
    guard keyCapture, event.type == .keyDown else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.command) else { return false }
    let key = (event.charactersIgnoringModifiers ?? "").lowercased()
    switch key {
    case "q", ",", "`": return false
    case "h": return flags.contains(.shift)
    case "f": return !flags.contains(.control)
    default: return true
    }
  }
}

/// The window's content between the desktop container and Flutter: takes files dragged onto the
/// window while [accepting] (only while Android's screen is on view) and reports them as paths.
/// Mouse events pass through to Flutter: this view is never a hit-test target itself.
final class FileDropView: NSView {
  var accepting = false
  var onDrag: ((String, [String]) -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    registerForDraggedTypes([.fileURL])
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    registerForDraggedTypes([.fileURL])
  }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  private func files(_ info: NSDraggingInfo) -> [URL] {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard accepting, !files(sender).isEmpty else { return [] }
    onDrag?("enter", [])
    return .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    accepting ? .copy : []
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    onDrag?("exit", [])
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let paths = files(sender).map(\.path)
    guard accepting, !paths.isEmpty else {
      onDrag?("exit", [])
      return false
    }
    onDrag?("files", paths)
    return true
  }
}
