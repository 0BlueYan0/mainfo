import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

/// What a widget is given of the servers in the app.
@MainActor
final class SharedServersTests: XCTestCase {
    private let server = FakeServer()
    private let tokens = MemoryTokenStore()
    private let shared = MemorySharedServers()
    private var folder: URL!
    private var reloads = 0
    private var id: UUID { UUID(uuidString: Fixtures.serverID)! }
    private let other = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private var list: URL { folder.appending(path: "servers.json") }

    override func setUp() async throws {
        folder = temporaryFolder()
        server.reply("DELETE", "device", 204)
    }

    private func store(language: String = "en", share: (any SharedServersStore)? = nil) -> ServerStore {
        let store = ServerStore(
            directory: folder, tokens: tokens, shared: share ?? shared, language: language,
            makeTransport: server.transport)
        store.reloadWidgets = { [weak self] in self?.reloads += 1 }
        return store
    }

    private func pair(
        _ store: ServerStore, token: String, player: Player = Fixtures.alex, name: String = "Example Server",
        server id: String = Fixtures.serverID, base: URL = Fixtures.base
    ) async throws {
        server.reply(
            "POST", "pair", 200, Fixtures.pairResponse(token: token, player: player, name: name, server: id))
        try await store.pair(base: base, code: "ABCD2345", deviceName: "Test phone")
    }

    /// Two servers of an earlier run, the second one selected.
    private func saveTwo() throws {
        let servers = [(id, "One"), (other, "Two")].map {
            SavedServer(id: $0.0, name: $0.1, address: Fixtures.base, player: Fixtures.alex)
        }
        try JSONEncoder().encode(ServerStore.Saved(servers: servers, selected: other)).write(to: list)
        tokens.set("one", for: id)
        tokens.set("two", for: other)
    }

    private func open(_ store: ServerStore) {
        store.setActive(true)
        addTeardownBlock { @MainActor in store.setActive(false) }
    }

    // MARK: What it holds

    func testAPairedServerIsShared() async throws {
        try await pair(store(language: "zh-Hant"), token: "secret-one")
        XCTAssertEqual(
            shared.kept,
            SharedServers(
                servers: [
                    SharedServers.Server(
                        id: id, name: "Example Server", address: Fixtures.base, player: Fixtures.alex,
                        token: "secret-one")
                ], selected: id, language: "zh-Hant"))
        XCTAssertEqual(reloads, 1)
    }

    func testTheSelectedServerIsShared() async throws {
        let store = store()
        try await pair(store, token: "one")
        try await pair(store, token: "two", server: other.uuidString)
        XCTAssertEqual(shared.kept?.servers.map(\.id), [id, other])
        XCTAssertEqual(shared.kept?.selected, other)
        store.select(id)
        XCTAssertEqual(shared.kept?.selected, id)
        XCTAssertEqual(reloads, 3)
    }

