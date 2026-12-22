import Cocoa
import FlutterMacOS
import remote_surface_kit

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private(set) var native: RungicLinkNative?
  private(set) var android: AndroidScreenNative?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = frame
    // RemoteSurfaceKit presents desktop video in a layer below Flutter; the desktop page clears
    // the picture's rectangle and keeps its controls and input on top (as RemoteSurface does).
    let container = NSViewController()
    container.view = RdpDesktopContainer(frame: NSRect(origin: .zero, size: windowFrame.size))
    container.view.wantsLayer = true
    container.addChild(flutterViewController)
    flutterViewController.backgroundColor = .clear
    // Files dropped on Android's screen (docs/124 §7.4) land on a view around Flutter's; the
    // desktop video still goes into the container, below it.
    let drop = FileDropView(frame: container.view.bounds)
    drop.autoresizingMask = [.width, .height]
    flutterViewController.view.frame = drop.bounds
    flutterViewController.view.autoresizingMask = [.width, .height]
    drop.addSubview(flutterViewController.view)
    container.view.addSubview(drop)
    contentViewController = container
    setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    initialFirstResponder = flutterViewController.registrar(forPlugin: "RdpTexturePlugin").view
    title = "Rungic Link"
    isReleasedWhenClosed = false
    delegate = self
    native = RungicLinkNative(messenger: flutterViewController.engine.binaryMessenger, window: self)
    android = AndroidScreenNative(messenger: flutterViewController.engine.binaryMessenger, dropView: drop)
    super.awakeFromNib()
  }

  // While Android's picture holds the keyboard, ⌘C, ⌘V, ⌘M… are its keys, not the menu bar's
  // (docs/124 §7.2): the window hands them to Flutter before the menus see them.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if android?.captures(event) == true, let responder = firstResponder {
      responder.keyDown(with: event)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  // The close button hides the window; the app stays in the menu bar.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    native?.hideWindow()
    return false
  }
}
