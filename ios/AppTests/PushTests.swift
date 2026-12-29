import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

/// How the servers that send through Apple learn the address of this phone.
@MainActor
final class PushTests: XCTestCase {
    private let first = UUID(uuidString: Fixtures.serverID)!
    private let second = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let third = UUID(uuidString: "99999999-2222-3333-4444-555555555555")!
    private let keys = MemoryNoticeKeys()
    private let tokens = MemoryTokenStore()
    private let server = FakeServer()
    private let old = Data(repeating: 1, count: 32)
    private let new = Data(repeating: 2, count: 32)
    private var asked = 0
    private var pauses = Pauses()
    private let permission = FakePermission(.allowed)

    private func registration() -> PushRegistration {
        let made = PushRegistration(
            topic: AppleTopic(topic: "app.ccysoft.mainfo", environment: "production"),
            register: { [weak self] in self?.asked += 1 })
        made.pause = { [pauses] in try await pauses.pause($0) }
        made.permission = permission
        return made
    }

    private func host(_ id: UUID) -> String {
        id == first ? "one.example" : id == second ? "two.example" : "three.example"
    }

    /// Saved servers at addresses of their own, the first on screen.
    private func store(
        _ registration: PushRegistration?, tokens other: (any TokenStore)? = nil
    ) throws -> ServerStore {
        let folder = temporaryFolder()
        let saved = [first, second, third].map {
            SavedServer(
                id: $0, name: "S", address: URL(string: "https://\(host($0))")!, player: Fixtures.alex)
        }
        for server in saved { tokens.set("t", for: server.id) }
        try JSONEncoder().encode(ServerStore.Saved(servers: saved, selected: first))
            .write(to: folder.appending(path: "servers.json"))
        let server = server
        return ServerStore(
            directory: folder, tokens: other ?? tokens, keys: keys, registration: registration,
            makeTransport: { server.transport($0) })
    }

    private func answer(
        _ id: UUID, method: String = "apns", state: String = "on", token: Data?, msg: Bool = true,
        environment: String? = "production"
    ) {
        let hash = token.map {
            #","tokenHash":"\#(AppleAddress(token: $0, key: NoticeKey.make()).tokenHash)""#
        }
        let apple = environment.map {
            #","apns":{"topic":"app.ccysoft.mainfo","environment":"\#($0)"}"#
        }
        server.reply(
            "GET", "push", 200,
            #"{"methods":["bark","apns"],"state":"\#(state)","method":"\#(method)""#
                + (hash ?? "") + (apple ?? "")
                + #","kinds":["quest"],"msg":\#(msg),"mention":true,"follow":false,"death":true,"#
                + #""advancement":false,"quest":true,"followed":[{"uuid":"\#(Fixtures.sam.uuid)","name":"Sam"}]}"#,
            host: host(id))
        server.reply("PUT", "push", 204, host: host(id))
        server.reply("DELETE", "push", 204, host: host(id))
    }

