import Cocoa
import FlutterMacOS
import remote_surface_kit

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private(set) var native: RungicLinkNative?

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
    flutterViewController.view.frame = container.view.bounds
    flutterViewController.view.autoresizingMask = [.width, .height]
    container.view.addSubview(flutterViewController.view)
    contentViewController = container
    setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    initialFirstResponder = flutterViewController.registrar(forPlugin: "RdpTexturePlugin").view
    title = "Rungic Link"
    isReleasedWhenClosed = false
    delegate = self
    native = RungicLinkNative(messenger: flutterViewController.engine.binaryMessenger, window: self)
    super.awakeFromNib()
  }

  // The close button hides the window; the app stays in the menu bar.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    native?.hideWindow()
    return false
  }
}
