// localStorage for the iOS app. Settings live in UserDefaults; the CoreScope device token
// (account.js TOKEN_KEY) and the MQTT broker password live in the Keychain instead, because it is a credential: the
// Keychain encrypts it, keeps it out of device backups (ThisDeviceOnly) and keeps it out
// of the app container a sysdiagnose would copy. Readable after first unlock, so a
// locked phone in a pocket can still upload.
import HexHoundKit
import Foundation
import Security

@MainActor
final class AppStore: KeyValueStore {
    static let keychainKeys: Set<String> = ["hexhound.cs-token", "hexhound.mqttPassword"]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func getItem(_ key: String) -> String? {
        Self.keychainKeys.contains(key) ? Keychain.read(key) : defaults.string(forKey: key)
    }

    func setItem(_ key: String, _ value: String) {
        if Self.keychainKeys.contains(key) { Keychain.write(key, value) } else { defaults.set(value, forKey: key) }
    }

    func removeItem(_ key: String) {
        if Self.keychainKeys.contains(key) { Keychain.delete(key) } else { defaults.removeObject(forKey: key) }
    }

    func bool(_ key: String) -> Bool { getItem(key) == "1" }
    func setBool(_ key: String, _ v: Bool) { setItem(key, v ? "1" : "0") }
}

enum Keychain {
    private static let service = "eu.on8ar.hexhound"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    static func read(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func write(_ key: String, _ value: String) {
        let data = Data(value.utf8)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query(key) as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var q = query(key)
            q.merge(attrs) { $1 }
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func delete(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