    func testANewNameIsShared() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.reply("GET", "status", 200, Fixtures.status([]))
        server.reply("GET", "events", 200, Fixtures.page([]))
        open(store)
        await waitFor("the name") { store.servers.first?.name == "S" }
        XCTAssertEqual(shared.kept?.servers.map(\.name), ["S"])
    }

    func testPairingAgainAsAnotherPlayerReplacesTheTokenAndThePlayer() async throws {
        let store = store()
        try await pair(store, token: "one")
        try await pair(store, token: "two", player: Fixtures.sam)
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["two"])
        XCTAssertEqual(shared.kept?.servers.map(\.player), [Fixtures.sam])
    }

    func testARemovedServerIsNoLongerShared() async throws {
        try saveTwo()
        let store = store()
        open(store)
        await store.remove(other)
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one"])
        XCTAssertEqual(shared.kept?.selected, id)
        await store.remove(id)
        XCTAssertEqual(shared.kept, SharedServers(language: "en"))
    }

    /// The server may take long to answer, or be gone.
    func testARemovedServerIsNoLongerSharedBeforeTheServerAnswers() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.hold("DELETE")
        let removing = Task { await store.remove(id) }
        await waitFor("the request") { server.requests("DELETE", "device").count == 1 }
        XCTAssertEqual(shared.kept?.servers, [])
        server.release()
        await removing.value
    }

    /// The screen of the app asks for pairing then, and so should a widget.
    func testAServerWithoutItsTokenIsSharedWithoutOne() throws {
        try saveTwo()
        tokens.remove(for: id)
        open(store())
        XCTAssertEqual(shared.kept?.servers.map(\.token), [nil, "two"])
    }

    // MARK: When it is written

    func testComingToTheFrontPutsRightWhatIsShared() throws {
        try saveTwo()
        // A version from before there were widgets.
        open(store(language: "zh-Hant"))
        XCTAssertEqual(shared.kept?.servers.map(\.name), ["One", "Two"])
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one", "two"])
        XCTAssertEqual(shared.kept?.selected, other)
        XCTAssertEqual(shared.kept?.language, "zh-Hant")
    }

    func testAnotherLanguageIsShared() throws {
        try saveTwo()
        open(store(language: "zh-Hant"))
        open(store(language: "en"))
        XCTAssertEqual(shared.kept?.language, "en")
    }

    func testNothingIsWrittenTwice() throws {
        try saveTwo()
        let store = store()
        open(store)
        store.setActive(false)
        store.setActive(true)
        XCTAssertEqual(shared.writes, 1)
    }

    /// The system starts the app without a screen for the answer to a notification.
    func testNothingIsWrittenWithoutAScreen() throws {
        try saveTwo()
        let store = store()
        store.setActive(false)
        XCTAssertNil(shared.kept)
        XCTAssertEqual(reloads, 0)
    }

    func testWidgetsAreReloadedWhenTheAppComesAndGoes() throws {
        try saveTwo()
        shared.kept = SharedServers()
        let store = store()
        open(store)
        XCTAssertEqual(reloads, 1)
        // Pulling down the notifications comes back without having left.
        store.setActive(true)
        XCTAssertEqual(reloads, 1)
        store.setActive(false)
        XCTAssertEqual(reloads, 2)
        store.setActive(true)
        XCTAssertEqual(reloads, 3)
    }

    /// As when an earlier write failed.
    func testWidgetsAreReloadedForWhatIsPutRightInFront() throws {
        try saveTwo()
        let store = store()
        open(store)
        shared.kept = nil
        store.setActive(true)
        XCTAssertEqual(shared.kept?.servers.count, 2)
        XCTAssertEqual(reloads, 2)
    }

    func testWithoutAPlaceToShareNothingElseChanges() async throws {
        let store = store(share: ClosedSharedServers())
        open(store)
        try await pair(store, token: "one")
        XCTAssertEqual(store.servers.map(\.id), [id])
        await store.remove(id)
        XCTAssertEqual(store.servers, [])
    }

    // MARK: A list that is not there

    /// The Keychain can outlive the app, and its servers would come back in a widget.
    func testAfterReinstallingTheServersOfBeforeAreGone() {
        shared.kept = old
        open(store())
        XCTAssertEqual(shared.kept, SharedServers(language: "en"))
    }

    func testABrokenListCountsAsNone() throws {
        shared.kept = old
        try Data("broken".utf8).write(to: list)
        open(store())
        XCTAssertEqual(shared.kept, SharedServers(language: "en"))
    }

    /// As before the first unlock after a restart, when the system starts the app in the background.
    func testAListThatCannotBeReadChangesNothing() throws {
        shared.kept = old
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: false)
        let store = store()
        open(store)
        XCTAssertEqual(store.servers, [])
        XCTAssertEqual(shared.kept, old)
        XCTAssertEqual(shared.writes, 0)
    }

    func testAListThatCannotBeReadIsReadAgainInFront() throws {
        shared.kept = old
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: false)
        let store = store()
        XCTAssertEqual(store.servers, [])
        try FileManager.default.removeItem(at: list)
        try saveTwo()
        open(store)
        XCTAssertEqual(store.servers.map(\.name), ["One", "Two"])
        XCTAssertEqual(store.selected?.id, other)
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one", "two"])
    }

    /// The list was locked when the app started, and is there now.
    private func storeOpenedLate() throws -> ServerStore {
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: false)
        let store = store()
        try FileManager.default.removeItem(at: list)
        try saveTwo()
        return store
    }

    func testPairingDoesNotForgetTheServersOfAListReadLate() async throws {
        let third = UUID()
        let store = try storeOpenedLate()
        try await pair(store, token: "three", server: third.uuidString)
        XCTAssertEqual(store.servers.map(\.id), [id, other, third])
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one", "two", "three"])
        let saved = try JSONDecoder().decode(ServerStore.Saved.self, from: Data(contentsOf: list))
        XCTAssertEqual(saved.servers.map(\.id), [id, other, third])
    }

    /// Which of the two the system tells the app first is not known.
    func testATapBeforeTheAppIsInFrontFindsTheServersOfAListReadLate() throws {
        let store = try storeOpenedLate()
        store.follow(.home(server: id))
        XCTAssertEqual(store.selected?.id, id)
        XCTAssertEqual(store.takeLink(for: id), .home)
    }

    func testAListReadLateEndsTheDemo() throws {
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: false)
        let store = store()
        store.enterDemo(language: "en")
        try FileManager.default.removeItem(at: list)
        try saveTwo()
        open(store)
        XCTAssertFalse(store.isDemo)
        XCTAssertEqual(store.selected?.id, other)
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one", "two"])
    }

    func testAServerPairedOverAListThatCannotBeReadIsShared() async throws {
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: false)
        try await pair(store(), token: "one")
        XCTAssertEqual(shared.kept?.servers.map(\.token), ["one"])
    }

    /// A list that was read is not read again over what changed since.
    func testAReadListIsNotReadAgain() throws {
        try saveTwo()
        let store = store()
        try JSONEncoder().encode(ServerStore.Saved(servers: [], selected: nil)).write(to: list)
        open(store)
        XCTAssertEqual(store.servers.map(\.name), ["One", "Two"])
    }

    // MARK: The demo

    func testTheDemoIsNotShared() {
        let store = store()
        store.enterDemo(language: "en")
        open(store)
        store.setActive(false)
        store.leaveDemo()
        XCTAssertNil(shared.kept)
        XCTAssertEqual(shared.writes, 0)
    }

    // MARK: The address of the widgets

    func testTheAddressOfTheWidgetsStaysUntilTheLastServerIsGone() async throws {
        try saveTwo()
        shared.kept = SharedServers(widgetToken: "0a1b")
        let store = store()
        open(store)
        XCTAssertEqual(shared.kept?.widgetToken, "0a1b")
        await store.remove(other)
        XCTAssertEqual(shared.kept?.widgetToken, "0a1b")
        await store.remove(id)
        XCTAssertNil(shared.kept?.widgetToken)
    }

    func testTheAppPassesOnWhereAppleReachesTheWidgets() async throws {
        try saveTwo()
        let store = store()
        var token: Data?
        store.readWidgetToken = { token }
        open(store)
        XCTAssertEqual(reloads, 1)
        // Not known yet, which is no reason to forget the one of before.
        shared.kept?.widgetToken = "0a1b"
        store.setActive(false)
        store.setActive(true)
        await Task.yield()
        XCTAssertEqual(shared.kept?.widgetToken, "0a1b")
        XCTAssertEqual(reloads, 3)

        token = Data([0x0C, 0xFF])
        store.setActive(false)
        store.setActive(true)
        await waitFor("the token") { shared.kept?.widgetToken == "0cff" }
        XCTAssertEqual(reloads, 6)
        XCTAssertEqual(shared.kept?.servers.count, 2)

        // The same one is nothing new.
        let writes = shared.writes
        store.setActive(false)
        store.setActive(true)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(shared.writes, writes)
        XCTAssertEqual(reloads, 8)
    }

    /// The first server can be paired long after the token was read.
    func testTheAddressOfTheWidgetsWaitsForTheFirstServer() async throws {
        let store = store()
        var reads = 0
        store.readWidgetToken = {
            reads += 1
            return Data([0x0C])
        }
        open(store)
        await waitFor("the token") { reads == 1 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(shared.kept?.widgetToken)
        try await pair(store, token: "one")
        XCTAssertEqual(shared.kept?.widgetToken, "0c")
        await store.remove(id)
        XCTAssertNil(shared.kept?.widgetToken)
    }

    func testTheWidgetsAreToldWhatAppleKnowsTheAppBy() async throws {
        let topic = AppleTopic(topic: "app.ccysoft.mainfo", environment: "production")
        let store = ServerStore(
            directory: folder, tokens: tokens, shared: shared, language: "en",
            registration: PushRegistration(topic: topic) {}, makeTransport: server.transport)
        try await pair(store, token: "one")
        XCTAssertEqual(shared.kept?.topic, topic)
        await store.remove(id)
        XCTAssertEqual(shared.kept, SharedServers(language: "en"))
    }

    // MARK: Written down

    private var old: SharedServers {
        SharedServers(
            servers: [
                SharedServers.Server(
                    id: other, name: "Old", address: Fixtures.base, player: Fixtures.sam, token: "secret-old")
            ], selected: other, language: "zh-Hant", widgetToken: "secret-address",
            topic: AppleTopic(topic: "app.ccysoft.mainfo", environment: "production"))
    }

    func testItSurvivesBeingWritten() throws {
        let data = try JSONEncoder().encode(old)
        XCTAssertEqual(try JSONDecoder().decode(SharedServers.self, from: data), old)
    }

    func testItDoesNotPrintItsSecrets() throws {
        var dumped = ""
        dump(old, to: &dumped)
        dump(old.servers, to: &dumped)
        let texts = [
            "\(old)", String(reflecting: old), "\(old.servers)", String(reflecting: old.servers[0]), dumped,
        ]
        for text in texts { XCTAssertFalse(text.contains("secret"), text) }
    }
}

/// The Keychain of an app that was signed without the group.
private struct ClosedSharedServers: SharedServersStore {
    func read() throws -> SharedServers? { throw KeychainError(status: -34018) }
    func write(_ shared: SharedServers) throws { throw KeychainError(status: -34018) }
}
