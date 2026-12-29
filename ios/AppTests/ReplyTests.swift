import CryptoKit
import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

/// Answering, tapping and clearing the notifications that came through Apple.
@MainActor
final class ReplyTests: XCTestCase {
    private let first = UUID(uuidString: Fixtures.serverID)!
    private let second = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let keys = MemoryNoticeKeys()
    private let tokens = MemoryTokenStore()
    private let server = FakeServer()
    private let center = FakeCenter()
    private let time = FakeTime()
    private var store: ServerStore!
    private var delivered: DeliveredNotices!
    private var replies: NoticeReply!

    override func setUp() async throws {
        keys.set(NoticeKey.make(), for: first)
        keys.set(NoticeKey.make(), for: second)
        try make(transport: nil)
    }

    /// Two saved servers, the first on screen, as when the system starts the app.
    private func make(transport: (any HTTPTransport)?) throws {
        let folder = temporaryFolder()
        let saved = [first, second].map {
            SavedServer(
                id: $0, name: "S", address: URL(string: "https://\(host($0))")!, player: Fixtures.kai)
        }
        for server in saved { tokens.set("t", for: server.id) }
        try JSONEncoder().encode(ServerStore.Saved(servers: saved, selected: first))
            .write(to: folder.appending(path: "servers.json"))
        let server = server
        store = ServerStore(
            directory: folder, tokens: tokens, keys: keys,
            makeTransport: { transport ?? server.transport($0) })
        delivered = DeliveredNotices(store: store, center: center)
        replies = NoticeReply(store: store, delivered: delivered, background: time.begin)
        server.reply("POST", "msg", 202)
        server.reply("POST", "chat", 202)
    }

    private func host(_ id: UUID) -> String { id == first ? "one.example" : "two.example" }

    private func saved(_ id: UUID) -> SavedServer { store.servers.first { $0.id == id }! }

    private func draft(_ key: DraftKey, of id: UUID) -> String {
        store.outbox(of: saved(id)).draft(for: key)
    }

    private func unsent(_ key: DraftKey, of id: UUID) -> Bool {
        store.outbox(of: saved(id)).isUnsent(key)
    }

    private var alexChat: DraftKey { .chat(Fixtures.alex.uuid) }

    /// As Apple delivers it, sealed with the key of `id`.
    private func payload(
        _ type: String, of id: UUID, from player: Player? = Fixtures.alex
    ) throws -> [AnyHashable: Any] {
        let key = try XCTUnwrap(keys.key(for: id))
        var content = ["type": type, "title": player?.name ?? "T", "body": "b", "server": id.uuidString]
        content["player"] = player?.uuid.uuidString
        let box = try AES.GCM.seal(
            JSONEncoder().encode(content), using: SymmetricKey(data: key.bytes),
            authenticating: Data(key.id.utf8))
        return ["k": key.id, "c": try XCTUnwrap(box.combined).base64EncodedString()]
    }

    private func notice(
        _ type: String, of id: UUID, from player: Player? = Fixtures.alex
    ) throws -> ArrivedNotice {
        ArrivedNotice(userInfo: try payload(type, of: id, from: player), pushed: true, find: keys.find)
    }

    private func missed(
        of id: UUID?, player: Player? = Fixtures.alex, text: String = "soon",
        author: UUID? = Fixtures.kai.uuid
    ) -> MissedReply {
        MissedReply(server: id, author: author, player: player, text: text)
    }

    /// What the delegate does when the notifications of a server are none of this phone's any more.
    private func forgetLikeTheApp() -> () async -> Void {
        var tasks: [Task<Void, Never>] = []
        store.onForget = { [delivered] id in tasks.append(Task { await delivered?.forget(id) }) }
        return { for task in tasks { await task.value } }
    }

    private func pairAgain(as player: Player) async throws {
        server.reply(
            "POST", "pair", 200,
            Fixtures.pairResponse(token: "new", player: player, server: first.uuidString),
            host: host(first))
        try await store.pair(
            base: URL(string: "https://\(host(first))")!, code: "ABCD2345", deviceName: "Phone")
    }

