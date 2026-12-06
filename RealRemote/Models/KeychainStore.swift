import Foundation
import Security

/// Lightweight Keychain wrapper scoped to `RealRemote`, supporting both Codable records and raw strings.
nonisolated struct KeychainItem<Value: Codable & Sendable>: Sendable {
  let service: String
  let account: String

  init(service: String, account: String = "default") {
    self.service = service
    self.account = account
  }

  func load() -> Value? {
    var result: CFTypeRef?
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(Value.self, from: data)
  }

  func save(_ value: Value) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    let base: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let update: [CFString: Any] = [kSecValueData: data]
    let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var add = base
      add[kSecValueData] = data
      add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(add as CFDictionary, nil)
    }
  }

  func delete() {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    SecItemDelete(query as CFDictionary)
  }
}

/// Manages per-Mac login passwords stored locally in Keychain for automatic unlock / re-authentication.
enum PasswordVault {
  private static var prefix: String {
    (Bundle.main.bundleIdentifier ?? "com.realremote.app") + ".macpassword"
  }

  static func load(forHostKey key: String) -> String? {
    KeychainItem<String>(service: prefix, account: key).load()
  }

  static func save(_ password: String, forHostKey key: String) {
    KeychainItem<String>(service: prefix, account: key).save(password)
  }

  static func delete(forHostKey key: String) {
    KeychainItem<String>(service: prefix, account: key).delete()
  }
}
