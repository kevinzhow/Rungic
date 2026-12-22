import CryptoKit
import Foundation
import Security

/// What the phone gateway seals into a push (docs/125 §6), and the key that opens it.
///
/// The app makes one 32-byte key for its identity and hands it to the gateway in `push.register`
/// over the paired TLS link; the relay and Apple only ever carry the sealed bytes. The key lives in
/// the keychain group the app shares with its notification service (`<team>.com.kevinzhow.rungiclink.shared`),
/// readable after the first unlock so a text that arrives while the iPhone is locked still opens.
/// Sealed is AES-256-GCM in CryptoKit's combined form (nonce ‖ ciphertext ‖ tag) in base64, the
/// associated data this app's identity id: what push.py's `seal` writes.
struct PushSecret: Codable, Equatable {
  /// This app's identity id (docs/123 §1), the gateway's name for this iPhone.
  let device: String
  let key: Data
}

/// A text, as sealed in an alert push (push.py `sms_plaintext`).
struct SealedText: Decodable {
  let from: String
  let name: String?
  let text: String
  let at: Int64?
}

/// A ringing call, as sealed in a VoIP push (push.py `call_plaintext`).
struct SealedCall: Decodable {
  let number: String
}

enum PushSeal {
  private static let service = "com.kevinzhow.rungiclink.push"
  private static let account = "seal"

  /// The shared keychain group with the team prefix the build wrote into Info.plist.
  static var accessGroup: String? {
    guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
          !prefix.isEmpty, !prefix.hasPrefix("$(") else { return nil }
    return prefix + "com.kevinzhow.rungiclink.shared"
  }

  private static func query() -> [CFString: Any] {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    if let group = accessGroup { query[kSecAttrAccessGroup] = group }
    return query
  }

  static func load() -> PushSecret? {
    var query = query()
    query[kSecReturnData] = true
    query[kSecMatchLimit] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
    return try? PropertyListDecoder().decode(PushSecret.self, from: data)
  }

  static func save(_ secret: PushSecret) throws {
    SecItemDelete(query() as CFDictionary)
    var item = query()
    item[kSecValueData] = try PropertyListEncoder().encode(secret)
    item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }

  /// This identity's key: the stored one, or a new one stored now.
  static func secret(for device: String) throws -> PushSecret {
    if let stored = load(), stored.device == device, stored.key.count == 32 { return stored }
    let secret = PushSecret(device: device, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    try save(secret)
    return secret
  }

  static func open<T: Decodable>(_ type: T.Type, _ sealed: String, with secret: PushSecret) throws -> T {
    guard let combined = Data(base64Encoded: sealed) else { throw CocoaError(.coderReadCorrupt) }
    let box = try AES.GCM.SealedBox(combined: combined)
    let plain = try AES.GCM.open(box, using: SymmetricKey(data: secret.key), authenticating: Data(secret.device.utf8))
    return try JSONDecoder().decode(T.self, from: plain)
  }
}