    private func thread(_ id: UUID, _ player: Player? = nil) -> String {
        let group = id.uuidString.lowercased()
        return player.map { "\(group)/\($0.uuid.uuidString.lowercased())" } ?? group
    }

    private func body(_ request: URLRequest) throws -> [String: String] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
    }

    private var posts: [URLRequest] { server.requests.filter { $0.httpMethod == "POST" } }

    // MARK: Sending

    func testAPrivateMessageIsAnsweredWithMsg() async throws {
        await replies.reply("  soon \n", to: try notice("msg", of: first))
        XCTAssertEqual(posts.map { $0.url?.lastPathComponent }, ["msg"])
        XCTAssertEqual(try body(posts[0]), ["to": "Alex", "text": "soon"])
        XCTAssertEqual(center.added, [])
        XCTAssertEqual(time.begun, 1)
        XCTAssertEqual(time.ended, 1)
    }

    func testAMentionIsAnsweredInThePublicChat() async throws {
        await replies.reply("soon", to: try notice("mention", of: first))
        XCTAssertEqual(posts.map { $0.url?.lastPathComponent }, ["chat"])
        XCTAssertEqual(try body(posts[0]), ["text": "soon"])
        XCTAssertEqual(center.added, [])
    }

    /// What is typed is a message, never a command.
    func testACommandStaysWithThePersonOfTheNotification() async throws {
        await replies.reply("/msg Sam hi", to: try notice("msg", of: first))
        XCTAssertEqual(try body(posts[0]), ["to": "Alex", "text": "/msg Sam hi"])
    }

    /// As in the field of the feed.
    func testAPrivateMessageTypedOnAMentionStaysPrivate() async throws {
        for typed in ["/msg Sam hi", "/tell Sam hi", "\u{FF0F}w Sam hi"] {
            await replies.reply(typed, to: try notice("mention", of: first))
        }
        XCTAssertEqual(posts.map { $0.url?.lastPathComponent }, ["msg", "msg", "msg"])
        for post in posts { XCTAssertEqual(try body(post), ["to": "Sam", "text": "hi"]) }
        XCTAssertEqual(center.added, [])
    }

    func testAnotherCommandTypedOnAMentionIsNotSentToEverybody() async throws {
        let typed = ["/login hunter2", "/msg Sam", "/", "\u{FF0F}login hunter2", "\u{FEFF}/login hunter2"]
        for text in typed { await replies.reply(text, to: try notice("mention", of: first)) }
        XCTAssertEqual(posts, [])
        XCTAssertEqual(center.added.map(\.title), typed.map { _ in .publicReply })
        XCTAssertEqual(center.added.map(\.text), typed)
        XCTAssertTrue(draft(.feed, of: first).hasPrefix(typed[0]))
        XCTAssertTrue(unsent(.feed, of: first))
    }

    func testOtherKindsAndBlankTextAreNotSent() async throws {
        for type in ["join", "death", "quest", "test", "brand-new"] {
            await replies.reply("soon", to: try notice(type, of: first))
        }
        await replies.reply("  \n ", to: try notice("msg", of: first))
        await replies.reply("soon", to: .missed(missed(of: first)))
        XCTAssertEqual(posts, [])
        XCTAssertEqual(center.added, [])
    }

    /// The system starts the app for the answer: nothing is on screen and nothing connects.
    func testItGoesToTheServerOfTheNotification() async throws {
        await replies.reply("soon", to: try notice("msg", of: second))
        XCTAssertEqual(posts.map { $0.url?.host }, ["two.example"])
        XCTAssertEqual(store.model?.server.id, first)
        XCTAssertNil(store.takeLink(for: second))
    }

    // MARK: Failing

    private func expectMissed(
        _ type: String, _ title: MissedTitle, requests: Int = 1,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        await replies.reply("soon", to: try notice(type, of: first))
        XCTAssertEqual(center.added.map(\.title), [title], file: file, line: line)
        XCTAssertEqual(center.added.map(\.text), ["soon"], file: file, line: line)
        XCTAssertEqual(posts.count, requests, "sent again", file: file, line: line)
        let key = type == "msg" ? alexChat : .feed
        XCTAssertEqual(draft(key, of: first), "soon", file: file, line: line)
        XCTAssertTrue(unsent(key, of: first), file: file, line: line)
        XCTAssertEqual(draft(key, of: second), "", file: file, line: line)
        XCTAssertEqual(time.ended, 1, file: file, line: line)
    }

    func testNoNetwork() async throws {
        server.goOffline()
        try await expectMissed("msg", .privateReply("Alex"))
        XCTAssertEqual(center.added[0].thread, thread(first, Fixtures.alex))
    }

    func testThePublicReplyHasItsOwnTitleAndThread() async throws {
        server.goOffline()
        try await expectMissed("mention", .publicReply)
        XCTAssertEqual(center.added[0].thread, thread(first))
    }

    func testARevokedDevice() async throws {
        server.reply("POST", "msg", 401)
        try await expectMissed("msg", .privateReply("Alex"))
    }

    func testARefusedDevice() async throws {
        server.reply("POST", "msg", 403)
        try await expectMissed("msg", .privateReply("Alex"))
    }

    func testARenamedPlayer() async throws {
        server.reply("POST", "msg", 404, #"{"error":"unknown_player"}"#)
        try await expectMissed("msg", .privateReply("Alex"))
    }

    func testTooLong() async throws {
        server.reply("POST", "chat", 413)
        try await expectMissed("mention", .publicReply)
    }

    func testTooFast() async throws {
        server.reply("POST", "msg", 429, retryAfter: 1)
        try await expectMissed("msg", .privateReply("Alex"))
    }

    func testABrokenServer() async throws {
        server.reply("POST", "msg", 500)
        try await expectMissed("msg", .privateReply("Alex"))
    }

    func testAServerWithoutItsToken() async throws {
        tokens.remove(for: first)
        try await expectMissed("msg", .privateReply("Alex"), requests: 0)
    }

    func testAServerThatWasRemoved() async throws {
        let arrived = try notice("msg", of: first)
        await store.remove(first)
        let before = posts.count
        await replies.reply("soon", to: arrived)
        XCTAssertEqual(center.added.map(\.title), [.privateReply("Alex")])
        XCTAssertEqual(posts.count, before)
    }

    func testAnUnreadableNotification() async throws {
        await replies.reply("soon", to: .unreadable)
        XCTAssertEqual(center.added.map(\.title), [.unreadable])
        XCTAssertEqual(center.added.map(\.text), ["soon"])
        XCTAssertEqual(center.added.map(\.thread), [""])
        XCTAssertEqual(posts, [])
    }

    func testAFieldWithTextInItIsLeftAlone() async throws {
        store.outbox(of: saved(first)).setDraft("half", for: alexChat)
        server.goOffline()
        await replies.reply("soon", to: try notice("msg", of: first))
        XCTAssertEqual(draft(alexChat, of: first), "half")
        XCTAssertFalse(unsent(alexChat, of: first))
    }

    /// The system may suspend the app as soon as it is told that the answer is dealt with.
    func testTheNoticeIsHandedOverBeforeTheAnswerIsOver() async throws {
        server.goOffline()
        center.holds = true
        var over = false
        let arrived = try notice("msg", of: first)
        let task = Task {
            await replies.reply("soon", to: arrived)
            over = true
        }
        await waitFor { center.added.count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(over)
        XCTAssertEqual(time.ended, 0)
        center.takeAll()
        await task.value
        XCTAssertEqual(time.ended, 1)
    }

    // MARK: Time

    func testOurOwnLimit() async throws {
        let late = Stubborn()
        try make(transport: late)
        let pauses = Pauses()
        replies.pause = { try await pauses.pause($0) }
        let arrived = try notice("msg", of: first)
        var over = 0
        let task = Task {
            await replies.reply("soon", to: arrived)
            over += 1
        }
        await waitFor { late.asked == 1 && !pauses.durations.isEmpty }
        XCTAssertEqual(pauses.durations, [.seconds(20)])
        XCTAssertEqual(over, 0)
        pauses.end()
        await task.value
        XCTAssertEqual(over, 1)
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual(time.ended, 1)
        // The answer arrives after all, and says it failed too.
        late.answer(500)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual(time.ended, 1)
        XCTAssertEqual(late.asked, 1)
    }

    func testTheSystemEndsItsTimeFirst() async throws {
        let late = Stubborn()
        try make(transport: late)
        center.holds = true
        let arrived = try notice("msg", of: first)
        let task = Task { await replies.reply("soon", to: arrived) }
        await waitFor { late.asked == 1 }
        time.expire?()
        // All of this before the handler of the system returns.
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual(time.ended, 1)
        center.takeAll()
        await task.value
        XCTAssertEqual(time.ended, 1)
        late.answer(202)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(center.added.count, 1)
    }

    // MARK: Tapping

    func testAPrivateMessageOpensItsChat() throws {
        replies.tap(try notice("msg", of: second))
        XCTAssertEqual(store.model?.server.id, second)
        XCTAssertEqual(store.takeLink(for: second), .player(Fixtures.alex))
    }

    func testTheOthersOpenTheFeedAndATestOnlyTheApp() throws {
        for type in ["mention", "join", "death", "advancement", "quest", "brand-new"] {
            replies.tap(try notice(type, of: second))
            XCTAssertEqual(store.takeLink(for: second), .feed, type)
        }
        replies.tap(try notice("test", of: first))
        replies.tap(.unreadable)
        XCTAssertNil(store.takeLink(for: second))
        XCTAssertNil(store.takeLink(for: first))
        XCTAssertEqual(store.model?.server.id, second)
    }

    func testTheNoticeComesBackFromItsUserInfo() throws {
        for reply in [
            missed(of: first), missed(of: second, player: nil),
            missed(of: nil, player: nil, author: nil),
        ] {
            XCTAssertEqual(
                ArrivedNotice(userInfo: reply.userInfo, pushed: false, find: keys.find), .missed(reply))
        }
    }

    /// Whoever runs a server can send any user info through Apple.
    func testAPushCannotPoseAsANoticeOfOurs() throws {
        let forged = ArrivedNotice(
            userInfo: missed(of: first).userInfo, pushed: true, find: keys.find)
        XCTAssertEqual(forged, .unreadable)
        replies.tap(forged)
        XCTAssertNil(store.takeLink(for: first))
        XCTAssertEqual(draft(alexChat, of: first), "")
    }

    func testTappingAMissedReply() {
        replies.tap(.missed(missed(of: second)))
        XCTAssertEqual(store.takeLink(for: second), .player(Fixtures.alex))
        XCTAssertEqual(draft(alexChat, of: second), "soon")
        XCTAssertTrue(unsent(alexChat, of: second))
        XCTAssertEqual(draft(alexChat, of: first), "")

        replies.tap(.missed(missed(of: first, player: nil)))
        XCTAssertEqual(store.takeLink(for: first), .feed)
        XCTAssertEqual(draft(.feed, of: first), "soon")
    }

    func testTheSameTextIsOnlyMarkedAndOtherTextIsKept() {
        let outbox = store.outbox(of: saved(first))
        outbox.setDraft("soon", for: alexChat)
        replies.tap(.missed(missed(of: first)))
        XCTAssertEqual(outbox.draft(for: alexChat), "soon")
        XCTAssertTrue(outbox.isUnsent(alexChat))

        outbox.setDraft("half", for: alexChat)
        replies.tap(.missed(missed(of: first)))
        XCTAssertEqual(outbox.draft(for: alexChat), "half soon")
    }

    /// It stays in the center when the chat was open as the reply failed.
    func testATappedNoticeAfterItsTextWasSentOnlyOpens() async throws {
        server.goOffline()
        await replies.reply("soon", to: try notice("msg", of: first))
        store.outbox(of: saved(first)).setDraft("", for: alexChat)
        replies.tap(.missed(try XCTUnwrap(center.added.first)))
        XCTAssertEqual(draft(alexChat, of: first), "")
        XCTAssertFalse(unsent(alexChat, of: first))
        XCTAssertEqual(store.takeLink(for: first), .player(Fixtures.alex))
    }

    func testATappedNoticeLeavesAnEditAlone() async throws {
        server.goOffline()
        await replies.reply("soon", to: try notice("msg", of: first))
        store.outbox(of: saved(first)).setDraft("soon!", for: alexChat)
        replies.tap(.missed(try XCTUnwrap(center.added.first)))
        XCTAssertEqual(draft(alexChat, of: first), "soon!")
    }

    /// Also a notice that does not say who typed it.
    func testAnotherPlayerOnlyGetsTheAppOpened() {
        for author in [Fixtures.sam.uuid, nil] {
            replies.tap(.missed(missed(of: second, author: author)))
            XCTAssertNil(store.takeLink(for: second))
            XCTAssertEqual(store.model?.server.id, first)
            XCTAssertEqual(draft(alexChat, of: second), "")
        }
    }

    // MARK: Paired anew

    func testAPlayerChangedWhileTheReplyWasOnItsWay() async throws {
        server.reply("POST", "msg", 500)
        server.hold(matching: "/msg")
        let arrived = try notice("msg", of: first)
        let task = Task { await replies.reply("old secret", to: arrived) }
        await waitFor { posts.count == 1 }
        try await pairAgain(as: Fixtures.sam)
        server.release()
        await task.value
        // Said, but to someone who is not told what, or to whom.
        let told = try XCTUnwrap(center.added.first)
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual(told.title, .unreadable)
        XCTAssertEqual(told.text, "")
        let fields = try XCTUnwrap(told.userInfo["missed"] as? [String: String])
        XCTAssertEqual(Array(fields.keys), ["id"])
        XCTAssertEqual(MissedReply(userInfo: told.userInfo), told)
        replies.tap(.missed(told))
        XCTAssertNil(store.takeLink(for: first))
        XCTAssertEqual(draft(alexChat, of: first), "")
        XCTAssertFalse(unsent(alexChat, of: first))
    }

    /// The new screen asks for the notifications while those of the old player are being cleared.
    func testAPlayerChangedWhileTheNoticesAreRead() async throws {
        let old = missed(of: first, player: nil, text: "old")
        center.list = [DeliveredNotice(id: "a", thread: old.thread, notice: .missed(old))]
        center.holdsList = true
        let forgotten = forgetLikeTheApp()
        try await pairAgain(as: Fixtures.sam)
        let feed = Task { await delivered.sawFeed(of: first) }
        await waitFor { center.asked == 2 }
        center.holdsList = false
        await feed.value
        await forgotten()
        XCTAssertEqual(draft(.feed, of: first), "")
        XCTAssertEqual(left, [])
    }

    func testPairingTheSamePlayerAgainKeepsTheText() async throws {
        let lost = missed(of: first)
        center.list = [DeliveredNotice(id: "a", thread: lost.thread, notice: .missed(lost))]
        let forgotten = forgetLikeTheApp()
        try await pairAgain(as: Fixtures.kai)
        await forgotten()
        XCTAssertEqual(draft(alexChat, of: first), "soon")
        XCTAssertEqual(left, [])
    }

    func testForgettingPutsTheTextBehindWhatIsThere() async throws {
        store.outbox(of: saved(first)).setDraft("half", for: alexChat)
        server.goOffline()
        await replies.reply("soon", to: try notice("msg", of: first))
        let reply = try XCTUnwrap(center.added.first)
        center.list = [DeliveredNotice(id: "a", thread: reply.thread, notice: .missed(reply))]
        await delivered.forget(first)
        XCTAssertEqual(draft(alexChat, of: first), "half soon")
        XCTAssertTrue(unsent(alexChat, of: first))
        XCTAssertEqual(left, [])
    }

    func testARemovedServerGetsNoTextBack() async {
        let outbox = store.outbox(of: saved(first))
        let lost = missed(of: first)
        center.list = [DeliveredNotice(id: "a", thread: lost.thread, notice: .missed(lost))]
        let forgotten = forgetLikeTheApp()
        await store.remove(first)
        await forgotten()
        XCTAssertEqual(outbox.draft(for: alexChat), "")
        XCTAssertEqual(left, [])
    }

    /// Whoever typed it still holds the phone, so they are told all of it.
    func testAServerRemovedWhileTheReplyWasOnItsWay() async throws {
        server.reply("POST", "msg", 500)
        server.hold(matching: "/msg")
        let arrived = try notice("msg", of: first)
        let task = Task { await replies.reply("soon", to: arrived) }
        await waitFor { posts.count == 1 }
        await store.remove(first)
        server.release()
        await task.value
        XCTAssertEqual(center.added.map(\.title), [.privateReply("Alex")])
        XCTAssertEqual(center.added.map(\.text), ["soon"])
    }

    /// A tap of the player before waits for the screen, which the next one must not get.
    func testAPlayerChangedDropsTheLinkThatWaits() async throws {
        replies.tap(.missed(missed(of: first)))
        try await pairAgain(as: Fixtures.sam)
        XCTAssertNil(store.takeLink(for: first))
    }

    func testANoticeThatDoesNotSayWhoTypedItIsClearedWithoutItsText() async {
        let old = missed(of: first, author: nil)
        center.list = [DeliveredNotice(id: "a", thread: old.thread, notice: .missed(old))]
        await delivered.sawChat(with: Fixtures.alex.uuid, of: first)
        XCTAssertEqual(draft(alexChat, of: first), "")
        XCTAssertEqual(left, [])
    }

    func testTheMarkGoesWithTheTextAndNotWithAnEdit() {
        let outbox = store.outbox(of: saved(first))
        replies.tap(.missed(missed(of: first)))
        outbox.setDraft("soon!", for: alexChat)
        XCTAssertTrue(outbox.isUnsent(alexChat))
        outbox.setDraft("", for: alexChat)
        XCTAssertFalse(outbox.isUnsent(alexChat))
        outbox.setDraft("new", for: alexChat)
        XCTAssertFalse(outbox.isUnsent(alexChat))
    }

    // MARK: While the app is open

    func testOnlyTheChatOnScreenStaysQuiet() throws {
        let model = try XCTUnwrap(store.model)
        model.screen = .chat(Fixtures.alex.uuid)
        XCTAssertFalse(replies.shows(try notice("msg", of: first)))
        XCTAssertTrue(replies.shows(try notice("msg", of: first, from: Fixtures.sam)))
        XCTAssertTrue(replies.shows(try notice("msg", of: second)))
        XCTAssertTrue(replies.shows(try notice("mention", of: first)))
        XCTAssertTrue(replies.shows(try notice("test", of: first)))
        XCTAssertTrue(replies.shows(.unreadable))
        XCTAssertTrue(replies.shows(.missed(missed(of: first))))
        model.screen = .feed
        XCTAssertTrue(replies.shows(try notice("msg", of: first)))
    }

    // MARK: Clearing

    private func fill() {
        center.list = [
            DeliveredNotice(id: "alex1", thread: thread(first, Fixtures.alex), notice: .unreadable),
            DeliveredNotice(id: "sam1", thread: thread(first, Fixtures.sam), notice: .unreadable),
            DeliveredNotice(id: "feed1", thread: thread(first), notice: .unreadable),
            DeliveredNotice(id: "alex2", thread: thread(second, Fixtures.alex), notice: .unreadable),
            DeliveredNotice(id: "feed2", thread: thread(second), notice: .unreadable),
            DeliveredNotice(id: "longer", thread: thread(first) + "0", notice: .unreadable),
        ]
    }

    private var left: [String] { center.list.map(\.id) }

    func testOpeningAChatClearsThatPersonOfThatServer() async {
        fill()
        await delivered.sawChat(with: Fixtures.alex.uuid, of: first)
        XCTAssertEqual(left, ["sam1", "feed1", "alex2", "feed2", "longer"])
    }

    func testOpeningTheFeedLeavesThePrivateMessages() async {
        fill()
        await delivered.sawFeed(of: first)
        XCTAssertEqual(left, ["alex1", "sam1", "alex2", "feed2", "longer"])
    }

    func testForgettingAServerClearsAllOfItAndNothingElse() async {
        fill()
        await delivered.forget(first)
        XCTAssertEqual(left, ["alex2", "feed2", "longer"])
    }

    /// The app may have been stopped since, and the text is nowhere else.
    func testAClearedNoticeLeavesItsTextInTheField() async {
        let lost = missed(of: first)
        let public1 = missed(of: first, player: nil, text: "all")
        center.list = [
            DeliveredNotice(id: "a", thread: lost.thread, notice: .missed(lost)),
            DeliveredNotice(id: "b", thread: public1.thread, notice: .missed(public1)),
        ]
        await delivered.sawChat(with: Fixtures.alex.uuid, of: first)
        XCTAssertEqual(draft(alexChat, of: first), "soon")
        XCTAssertTrue(unsent(alexChat, of: first))
        XCTAssertEqual(draft(.feed, of: first), "")
        await delivered.sawFeed(of: first)
        XCTAssertEqual(draft(.feed, of: first), "all")
        XCTAssertEqual(left, [])
    }

    /// Its text was put into the field when it failed, and may have been sent from there since.
    func testATextAlreadyInTheFieldIsNotPutThereAgain() async throws {
        server.goOffline()
        await replies.reply("soon", to: try notice("msg", of: first))
        let outbox = store.outbox(of: saved(first))
        outbox.setDraft("", for: alexChat)
        let reply = try XCTUnwrap(center.added.first)
        center.list = [DeliveredNotice(id: "a", thread: reply.thread, notice: .missed(reply))]
        await delivered.sawChat(with: Fixtures.alex.uuid, of: first)
        XCTAssertEqual(outbox.draft(for: alexChat), "")
        XCTAssertEqual(left, [])
    }

    #if canImport(UserNotifications)
    /// The extension names the threads, and clearing has to mean the same ones.
    func testTheThreadsAreThoseOfTheExtension() {
        XCTAssertEqual(missed(of: first, player: nil).thread, NoticeMaker.group(first))
    }
    #endif
}

private final class FakeCenter: NoticeCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [DeliveredNotice] = []
    private var made: [MissedReply] = []
    private var waiting: [@Sendable () -> Void] = []
    private var held = false
    private var listHeld = false
    private var reads = 0

    var list: [DeliveredNotice] {
        get { lock.withLock { shown } }
        set { lock.withLock { shown = newValue } }
    }
    var added: [MissedReply] { lock.withLock { made } }
    /// The system takes a while to say that it has one.
    var holds: Bool {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    /// The system answers a while later, with what it had when asked.
    var holdsList: Bool {
        get { lock.withLock { listHeld } }
        set { lock.withLock { listHeld = newValue } }
    }
    var asked: Int { lock.withLock { reads } }

    func delivered() async -> [DeliveredNotice] {
        let seen = lock.withLock {
            reads += 1
            return shown
        }
        while holdsList { try? await Task.sleep(for: .milliseconds(5)) }
        return seen
    }

    func remove(_ ids: [String]) { lock.withLock { shown.removeAll { ids.contains($0.id) } } }

    func add(_ missed: MissedReply, done: @escaping @Sendable () -> Void) {
        let now = lock.withLock {
            made.append(missed)
            if held { waiting.append(done) }
            return !held
        }
        if now { done() }
    }

    func takeAll() {
        let all = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        for done in all { done() }
    }
}

@MainActor
private final class FakeTime {
    var begun = 0
    var ended = 0
    var expire: (@MainActor () -> Void)?

    func begin(_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        begun += 1
        expire = expired
        return { self.ended += 1 }
    }
}

/// A connection that answers when the test says so, also after it was cancelled.
private final class Stubborn: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var waiting: CheckedContinuation<HTTPReply, Never>?

    var asked: Int { lock.withLock { count } }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        await withCheckedContinuation { continuation in
            lock.withLock {
                count += 1
                waiting = continuation
            }
        }
    }

    func answer(_ status: Int) {
        let continuation = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: HTTPReply(body: Data(), status: status))
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        throw URLError(.badServerResponse)
    }
}
