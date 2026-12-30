import MainfoKit
import Security
import XCTest

@testable import Mainfo

final class KeychainTests: XCTestCase {
    private let store = KeychainTokenStore(
        service: "mainfo.test", revocationService: "mainfo.test.revoke")
    private let keys = KeychainNoticeKeys(service: "mainfo.test.notice")
    private let shared = KeychainSharedServers(service: "mainfo.test.servers")
    private let server = UUID()

    override func tearDown() {
        SecItemDelete(
            [kSecClass: kSecClassGenericPassword, kSecAttrService: "mainfo.test.servers"] as CFDictionary)
        store.remove(for: server)
        keys.remove(for: server)
        for left in store.revocations() { store.forget(left.id) }
    }

    func testRevocationsAreKeptApartFromTheTokens() throws {
        XCTAssertEqual(store.revocations().count, 0)
        try store.set("in use", for: server)
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let two = ["one", "two"].map {
            Revocation(
                id: UUID(), server: server, token: $0,
                address: URL(string: "https://a.example/mc")!, since: since)
        }
        for revocation in two { try store.keep(revocation) }
        let kept = store.revocations().sorted { $0.token < $1.token }
        XCTAssertEqual(kept.map(\.id), two.map(\.id))
        XCTAssertEqual(kept.map(\.token), ["one", "two"])
        XCTAssertEqual(kept.map(\.address.absoluteString), Array(repeating: "https://a.example/mc", count: 2))
        XCTAssertEqual(kept.map(\.since), [since, since])
        store.forget(two[0].id)
        XCTAssertEqual(store.revocations().map(\.token), ["two"])
        XCTAssertEqual(store.token(for: server), "in use")
        store.remove(for: server)
        XCTAssertEqual(store.revocations().map(\.token), ["two"])
    }

    func testARevocationDoesNotPrintItsToken() {
        let revocation = Revocation(
            id: UUID(), server: server, token: "secret-one", address: Fixtures.base, since: Date())
        var dumped = ""
        dump(revocation, to: &dumped)
        for text in ["\(revocation)", String(reflecting: revocation), dumped] {
            XCTAssertFalse(text.contains("secret-one"))
        }
    }

    func testATokenIsStoredReplacedAndRemoved() throws {
        XCTAssertNil(store.token(for: server))
        try store.set("one", for: server)
        try store.set("two", for: server)
        XCTAssertEqual(store.token(for: server), "two")
        store.remove(for: server)
        XCTAssertNil(store.token(for: server))
    }

    func testATokenStaysOnThisDevice() throws {
        try store.set("one", for: server)
        try store.set("again", for: server)
        try store.keep(
            Revocation(id: server, server: server, token: "two", address: Fixtures.base, since: Date()))
        for service in ["mainfo.test", "mainfo.test.revoke"] {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                kSecAttrAccount: server.uuidString, kSecReturnAttributes: true,
            ]
            var result: CFTypeRef?
            XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
            let attributes = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(
                attributes[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        }
    }

    private func attributes(_ service: String) throws -> [String: Any] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: server.uuidString, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        return try XCTUnwrap(result as? [String: Any])
    }

    func testAKeyOfNotificationsIsStoredFoundAndRemoved() throws {
        let other = UUID()
        defer { keys.remove(for: other) }
        let (one, two) = (NoticeKey.make(), NoticeKey.make())
        XCTAssertNil(keys.key(for: server))
        XCTAssertNil(keys.find(one.id))
        try keys.set(NoticeKey.make(), for: server)
        try keys.set(one, for: server)
        try keys.set(two, for: other)
        XCTAssertEqual(keys.key(for: server), one)
        XCTAssertEqual(keys.find(one.id)?.server, server)
        XCTAssertEqual(keys.find(two.id)?.server, other)
        XCTAssertEqual(keys.find(two.id)?.key, two)
        keys.remove(for: server)
        XCTAssertNil(keys.key(for: server))
        XCTAssertNil(keys.find(one.id))
        XCTAssertEqual(keys.key(for: other), two)
    }

    private func servers(token: String) -> SharedServers {
        SharedServers(
            servers: [
                SharedServers.Server(
                    id: server, name: "S", address: Fixtures.base, player: Fixtures.alex, token: token)
            ], selected: server, language: "zh-Hant")
    }

    func testTheServersForAWidgetAreWrittenAndReplaced() throws {
        XCTAssertNil(try shared.read())
        try shared.write(servers(token: "one"))
        try shared.write(servers(token: "two"))
        XCTAssertEqual(try shared.read(), servers(token: "two"))
        try shared.write(SharedServers())
        XCTAssertEqual(try shared.read(), SharedServers())
    }

    /// What an older or a newer version wrote is replaced when the app comes to the front.
    func testServersForAWidgetThatMakeNoSenseCountAsNone() throws {
        try shared.write(servers(token: "one"))
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "mainfo.test.servers",
        ]
        let status = SecItemUpdate(
            item as CFDictionary, [kSecValueData: Data("?".utf8)] as CFDictionary)
        XCTAssertEqual(status, errSecSuccess)
        XCTAssertNil(try shared.read())
    }

    /// The widget is only in the group of its copy, and the notification extension not in that one.
    func testOnlyAWidgetIsGivenTheTokens() throws {
        try store.set("token-of-the-app", for: server)
        try keys.set(NoticeKey.make(), for: server)
        try shared.write(servers(token: "token-of-the-app"))

        let own = try XCTUnwrap(attributes("mainfo.test")["agrp"] as? String)
        XCTAssertTrue(own.hasSuffix(".app.ccysoft.mainfo"), own)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "mainfo.test.servers",
            kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        let copy = try XCTUnwrap(result as? [String: Any])
        let group = try XCTUnwrap(copy["agrp"] as? String)
        XCTAssertTrue(group.hasSuffix(".app.ccysoft.mainfo.servers"), group)
        // Widgets are updated while the phone is locked too, but not on another device.
        XCTAssertEqual(
            copy[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)

        // All that the notification extension can read.
        let notices: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecMatchLimit: kSecMatchLimitAll,
            kSecAttrAccessGroup: try KeychainGroup.prefix() + KeychainNoticeKeys.group,
            kSecReturnData: true,
        ]
        XCTAssertEqual(SecItemCopyMatching(notices as CFDictionary, &result), errSecSuccess)
        let readable = try XCTUnwrap(result as? [Data])
        XCTAssertFalse(readable.isEmpty)
        for data in readable {
            XCTAssertNil(data.range(of: Data("token-of-the-app".utf8)))
        }
    }

    /// The extension is only in the shared group, so it can open notifications and nothing else.
    func testOnlyTheKeysOfNotificationsAreShared() throws {
        try store.set("one", for: server)
        try store.keep(
            Revocation(id: server, server: server, token: "two", address: Fixtures.base, since: Date()))
        try keys.set(NoticeKey.make(), for: server)
        for service in ["mainfo.test", "mainfo.test.revoke"] {
            let group = try XCTUnwrap(attributes(service)["agrp"] as? String)
            XCTAssertTrue(group.hasSuffix(".app.ccysoft.mainfo"), group)
        }
        let shared = try attributes("mainfo.test.notice")
        let group = try XCTUnwrap(shared["agrp"] as? String)
        XCTAssertTrue(group.hasSuffix(".app.ccysoft.mainfo.shared"), group)
        // A notification can come while the phone is locked, but not on another device.
        XCTAssertEqual(
            shared[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }
}
