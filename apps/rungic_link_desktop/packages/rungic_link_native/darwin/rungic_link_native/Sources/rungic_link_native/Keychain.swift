import Foundation
import Security

/// This device's identity as one generic-password item in the keychain: local to this device and
/// never synchronised (docs/123 §1). On a Mac the login keychain; on an iPhone the app's keychain,
/// readable once the phone has been unlocked after a restart and never moved to another device by
/// a backup.
public enum Keychain {
  private static let service = "com.rungic.link"

  private static func query(_ key: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
  }

  public static func read(_ key: String) -> String? {
    var query = query(key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  public static func write(_ key: String, _ value: String) -> OSStatus {
    SecItemDelete(query(key) as CFDictionary)
    var item = query(key)
    item[kSecValueData as String] = Data(value.utf8)
    item[kSecAttrSynchronizable as String] = false
    item[kSecAttrLabel as String] = "Rungic Link identity"
    #if os(iOS)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    #endif
    return SecItemAdd(item as CFDictionary, nil)
  }

  public static func message(_ status: OSStatus) -> String? {
    SecCopyErrorMessageString(status, nil) as String?
  }
}
