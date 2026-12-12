import Foundation
import Security

enum Keychain {
    static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "LunaStore",
         kSecAttrAccount as String: "paired-companion"]
    }

    static func load() throws -> Pairing {
        var request = query()
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        guard status == errSecSuccess, let bytes = item as? Data else {
            throw StoreError.invalid(String(localized: "Pair a computer in Settings."))
        }
        return try Pairing(String(decoding: bytes, as: UTF8.self))
    }

    static func save(_ code: String) throws {
        _ = try Pairing(code)
        let fields: [String: Any] = [kSecValueData as String: Data(code.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query() as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query().merging(fields) { $1 } as CFDictionary, nil)
        }
        try check(status == errSecSuccess, "Keychain \(status)")
    }

    static func clear() throws {
        let status = SecItemDelete(query() as CFDictionary)
        try check(status == errSecSuccess || status == errSecItemNotFound, "Keychain \(status)")
    }
}
