import Foundation
import Security

enum PairingVault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MuseLink") + ".gadget.v1",
            kSecAttrAccount as String: "local",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load() -> MusePairingRecord? {
        var params = query
        params[kSecReturnData as String] = true
        params[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(params as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return MusePairingRecord.validated(data)
    }

    static func store(_ record: MusePairingRecord) -> Bool {
        guard let original = try? JSONEncoder().encode(record),
              let clean = MusePairingRecord.validated(original),
              let data = try? JSONEncoder().encode(clean) else { return false }
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        // Do not erase a valid record if writing the replacement fails.
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    static func forget() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
