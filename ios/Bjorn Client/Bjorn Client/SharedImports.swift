#if os(iOS)
import Foundation
import Security

struct SharedImport: Codable, Identifiable {
    var id = UUID().uuidString.lowercased()
    let url: String
    var createdAt = Date()
    var serverID: String?
    var media_kind: String?
    var max_height: Int?
}

enum SharedImports {
    static func server(_ value: String? = nil) throws -> String? {
        var key = query
        key[kSecAttrService as String] = "Bjorn.ShareServer"
        key[kSecAttrAccount as String] = "server"
        if let value {
            let data = Data(value.utf8)
            var status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecItemNotFound {
                key[kSecValueData as String] = data
                key[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                status = SecItemAdd(key as CFDictionary, nil)
            }
            try check(status)
            return value
        }
        key[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(key as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func supports(_ url: URL) -> Bool {
        if url.scheme == "magnet" { return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "xt" && $0.value?.hasPrefix("urn:btih:") == true } == true }
        guard ["http", "https"].contains(url.scheme ?? "") else { return false }
        if url.pathExtension.lowercased() == "torrent" { return true }
        return url.scheme == "https" && ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"].contains(url.host?.lowercased() ?? "")
    }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Bjorn.SharedImports",
         kSecAttrAccessGroup as String: "5CPG4K9HB5.com.andisodantas.Bjorn-Client"]
    }
    static func save(_ item: SharedImport) throws {
        var key = query
        key[kSecAttrAccount as String] = item.id
        let data = try JSONEncoder().encode(item)
        var status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            key[kSecValueData as String] = data
            key[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(key as CFDictionary, nil)
        }
        try check(status)
    }
    static func pending() throws -> [SharedImport] {
        var key = query
        key[kSecReturnData as String] = true
        key[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(key as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        return try (result as? [Data] ?? []).map { try JSONDecoder().decode(SharedImport.self, from: $0) }.sorted { $0.createdAt < $1.createdAt }
    }
    static func remove(_ item: SharedImport) throws {
        var key = query
        key[kSecAttrAccount as String] = item.id
        let status = SecItemDelete(key as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
#endif
