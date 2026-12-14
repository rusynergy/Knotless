import Foundation
import Security

struct TunnelTraffic: Codable {
    let downloaded: Int
    let uploaded: Int
}

struct Profile: Codable {
    let link: String
    let rules: String
    let host: String
    let configuration: String

    static let dnsAddress = "172.31.255.2"
    static let mtu = 1500

    static func load() throws -> Profile? {
        try read(Profile.self, account: "active-profile")
    }

    static func read<Value: Decodable>(_ type: Value.Type, account: String) throws -> Value? {
        var query = try keychainQuery(account: account)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { throw VPNError("Не удалось прочитать профиль VPN.") }
        return try JSONDecoder().decode(type, from: data)
    }

    func save() throws {
        try Self.write(self, account: "active-profile")
    }

    static func removeActiveProfile() throws {
        let query = try keychainQuery(account: "active-profile")
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    static func write<Value: Encodable>(_ value: Value, account: String) throws {
        var query = try keychainQuery(account: account)
        let data = try JSONEncoder().encode(value)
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

    private static func keychainQuery(account: String) throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "KnotlessKeychainGroup") as? String,
              !group.isEmpty, !group.contains("$(") else {
            throw VPNError("Не настроена подпись хранилища VPN.")
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "Knotless VPN",
            kSecAttrAccount as String: account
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
