import Foundation
import MainfoKit
#if canImport(Security)
import Security
#endif

// Compiled into the notification extension too, which only reads.

/// The keys notifications are sealed with, one for each server that sends through Apple.
protocol NoticeKeyStore: Sendable {
    func key(for server: UUID) -> NoticeKey?
    func set(_ key: NoticeKey, for server: UUID) throws
    func remove(for server: UUID)
    /// The key with this name, and whose it is.
    func find(_ name: String) -> (server: UUID, key: NoticeKey)?
}

#if canImport(Security)
struct KeychainError: Error {
    let status: OSStatus
}

/// In a group of the Keychain that the extension shares. Nothing else may go there.
struct KeychainNoticeKeys: NoticeKeyStore {
    static let group = "app.ccysoft.mainfo.shared"
    var service = "app.ccysoft.mainfo.notice-key"

    // Asked for without a group, the system looks in all this process may read.

    func key(for server: UUID) -> NoticeKey? {
        var query = item(server)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return (result as? Data).flatMap(NoticeKey.init(bytes:))
    }

    func find(_ name: String) -> (server: UUID, key: NoticeKey)? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true, kSecReturnData: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        for found in result as? [[String: Any]] ?? [] {
            if let key = (found[kSecValueData as String] as? Data).flatMap(NoticeKey.init(bytes:)),
                key.id == name,
                let server = (found[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:))
            {
                return (server, key)
            }
        }
        return nil
    }

    func set(_ key: NoticeKey, for server: UUID) throws {
        let new = [kSecValueData: key.bytes] as CFDictionary
        var status = SecItemUpdate(item(server) as CFDictionary, new)
        if status == errSecItemNotFound {
            var attributes = item(server)
            attributes[kSecValueData] = key.bytes
            attributes[kSecAttrAccessGroup] = try Self.prefix() + Self.group
            // Notifications come while the phone is locked too.
            attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func remove(for server: UUID) {
        SecItemDelete(item(server) as CFDictionary)
    }

    private func item(_ server: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: server.uuidString,
        ]
    }

    /// What signing puts before the name of a group, with its dot. It differs between the
    /// simulator and a phone, and only an item of the app's own group tells.
    private static func prefix() throws -> String {
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "app.ccysoft.mainfo.prefix",
            kSecAttrAccount: "prefix",
        ]
        var attributes = probe
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecValueData] = Data()
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else {
            throw KeychainError(status: added)
        }
        var query = probe
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
            let group = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String,
            let dot = group.firstIndex(of: ".")
        else { throw KeychainError(status: status == errSecSuccess ? errSecInternalError : status) }
        return String(group[...dot])
    }
}
#endif

/// For tests, `-sample` and `-notice`.
final class MemoryNoticeKeys: NoticeKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [UUID: NoticeKey] = [:]

    func key(for server: UUID) -> NoticeKey? { lock.withLock { keys[server] } }
    func set(_ key: NoticeKey, for server: UUID) { lock.withLock { keys[server] = key } }
    func remove(for server: UUID) { lock.withLock { keys[server] = nil } }
    func find(_ name: String) -> (server: UUID, key: NoticeKey)? {
        lock.withLock { keys.first { $0.value.id == name }.map { ($0.key, $0.value) } }
    }
}
