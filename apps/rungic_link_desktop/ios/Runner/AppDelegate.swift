import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  /// Started here, not by the scene: a VoIP push launches the app in the background without a
  /// scene, and Flutter must still run to connect to the phone (docs/125 §5). SceneDelegate shows
  /// this engine once there is a window.
  let engine = FlutterEngine(name: "rungic_link")
  private(set) var native: RungicLinkNative?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    engine.run()
    GeneratedPluginRegistrant.register(with: engine)
    // PushKit wants its registry made at launch: a VoIP push that launched the app is delivered to it.
    native = RungicLinkNative(messenger: engine.binaryMessenger)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(_ application: UIApplication,
                            didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    native?.push.alertTokenArrived(deviceToken)
  }

  override func application(_ application: UIApplication,
                            didFailToRegisterForRemoteNotificationsWithError error: Error) {
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
    NSLog("Rungic Link: no APNs token: %@", "\(error)")
  }
}
