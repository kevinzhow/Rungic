import UserNotifications

/// Opens a text push (docs/125 §6): the relay sends “Rungic Link / 新短信” with the sender and the
/// text sealed in `rl.sealed`; with the key the app shares in the keychain (PushSeal) the
/// notification shows who wrote and what, so a verification code can be read on the lock screen.
/// Whatever cannot be opened (no key yet, another key, damaged) stays “新短信”.
final class NotificationService: UNNotificationServiceExtension {
  override func didReceive(_ request: UNNotificationRequest,
                           withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
      contentHandler(request.content)
      return
    }
    if let rl = content.userInfo["rl"] as? [String: Any], rl["kind"] as? String == "sms",
       let sealed = rl["sealed"] as? String, let secret = PushSeal.load(),
       let text = try? PushSeal.open(SealedText.self, sealed, with: secret) {
      if let name = text.name, !name.isEmpty {
        content.title = name
        content.subtitle = text.from
      } else {
        content.title = text.from.isEmpty ? "新短信" : text.from
      }
      content.body = text.text
    }
    contentHandler(content)
  }
}
