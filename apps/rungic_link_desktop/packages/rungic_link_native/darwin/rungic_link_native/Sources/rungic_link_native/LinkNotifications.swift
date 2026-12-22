import Foundation
import UserNotifications

/// The system notifications for new SMS and incoming calls (docs/123 电脑端): an SMS offers 回复
/// with a text field, a call 接听 and 挂断. Shown while the app is in front too. A press reaches
/// [onAction] as the `notificationAction` arguments Flutter expects (id, action, info, text).
public final class LinkNotifications: NSObject, UNUserNotificationCenterDelegate {
  /// Called on the main queue with the `notificationAction` arguments.
  public var onAction: (([String: Any]) -> Void)?

  public override init() {
    super.init()
  }

  /// Becomes the notification centre's delegate, registers the categories and asks for permission.
  public func setUp() {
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

  public func notify(id: String, kind: String, title: String, body: String, info: [String: String]) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = kind
    content.userInfo = info
    content.sound = kind == "call" ? .defaultCritical : .default
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  public func withdraw(_ id: String) {
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
  }

  public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                     withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                     withCompletionHandler completionHandler: @escaping () -> Void) {
    var args: [String: Any] = [
      "id": response.notification.request.identifier,
      "action": response.actionIdentifier,
      "info": response.notification.request.content.userInfo,
    ]
    if let input = response as? UNTextInputNotificationResponse { args["text"] = input.userText }
    DispatchQueue.main.async { self.onAction?(args) }
    completionHandler()
  }

  /// Whether [args] (a `notificationAction`) should bring the window to the front.
  public static func opens(_ args: [String: Any]) -> Bool {
    let action = args["action"] as? String
    return action == UNNotificationDefaultActionIdentifier || action == "answer"
  }
}