    private func puts(_ id: UUID) throws -> [[String: Any]] {
        try server.requests("PUT", "push").filter { $0.url?.host == host(id) }.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Any])
        }
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    // MARK: Telling the servers

    func testANewTokenReachesEveryServerThatSendsThroughApple() async throws {
        for id in [first, second] {
            keys.set(NoticeKey.make(), for: id)
            answer(id, token: old, msg: false)
        }
        answer(third, method: "bark", token: nil)
        let store = try store(registration())
        await store.renewNotices(token: new)
        for id in [first, second] {
            let sent = try puts(id)
            XCTAssertEqual(sent.count, 1)
            XCTAssertEqual(sent.first?["method"] as? String, "apns")
            XCTAssertEqual(sent.first?["token"] as? String, hex(new))
            XCTAssertEqual(
                sent.first?["key"] as? String, keys.key(for: id)?.bytes.base64EncodedString())
            // The switches stay as the server has them.
            XCTAssertEqual(sent.first?["msg"] as? Bool, false)
            XCTAssertEqual(sent.first?["death"] as? Bool, true)
            XCTAssertEqual(sent.first?["quest"] as? Bool, true)
            XCTAssertEqual((sent.first?["followed"] as? [Any])?.count, 1)
        }
        XCTAssertTrue(server.requests("GET", "push").allSatisfy { $0.url?.host != host(third) })
    }

    func testAServerThatHasTheTokenIsLeftAlone() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, token: new)
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertEqual(server.requests("GET", "push").count, 1)
        XCTAssertTrue(try puts(first).isEmpty)
    }

    func testAServerThatLostThePhoneHearsTheSameTokenAgain() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, state: "failed", token: new)
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertEqual(try puts(first).count, 1)
        XCTAssertEqual(store.notice?.state, .on)
    }

    func testNothingIsTurnedOnThatWasNot() async throws {
        for (id, method) in [(first, "bark"), (second, "later")] {
            keys.set(NoticeKey.make(), for: id)
            answer(id, method: method, token: nil)
        }
        keys.set(NoticeKey.make(), for: third)
        server.reply(
            "GET", "push", 200, #"{"methods":["bark","apns"],"state":"off"}"#, host: host(third))
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertEqual(server.requests("GET", "push").count, 3)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
    }

    /// A token of one service of Apple says nothing to the other, nor without a key.
    func testAServerWithAnotherKeyOrNoneIsNotTold() async throws {
        for (id, environment) in [(first, "sandbox"), (second, nil)] as [(UUID, String?)] {
            keys.set(NoticeKey.make(), for: id)
            answer(id, state: "failed", token: old, environment: environment)
        }
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
    }

    func testAServerOutOfReachKeepsNobodyWaitingAndIsToldNextTime() async throws {
        for id in [first, second] { keys.set(NoticeKey.make(), for: id) }
        answer(second, token: old)
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertTrue(try puts(first).isEmpty)
        XCTAssertEqual(try puts(second).count, 1)

        answer(first, token: old)
        answer(second, token: new)
        await store.renewNotices(token: new)
        XCTAssertEqual(try puts(first).count, 1)
        XCTAssertEqual(try puts(second).count, 1)
    }

    func testARefusedTokenIsTriedAgainNextTime() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, state: "failed", token: old)
        server.reply("PUT", "push", 500, host: host(first))
        let store = try store(registration())
        await store.renewNotices(token: new)
        XCTAssertEqual(store.notice?.state, .failed)
        await store.renewNotices(token: new)
        XCTAssertEqual(try puts(first).count, 2)
    }

    /// The new token must not bring back a switch the person has just changed.
    func testAChangeOnItsWayIsNotUndone() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, token: old, msg: true)
        let store = try store(registration())
        let notice = try XCTUnwrap(store.notice)
        await notice.load()
        server.hold("PUT")
        notice.toggle(\.msg)
        await waitFor("the change") { server.requests("PUT", "push").count == 1 }
        let renewal = Task { await store.renewNotices(token: new) }
        await waitFor("the question") { server.requests("GET", "push").count == 2 }
        // The server has the change by now.
        answer(first, token: old, msg: false)
        server.release()
        await renewal.value
        XCTAssertEqual(try puts(first).last?["token"] as? String, hex(new))
        XCTAssertEqual(try puts(first).last?["msg"] as? Bool, false)
        XCTAssertFalse(notice.settings.msg)
    }

    /// The switches can change on the server between the two questions.
    func testTheSwitchesShowWhatTheServerKept() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, token: old, msg: true)
        let store = try store(registration())
        let notice = try XCTUnwrap(store.notice)
        server.hold("GET")
        let renewal = Task { await store.renewNotices(token: new) }
        await waitFor("the first question") { server.requests("GET", "push").count == 1 }
        // The fake server has chosen its first answer already.
        answer(first, token: old, msg: false)
        server.release()
        await renewal.value
        XCTAssertEqual(try puts(first).last?["msg"] as? Bool, false)
        XCTAssertFalse(notice.settings.msg)
    }

    // MARK: Asking the system

    func testTheSystemIsAskedOnlyWhenAServerSendsThroughApple() throws {
        let registration = registration()
        let store = try store(registration)
        store.setActive(true)
        XCTAssertEqual(asked, 0)
        store.setActive(false)
        keys.set(NoticeKey.make(), for: second)
        XCTAssertEqual(asked, 0)
        store.setActive(true)
        XCTAssertEqual(asked, 1)
        store.setActive(false)
        store.setActive(true)
        XCTAssertEqual(asked, 2)
        store.setActive(false)
    }

    func testATokenOfTheSystemIsPassedOn() async throws {
        keys.set(NoticeKey.make(), for: second)
        answer(second, token: old)
        let registration = registration()
        let store = try store(registration)
        registration.received(new)
        await waitFor("the new token") { server.requests("PUT", "push").count == 1 }
        XCTAssertEqual(store.servers.count, 3)
    }

    func testWhoeverWaitsForTheTokenGetsIt() async throws {
        let registration = registration()
        async let one = registration.token()
        async let two = registration.token()
        await waitFor("both") { asked == 2 }
        registration.received(new)
        let got = try await [one, two]
        XCTAssertEqual(got, [new, new])
    }

    /// Neither callback comes on a simulator without the hardware for it.
    func testATokenIsNotWaitedForForever() async {
        let registration = registration()
        var gaveUp = false
        Task {
            do { _ = try await registration.token() } catch { gaveUp = true }
        }
        await waitFor("the question") { asked == 1 && pauses.durations == [.seconds(15)] }
        XCTAssertFalse(gaveUp)
        pauses.end()
        await waitFor("the end of the wait") { gaveUp }
        // Late, for nobody.
        registration.received(new)
    }

    func testARefusalOfTheSystemEndsTheWait() async {
        let registration = registration()
        var refused = false
        Task {
            do { _ = try await registration.token() } catch { refused = true }
        }
        await waitFor("the question") { asked == 1 }
        registration.failed()
        // Not by waiting for the task, which would never end.
        await waitFor("the refusal") { refused }
    }

    func testOnlyABuildForPushingHasATopic() {
        XCTAssertNil(PushRegistration.topic(bundle: "app.ccysoft.mainfo", environment: nil))
        XCTAssertNil(PushRegistration.topic(bundle: "app.ccysoft.mainfo", environment: ""))
        XCTAssertNil(PushRegistration.topic(bundle: "app.ccysoft.mainfo", environment: "$(X)"))
        XCTAssertNil(PushRegistration.topic(bundle: nil, environment: "production"))
        XCTAssertEqual(
            PushRegistration.topic(bundle: "a.b", environment: "production"),
            AppleTopic(topic: "a.b", environment: "production"))
    }

    // MARK: Keys

    func testOneServerKeepsOneKey() async throws {
        let registration = registration()
        let phone = ApplePhone(server: first, keys: keys, registration: registration)
        XCTAssertNil(phone.address(token: new), "none is made only to renew")
        let made = Task { try await phone.address() }
        await waitFor("the question") { asked == 1 }
        registration.received(new)
        let address = try await made.value
        let key = try XCTUnwrap(keys.key(for: first))
        XCTAssertEqual(address, AppleAddress(token: new, key: key))
        XCTAssertEqual(phone.address(token: old), AppleAddress(token: old, key: key))
        // Turned on once more, after a test that failed for instance.
        let again = Task { try await phone.address() }
        await waitFor("the next question") { asked == 2 }
        registration.received(old)
        let second = try await again.value
        XCTAssertEqual(second, AppleAddress(token: old, key: key))
        XCTAssertEqual(keys.key(for: first), key)
        XCTAssertNil(keys.key(for: self.second))
    }

    /// The person may leave while the system still thinks about the token.
    func testAKeyDoesNotReturnToAServerThatIsGone() async throws {
        let registration = registration()
        let phone = ApplePhone(server: first, keys: keys, registration: registration)
        var refused = false
        Task {
            do { _ = try await phone.address() } catch { refused = true }
        }
        await waitFor("the question") { asked == 1 }
        phone.retire()
        registration.received(new)
        await waitFor("the refusal") { refused }
        XCTAssertNil(keys.key(for: first))
    }

    func testRemovingAServerEndsWhatItsNotificationsWaitFor() async throws {
        let registration = registration()
        let store = try store(registration)
        let phone = try XCTUnwrap(store.notice?.phone)
        var refused = false
        Task {
            do { _ = try await phone.address() } catch { refused = true }
        }
        await waitFor("the question") { asked == 1 }
        await store.remove(first)
        registration.received(new)
        await waitFor("the refusal") { refused }
        XCTAssertNil(keys.key(for: first))
    }

    func testAKeyIsFoundByItsName() {
        let key = NoticeKey.make()
        keys.set(key, for: first)
        keys.set(NoticeKey.make(), for: second)
        XCTAssertEqual(keys.find(key.id)?.server, first)
        XCTAssertEqual(keys.find(key.id)?.key, key)
        XCTAssertNil(keys.find("0000000000000000"))
    }

    func testTurningNotificationsOffForgetsTheKey() async throws {
        for id in [first, second] { keys.set(NoticeKey.make(), for: id) }
        answer(first, token: new)
        let store = try store(registration())
        var forgotten: [UUID] = []
        store.onForget = { forgotten.append($0) }
        let notice = try XCTUnwrap(store.notice)
        await notice.load()
        server.reply("DELETE", "push", 500, host: host(first))
        await notice.turnOff()
        XCTAssertNotNil(keys.key(for: first), "still on")
        XCTAssertEqual(forgotten, [])
        server.reply("DELETE", "push", 204, host: host(first))
        await notice.turnOff()
        XCTAssertNil(keys.key(for: first))
        XCTAssertEqual(forgotten, [first])
        XCTAssertNotNil(keys.key(for: second))
    }

    func testARemovedServerForgetsItsKey() async throws {
        for id in [first, second] { keys.set(NoticeKey.make(), for: id) }
        let store = try store(nil)
        var forgotten: [UUID] = []
        store.onForget = { forgotten.append($0) }
        await store.remove(second)
        XCTAssertNil(keys.key(for: second))
        XCTAssertNotNil(keys.key(for: first))
        XCTAssertEqual(forgotten, [second])
    }

    private struct FullTokens: TokenStore {
        struct Full: Error {}
        let base: MemoryTokenStore
        func token(for server: UUID) -> String? { base.token(for: server) }
        func set(_ token: String, for server: UUID) throws { throw Full() }
        func remove(for server: UUID) { base.remove(for: server) }
        func revocations() -> [Revocation] { base.revocations() }
        func keep(_ revocation: Revocation) { base.keep(revocation) }
        func forget(_ revocation: UUID) { base.forget(revocation) }
    }

    /// The pairing of before goes on then, with its notifications.
    func testAPairingThatCannotBeKeptLeavesTheKey() async throws {
        keys.set(NoticeKey.make(), for: first)
        let store = try store(nil, tokens: FullTokens(base: tokens))
        var forgotten: [UUID] = []
        store.onForget = { forgotten.append($0) }
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new"))
        server.reply("DELETE", "device", 204)
        let base = URL(string: "https://one.example")!
        do {
            try await store.pair(base: base, code: "ABCD2345", deviceName: "Test phone")
            XCTFail("kept")
        } catch is FullTokens.Full {}
        XCTAssertNotNil(keys.key(for: first))
        XCTAssertEqual(forgotten, [])
    }

    /// The device of before is revoked, and may have been that of another player.
    func testPairingAgainForgetsTheKey() async throws {
        for id in [first, second] { keys.set(NoticeKey.make(), for: id) }
        let store = try store(nil)
        var forgotten: [UUID] = []
        store.onForget = { forgotten.append($0) }
        server.reply("POST", "pair", 410, #"{"error":"code_expired"}"#)
        let base = URL(string: "https://one.example")!
        try? await store.pair(base: base, code: "ABCD2345", deviceName: "Test phone")
        XCTAssertNotNil(keys.key(for: first), "nothing was replaced")
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new", player: Fixtures.sam))
        try await store.pair(base: base, code: "ABCD2345", deviceName: "Test phone")
        XCTAssertNil(keys.key(for: first))
        XCTAssertNotNil(keys.key(for: second))
        XCTAssertEqual(forgotten, [first])
    }

    /// The next player has turned notifications on by then, with a key of their own.
    func testALateAnswerToTurningOffLeavesTheKeyOfTheNextPairing() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, token: old)
        let registration = registration()
        let store = try store(registration)
        var forgotten: [UUID] = []
        store.onForget = { forgotten.append($0) }
        let before = try XCTUnwrap(store.notice)
        await before.load()
        server.hold("DELETE")
        let off = Task { await before.turnOff() }
        await waitFor("the request") { server.requests("DELETE", "push").count == 1 }

        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new", player: Fixtures.sam))
        try await store.pair(
            base: URL(string: "https://one.example")!, code: "ABCD2345", deviceName: "Test phone")
        answer(first, state: "off", token: nil)
        server.reply("POST", "test", 204, host: host(first))
        let after = try XCTUnwrap(store.notice)
        await after.load()
        let on = Task { await after.enable() }
        await waitFor("the question") { asked == 1 }
        registration.received(new)
        await on.value
        XCTAssertEqual(after.state, .on)

        server.release()
        await off.value
        let sent = try XCTUnwrap(puts(first).last?["key"] as? String)
        XCTAssertEqual(keys.key(for: first)?.bytes.base64EncodedString(), sent)
        XCTAssertEqual(forgotten, [first], "only by the pairing")
    }

    /// The server would send what is meant for the player of before, readable for the next one.
    func testThePairingOfBeforeDoesNotGiveTheServerTheKeyOfTheNext() async throws {
        keys.set(NoticeKey.make(), for: first)
        answer(first, token: old)
        let store = try store(registration())
        server.hold("GET")
        let renewing = Task { await store.renewNotices(token: new) }
        await waitFor("the question") { server.requests("GET", "push").count == 1 }

        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new", player: Fixtures.sam))
        try await store.pair(
            base: URL(string: "https://one.example")!, code: "ABCD2345", deviceName: "Test phone")
        keys.set(NoticeKey.make(), for: first)
        server.release()
        await renewing.value
        XCTAssertEqual(try puts(first).count, 0)
    }

    // MARK: The settings of the phone

    func testComingBackShowsThatTheSystemTurnedNotificationsOff() async throws {
        for id in [first, second] {
            keys.set(NoticeKey.make(), for: id)
            answer(id, token: old)
        }
        let store = try store(registration())
        let notice = try XCTUnwrap(store.notice)
        await notice.load()
        XCTAssertEqual(notice.page, .apple)
        XCTAssertNil(notice.trouble)

        permission.set(.denied)
        store.setActive(true)
        await waitFor("the settings of the phone") { notice.page == .paused }
        XCTAssertEqual(notice.trouble, .systemOff)
        // The permission is one for all servers, so another one does not show what was before.
        store.select(second)
        XCTAssertEqual(store.notice?.allowed, .denied)

        permission.set(.allowed)
        store.setActive(false)
        store.setActive(true)
        await waitFor("the permission again") { notice.page == .apple }
        store.setActive(false)
    }
}
