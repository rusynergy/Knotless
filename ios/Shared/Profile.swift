import Foundation
import Security

struct Profile: Codable {
    let link: String
    let rules: String
    let host: String
    let configuration: String

    static let dnsAddress = "172.31.255.2"
    static let mtu = 1500

    static func load() throws -> Profile? {
        var query = try keychainQuery()
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { throw VPNError("Не удалось прочитать профиль VPN.") }
        return try JSONDecoder().decode(Profile.self, from: data)
    }

    func save() throws {
        var query = try Self.keychainQuery()
        let data = try JSONEncoder().encode(self)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try Self.check(SecItemAdd(query as CFDictionary, nil))
        } else {
            try Self.check(status)
        }
    }

    private static func keychainQuery() throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "KnotlessKeychainGroup") as? String,
              !group.isEmpty, !group.contains("$(") else {
            throw VPNError("Не настроена подпись хранилища VPN.")
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "Knotless VPN",
            kSecAttrAccount as String: "active-profile"
        ]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw VPNError("Ошибка хранилища VPN (\(status)).")
        }
    }
}

struct VPNError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}
