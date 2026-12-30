import Foundation
import MainfoKit
#if canImport(Security)
import Security
#endif

// Compiled into the widget too, which only reads.

/// What a widget may know of this app: the servers with their tokens, and which one is on screen.
/// The printed and reflected forms leave out the secrets.
struct SharedServers: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    struct Server: Codable, Equatable, Sendable, CustomStringConvertible,
        CustomDebugStringConvertible, CustomReflectable
    {
        /// `server.id`.
        var id: UUID
        var name: String
        var address: URL
        var player: Player
        /// `nil` if this phone has none any more and has to be paired again.
        var token: String?

        var description: String { "Server(\(id))" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: ["id": id]) }
    }

    var servers: [Server] = []
    /// The one the app shows.
    var selected: UUID?
    /// The one the app is shown in, `zh-Hant` or `en`. The system may give a widget another.
    var language = "en"
    /// Where Apple reaches the widgets of this phone, in hex.
    var widgetToken: String?
    /// What Apple knows this app by. `nil` in a build that no server can reach through Apple.
    var topic: AppleTopic?

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    var description: String { "SharedServers(\(servers))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["servers": servers]) }
}

protocol SharedServersStore: Sendable {
    /// `nil` if there is nothing. Throws while it cannot be read, as before the first unlock after
    /// a restart, which must not look like having no server.
    func read() throws -> SharedServers?
    func write(_ shared: SharedServers) throws
}

#if canImport(Security)
/// One item with all of it, so that it changes at once or not at all. It is in a group of the
/// Keychain that only the app and the widget are in. Nothing else may go there.
struct KeychainSharedServers: SharedServersStore {
    static let group = "app.ccysoft.mainfo.servers"
    var service = "app.ccysoft.mainfo.servers"

    func read() throws -> SharedServers? {
        var query = item
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return (result as? Data).flatMap { try? JSONDecoder().decode(SharedServers.self, from: $0) }
    }

    func write(_ shared: SharedServers) throws {
        let new = [kSecValueData: try JSONEncoder().encode(shared)]
        var status = SecItemUpdate(item as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = item.merging(new) { $1 }
            attributes[kSecAttrAccessGroup] = try KeychainGroup.prefix() + Self.group
            // Widgets are updated while the phone is locked too, but not on another device.
            attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: "servers",
        ]
    }
}
#endif

/// For tests.
final class MemorySharedServers: SharedServersStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: SharedServers?
    private var count = 0

    var kept: SharedServers? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    var writes: Int { lock.withLock { count } }

    func read() -> SharedServers? { kept }
    func write(_ shared: SharedServers) {
        lock.withLock {
            value = shared
            count += 1
        }
    }
}
