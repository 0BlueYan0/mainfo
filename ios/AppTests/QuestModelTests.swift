import Foundation
import WaypostKit
import XCTest

@testable import Waypost

/// The waits between two questions, ended one at a time by the test.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Duration] = []
    private var ended = 0

    var durations: [Duration] { lock.withLock { asked } }

    /// Ends the latest wait, and with it those given up before it.
    func end() { lock.withLock { ended = asked.count } }

    func pause(_ duration: Duration) async throws {
        let mine = lock.withLock {
            asked.append(duration)
            return asked.count
        }
        while lock.withLock({ ended < mine }) { try await Task.sleep(for: .milliseconds(5)) }
    }
}

/// Quests as a server sends them, made up for the tests.
private enum Make {
    static func quest(
        _ id: String, title: String? = nil, needs: [String] = [], icon: String? = nil
    ) -> [String: Any] {
        var quest: [String: Any] = [
            "id": id, "x": 0, "y": 0, "size": 1, "shape": "circle", "needs": needs,
        ]
        quest["title"] = title
        quest["icon"] = icon
        return quest
    }

    static func chapter(
        _ id: String, group: String? = nil, _ quests: [[String: Any]], links: [(String, String)] = []
    ) -> [String: Any] {
        var chapter: [String: Any] = ["id": id, "title": "chapter \(id)", "quests": quests]
        chapter["group"] = group
        chapter["links"] = links.map {
            ["id": $0.0, "quest": $0.1, "x": 0, "y": 0, "size": 1, "shape": "circle"] as [String: Any]
        }
        return chapter
    }

    static func book(_ chapters: [[String: Any]], groups: [String] = []) -> String {
        json(["groups": groups.map { ["id": $0, "title": "group \($0)"] }, "chapters": chapters])
    }

    static func state(
        _ book: String = "tag1", done: [String] = [], unclaimed: [String] = [], open: [String] = [],
        half: [(String, Int, Bool)] = []
    ) -> String {
        json([
            "book": book, "done": done, "unclaimed": unclaimed, "open": open,
            "half": half.map {
                ["id": $0.0, "percent": $0.1, "tasks": [1], "locked": $0.2] as [String: Any]
            },
        ])
    }

    static func details(_ chapter: String, _ quests: [String], icon: String? = nil) -> String {
        var task: [String: Any] = ["type": "check", "max": 1]
        task["icon"] = icon
        return json(["id": chapter, "quests": quests.map { ["id": $0, "tasks": [task]] as [String: Any] }])
    }

    static func icons(_ pictures: [String: Data]) -> String {
        json(["icons": pictures.mapValues { $0.base64EncodedString() }])
    }

    static func json(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    /// A whole, grey PNG.
    static func png(_ width: Int, _ height: Int, padding: Int = 0) -> Data {
        func big(_ value: UInt32) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        }
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let body = Array(type.utf8) + data
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in body {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
            }
            return big(UInt32(data.count)) + body + big(~crc)
        }
        // Grey, one byte a pixel, each row after a byte that says it is not filtered.
        let raw = [UInt8](repeating: 0, count: (width + 1) * height)
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in raw {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        var zlib: [UInt8] = [0x78, 0x01]
        var at = 0
        repeat {
            let count = min(raw.count - at, 0xFFFF)
            zlib.append(at + count == raw.count ? 1 : 0)
            zlib += [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8(~count >> 8 & 0xFF)]
            zlib += raw[at..<at + count]
            at += count
        } while at < raw.count
        zlib += big(b << 16 | a)
        var file: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        file += chunk("IHDR", big(UInt32(width)) + big(UInt32(height)) + [8, 0, 0, 0, 0])
        if padding > 0 { file += chunk("teXt", [UInt8](repeating: 65, count: padding)) }
        file += chunk("IDAT", zlib) + chunk("IEND", [])
        return Data(file)
    }
}

/// A name of a picture, or an id of a quest.
private func hexName(_ number: Int) -> String { String(format: "%032x", number) }

@MainActor
final class QuestModelTests: XCTestCase {
    private let server = FakeServer()
    private let ticks = Ticks()
    private var folder: URL!
    private var defaults: UserDefaults!
    private var models: [QuestModel] = []

    override func setUp() async throws {
        folder = temporaryFolder().appending(path: "quests")
        let suite = "quests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        reply(book: simpleBook, state: Make.state(open: ["A1"]))
    }

    override func tearDown() async throws {
        for model in models { model.discard() }
        server.release()
    }

    private var simpleBook: String {
        Make.book([Make.chapter("C1", [Make.quest("A1"), Make.quest("A2", needs: ["A1"])])])
    }

    private func reply(book: String? = nil, state: String? = nil) {
        if let book { server.reply("GET", "quests", 200, book, etag: "\"book1\"") }
        if let state { server.reply("GET", "state", 200, state, etag: "\"state1\"") }
    }

    private func model(
        language: String = "en", folder: URL? = nil, placeKey: String? = "quests.place.one"
    ) -> QuestModel {
        let model = QuestModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: language, store: QuestStore(folder: folder ?? self.folder), placeKey: placeKey,
            defaults: defaults)
        model.pause = { [ticks] in try await ticks.pause($0) }
        models.append(model)
        return model
    }

    private func loaded(language: String = "en") async -> QuestModel {
        let model = model(language: language)
        await model.refresh()
        return model
    }

    private var asked: [String] {
        server.requests.map { ($0.url?.path.components(separatedBy: "/api/v1/").last ?? "") }
    }

    private func count(_ path: String) -> Int { asked.filter { $0 == path }.count }

    private var files: [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
    }

    // MARK: The lists

    private var varied: (book: String, state: String) {
        let book = Make.book(
            [
                Make.chapter("C0", [Make.quest("A1"), Make.quest("A2"), Make.quest("A3")]),
                Make.chapter(
                    "C1", group: "G1",
                    [Make.quest("B1"), Make.quest("B2", needs: ["A3", "B1"]), Make.quest("B3")]),
                Make.chapter("C2", group: "G2", [], links: [("L1", "B1"), ("L2", "gone")]),
                Make.chapter("C3", group: "G1", [Make.quest("D1"), Make.quest("D2")]),
            ], groups: ["G1", "G2", "G3"])
        let state = Make.state(
            done: ["A1", "A2", "B1"], unclaimed: ["B1", "A2"], open: ["D2", "D1", "A3"],
            half: [("B3", 70, false), ("B2", 30, true)])
        return (book, state)
    }

    func testTheFourListsFollowTheOrderOfTheGame() async {
        reply(book: varied.book, state: varied.state)
        let model = await loaded()

        XCTAssertEqual(model.page, .ready)
        XCTAssertEqual(model.half.map(\.quest.id), ["B2", "B3"])
        XCTAssertEqual(model.half.map(\.percent), [30, 70])
        XCTAssertEqual(model.half.map(\.chapter.id), ["C1", "C1"])

        XCTAssertEqual(model.unclaimed.sections.map(\.chapter.id), ["C0", "C1"])
        XCTAssertEqual(model.unclaimed.sections.map { $0.quests.map(\.id) }, [["A2"], ["B1"]])
        XCTAssertEqual(model.unclaimed.count, 2)

        XCTAssertEqual(model.open.sections.map(\.chapter.id), ["C0", "C3"])
        XCTAssertEqual(model.open.sections.map { $0.quests.map(\.id) }, [["A3"], ["D1", "D2"]])
        XCTAssertEqual(model.open.count, 3)

        // Those without a group first, and no group without a chapter.
        XCTAssertEqual(model.chapters.map(\.group?.id), [nil, "G1", "G2"])
        XCTAssertEqual(model.chapters.map { $0.chapters.map(\.id) }, [["C0"], ["C1", "C3"], ["C2"]])
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map(\.done) }, [2, 1, 0, 0])
        // The links of C2 are not counted.
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map(\.total) }, [3, 3, 2, 0])
    }

    func testTheMarkOfAQuestIsWhatTheGameShows() async {
        reply(book: varied.book, state: varied.state)
        let model = await loaded()

        XCTAssertEqual(model.mark(of: "A1"), .done(unclaimed: false))
        XCTAssertEqual(model.mark(of: "A2"), .done(unclaimed: true))
        XCTAssertEqual(model.mark(of: "B3"), .half(percent: 70))
        XCTAssertEqual(model.mark(of: "B2"), .locked)
        XCTAssertEqual(model.progress(of: "B2")?.percent, 30)
        XCTAssertEqual(model.mark(of: "D1"), .open)
        XCTAssertEqual(model.mark(of: "never heard of"), .locked)
    }

    func testWhatIsMissingAndWhatLinksPointAt() async {
        reply(book: varied.book, state: varied.state)
        let model = await loaded()

        XCTAssertEqual(model.missing(for: "B2").map(\.id), ["A3"])
        XCTAssertEqual(model.missing(for: "B1").map(\.id), [])
        XCTAssertEqual(model.quest("B1")?.chapter.id, "C1")
        XCTAssertNil(model.quest("gone"))
    }

    func testAnOddBookAndStateDoNotCrash() async {
        let book = Make.book([
            Make.chapter(
                "C1",
                [
                    Make.quest("A1", needs: ["A2", "A1", "nowhere"]), Make.quest("A2", needs: ["A1"]),
                    Make.quest("A1", title: "again"),
                ]),
            Make.chapter("C1", [Make.quest("Z1")]),
            Make.chapter("C2", group: "no such group", [Make.quest("A2")]),
        ])
        reply(
            book: book,
            state: Make.state(
                done: ["unknown"], unclaimed: ["unknown", "A2"], open: ["unknown", "A1", "A1"],
                half: [("A2", 900, false), ("A2", -5, false), ("unknown", 1, false)]))
        let model = await loaded()

        XCTAssertEqual(model.open.sections.map { $0.quests.map(\.id) }, [["A1"]])
        XCTAssertEqual(model.open.count, 1)
        XCTAssertEqual(model.half.map(\.percent), [100])
        XCTAssertEqual(model.unclaimed.count, 0)
        XCTAssertEqual(model.missing(for: "A1").map(\.id), ["A2", "A1"])
        XCTAssertEqual(model.missing(for: "A2").map(\.id), ["A1"])
        XCTAssertNil(model.quest("A1")?.quest.title)
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map(\.id) }, ["C1", "C2"])
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map(\.total) }, [2, 0])
    }

    /// Runs only where `WAYPOST_CHAPTERS` names a file with real chapters, which are not ours to
    /// publish.
    func testTheListsOfRealChapters() async throws {
        guard let path = ProcessInfo.processInfo.environment["WAYPOST_CHAPTERS"] else {
            throw XCTSkip("no real chapters")
        }
        let real = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
                as? [[String: Any]])
        var chapters: [[String: Any]] = []
        var done: [String] = []
        var open: [String] = []
        var expected: [[String]] = []
        var counts: [[Int]] = []
        for (index, chapter) in real.enumerated() {
            let quests = try XCTUnwrap(chapter["quests"] as? [[String: Any]])
            chapters.append(Make.chapter("C\(index)", quests))
            var openHere: [String] = []
            var doneHere = 0
            for quest in quests {
                let id = try XCTUnwrap(quest["id"] as? String)
                switch quest["state"] as? String {
                case "done":
                    done.append(id)
                    doneHere += 1
                case "now": openHere.append(id)
                default: break
                }
            }
            open += openHere
            if !openHere.isEmpty { expected.append(openHere) }
            counts.append([doneHere, quests.count])
        }
        // Backwards, as the order has to come from the book.
        reply(book: Make.book(chapters), state: Make.state(done: done, open: open.reversed()))
        let model = await loaded()

        XCTAssertEqual(model.open.sections.map { $0.quests.map(\.id) }, expected)
        XCTAssertEqual(model.open.count, open.count)
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map { [$0.done, $0.total] } }, counts)
        XCTAssertEqual(model.half.count, 0)
        print("[measured] real chapters: \(counts) done/total, \(open.count) open")
    }

    func testAsManyQuestsAsABigPackHas() async {
        var chapters: [[String: Any]] = []
        var open: [String] = []
        var done: [String] = []
        for chapter in 0..<46 {
            chapters.append(
                Make.chapter(
                    "C\(chapter)",
                    (0..<100).map { index in
                        let number = chapter * 100 + index
                        return Make.quest(
                            hexName(number), title: "Quest \(number)",
                            needs: index == 0 ? [] : [hexName(number - 1)])
                    }))
        }
        for number in 0..<4600 {
            if open.count < 947 && number % 4 == 0 { open.append(hexName(number)) } else { done.append(hexName(number)) }
        }
        reply(book: Make.book(chapters), state: Make.state(done: done, unclaimed: done, open: open))
        let start = Date()
        let model = await loaded()
        let load = Date().timeIntervalSince(start)

        XCTAssertEqual(model.open.count, 947)
        XCTAssertEqual(model.unclaimed.count, 4600 - 947)
        let book = model.book!
        let state = try! JSONDecoder().decode(
            QuestProgress.self, from: Data(Make.state(done: done, unclaimed: done, open: open).utf8))
        let again = Date()
        let index = QuestIndex(book: book, progress: state)
        let build = Date().timeIntervalSince(again)
        XCTAssertEqual(index.open.count, 947)
        print("[measured] 4600 quests: first load \(Int(load * 1000)) ms, lists \(Int(build * 1000)) ms")
    }

    // MARK: Asking

    func testTheBookIsAskedForOnlyWhenItsTagChanged() async {
        let model = await loaded()
        XCTAssertEqual(asked, ["quests/state", "quests"])
        XCTAssertEqual(server.requests[0].url?.query, "lang=en")

        server.reply("GET", "state", 304)
        await model.refresh()
        XCTAssertEqual(count("quests"), 1)
        XCTAssertEqual(
            server.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"state1\"")

        reply(state: Make.state(done: ["A1"], open: ["A2"]))
        await model.refresh()
        XCTAssertEqual(count("quests"), 1)
        XCTAssertEqual(model.mark(of: "A2"), .open)

        reply(state: Make.state("tag2", done: ["A1"]))
        server.reply("GET", "quests", 200, Make.book([Make.chapter("C9", [Make.quest("Q")])]), etag: "\"book2\"")
        await model.refresh()
        XCTAssertEqual(count("quests"), 2)
        XCTAssertEqual(
            server.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"book1\"")
        XCTAssertEqual(model.book?.chapters.map(\.id), ["C9"])
    }

    func testAnUnchangedBookUnderANewTagIsNotAskedForAgain() async {
        let model = await loaded()
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(count("quests"), 2)
        XCTAssertEqual(model.book?.chapters.map(\.id), ["C1"])
        // And the new tag is what is kept.
        let next = self.model()
        await next.refresh()
        XCTAssertEqual(count("quests"), 2)
    }

    func testANewStateIsNotShownWithAnOldBook() async {
        let model = await loaded()
        reply(state: Make.state("tag2", done: ["A1"]))
        server.reply("GET", "quests", 500)
        await model.refresh()
        XCTAssertTrue(model.isStale)
        XCTAssertEqual(model.mark(of: "A1"), .open)

        reply(book: simpleBook)
        await model.refresh()
        XCTAssertFalse(model.isStale)
        XCTAssertEqual(model.mark(of: "A1"), .done(unclaimed: false))
    }

    func testAChapterIsAskedForAgainOnlyUnderAnotherTag() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        let model = await loaded()
        XCTAssertEqual(model.details(of: "A1"), .loading)
        await model.openChapter("C1")
        guard case .content(let detail) = model.details(of: "A1") else { return XCTFail() }
        XCTAssertEqual(detail.tasks.count, 1)
        await model.openChapter("C1")
        server.reply("GET", "state", 304)
        await model.refresh()
        XCTAssertEqual(count("quests/chapter/C1"), 1)

        // The open chapter is asked again along with the book, with its own etag.
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        server.reply("GET", "C1", 304)
        await model.refresh()
        XCTAssertEqual(count("quests/chapter/C1"), 2)
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"c1\"")
        guard case .content = model.details(of: "A1") else { return XCTFail() }
        await model.openChapter("C1")
        XCTAssertEqual(count("quests/chapter/C1"), 2)
    }

    func testAChapterThatIsNotOpenIsAskedForWhenItIsOpened() async {
        reply(
            book: Make.book([
                Make.chapter("C1", [Make.quest("A1")]), Make.chapter("C2", [Make.quest("B1")]),
            ]))
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        server.reply("GET", "C2", 200, Make.details("C2", ["B1"]), etag: "\"c2\"")
        let model = await loaded()
        await model.openChapter("C1")
        await model.openChapter("C2")

        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        await model.refresh()
        XCTAssertEqual(count("quests/chapter/C1"), 1)
        XCTAssertEqual(count("quests/chapter/C2"), 2)
        await model.openChapter("C1")
        XCTAssertEqual(count("quests/chapter/C1"), 2)
    }

    func testAChapterThatIsGoneAsksForTheBookAgain() async {
        server.reply("GET", "C1", 404, #"{"error":"no_chapter"}"#)
        let model = await loaded()
        server.reply("GET", "state", 304)
        server.reply("GET", "quests", 200, Make.book([Make.chapter("C2", [Make.quest("B1")])]), etag: "\"book2\"")
        await model.openChapter("C1")
        await model.settled()

        XCTAssertEqual(model.page, .ready)
        XCTAssertEqual(model.book?.chapters.map(\.id), ["C2"])
        XCTAssertEqual(count("quests"), 2)
        XCTAssertEqual(count("quests/chapter/C1"), 1)
    }

    func testAChapterStillInTheBookThatIsGoneIsNotAskedForForEver() async {
        server.reply("GET", "C1", 404, #"{"error":"no_chapter"}"#)
        let model = await loaded()
        await model.openChapter("C1")
        await model.settled()

        XCTAssertEqual(model.page, .ready)
        XCTAssertEqual(model.details(of: "A1"), .offline)
        XCTAssertEqual(count("quests"), 2)
        XCTAssertEqual(count("quests/chapter/C1"), 2)
    }

    func testWithoutQuestsThereAreNoneUntilTheServerHasThem() async {
        for code in ["no_quests", "not_found"] {
            server.reply("GET", "state", 404, #"{"error":"\#(code)"}"#)
            let model = await loaded()
            XCTAssertEqual(model.page, .none, code)
            reply(state: Make.state(open: ["A1"]))
            await model.refresh()
            XCTAssertEqual(model.page, .ready, code)

            server.reply("GET", "state", 404, #"{"error":"\#(code)"}"#)
            await model.refresh()
            XCTAssertEqual(model.page, .none, code)
            XCTAssertNil(model.book)
            XCTAssertEqual(model.open.count, 0)
            XCTAssertEqual(files, [], "what was kept is gone")
            model.discard()
        }
    }

    func testWhileTheServerReadsItIsAskedAgainAfterTwoSeconds() async {
        server.reply("GET", "state", 503, retryAfter: 2)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("wait") { ticks.durations == [.seconds(2)] }
        XCTAssertEqual(model.page, .loading)
        XCTAssertEqual(count("quests/state"), 1)

        reply(state: Make.state(open: ["A1"]))
        ticks.end()
        await waitFor("ready") { model.page == .ready && ticks.durations.count == 2 }
        XCTAssertEqual(ticks.durations.last, .seconds(30))

        server.reply("GET", "state", 503, retryAfter: 2)
        ticks.end()
        await waitFor("busy again") { ticks.durations.count == 3 }
        XCTAssertEqual(ticks.durations.last, .seconds(2))
        XCTAssertEqual(model.page, .ready)
        XCTAssertFalse(model.isStale)

        model.setVisible(false)
        ticks.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(count("quests/state"), 3)
    }

    /// What a proxy answers while the server behind it is down.
    func testA503WithoutATimeMeansThatTheServerIsOutOfReach() async {
        server.reply("GET", "state", 503)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("wait") { ticks.durations.count == 1 }
        XCTAssertEqual(ticks.durations, [.seconds(30)])
        XCTAssertEqual(model.page, .offline)

        reply(state: Make.state(open: ["A1"]))
        ticks.end()
        await waitFor("ready") { model.page == .ready && ticks.durations.count == 2 }
        server.reply("GET", "state", 503)
        ticks.end()
        await waitFor("down again") { ticks.durations.count == 3 }
        XCTAssertEqual(ticks.durations.last, .seconds(30))
        XCTAssertEqual(model.page, .ready)
        XCTAssertTrue(model.isStale)
    }

    func testAServerThatIsBusyWithoutEndIsOutOfReach() async {
        server.reply("GET", "state", 503, retryAfter: 2)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        for round in 1...QuestModel.busyLimit {
            await waitFor("round \(round)") { ticks.durations.count == round }
            XCTAssertEqual(ticks.durations.last, .seconds(2), "round \(round)")
            XCTAssertEqual(model.page, .loading, "round \(round)")
            ticks.end()
        }
        for round in 1...2 {
            await waitFor("given up \(round)") { ticks.durations.count == QuestModel.busyLimit + round }
            XCTAssertEqual(ticks.durations.last, .seconds(30))
            XCTAssertEqual(model.page, .offline)
            ticks.end()
        }
        // Then it is started, and at first really is busy.
        server.goOffline()
        await waitFor("off") { ticks.durations.count == QuestModel.busyLimit + 3 }
        ticks.end()
        await waitFor("still off") { ticks.durations.count == QuestModel.busyLimit + 4 }
        server.goOnline()
        ticks.end()
        await waitFor("busy") { ticks.durations.count == QuestModel.busyLimit + 5 }
        XCTAssertEqual(ticks.durations.last, .seconds(2))
        XCTAssertEqual(model.page, .loading)
        reply(state: Make.state(open: ["A1"]))
        ticks.end()
        await waitFor("ready") { model.page == .ready }
    }

    func testAChapterThatIsBusyWithoutEndIsOutOfReach() async {
        server.reply("GET", "C1", 503, retryAfter: 2)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("first") { ticks.durations.count == 1 }
        await model.openChapter("C1")
        // The first answer was that to opening it, the others those of the rounds after it.
        for round in 1...QuestModel.busyLimit {
            await waitFor("round \(round)") { ticks.durations.count == round + 1 }
            XCTAssertEqual(ticks.durations.last, .seconds(2), "round \(round)")
            XCTAssertEqual(model.details(of: "A1"), .loading, "round \(round)")
            ticks.end()
        }
        await waitFor("given up") { ticks.durations.count == QuestModel.busyLimit + 2 }
        XCTAssertEqual(ticks.durations.last, .seconds(30))
        XCTAssertEqual(model.details(of: "A1"), .offline)
        XCTAssertEqual(model.page, .ready)

        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]))
        ticks.end()
        await waitFor("there") { model.details(of: "A1") != .offline }
    }

    func testAsksOnlyWhileTheTabAndTheAppAreInFront() async {
        let model = model()
        model.setVisible(true)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.requests.count, 0)

        model.setActive(true)
        await waitFor("first") { ticks.durations == [.seconds(30)] }
        XCTAssertEqual(count("quests/state"), 1)
        ticks.end()
        await waitFor("second") { count("quests/state") == 2 && ticks.durations.count == 2 }

        model.setActive(false)
        ticks.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(count("quests/state"), 2)

        model.setActive(true)
        await waitFor("back") { count("quests/state") == 3 && ticks.durations.count == 3 }

        model.setVisible(false)
        ticks.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(count("quests/state"), 3)
        model.setVisible(true)
        await waitFor("tab again") { count("quests/state") == 4 }
    }

    func testARefreshDuringAQuestionSendsNoSecondOne() async {
        let model = model()
        server.hold("GET")
        model.setActive(true)
        model.setVisible(true)
        await waitFor("asked") { count("quests/state") == 1 }
        var done = false
        let refresh = Task {
            await model.refresh()
            done = true
        }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(done, "waits for the answer")
        server.release()
        await refresh.value
        XCTAssertEqual(count("quests/state"), 1)
        XCTAssertEqual(model.page, .ready)
    }

    func testComingBackDuringAnOldQuestionAsksOnceMoreAfterIt() async {
        let model = model()
        server.hold("GET")
        model.setActive(true)
        model.setVisible(true)
        await waitFor("asked") { count("quests/state") == 1 }
        model.setActive(false)
        model.setActive(true)
        server.release()
        await waitFor("again") { count("quests/state") == 2 }
    }

    func testARefusedDeviceStopsAskingAndKeepsThePage() async {
        for status in [401, 403] {
            reply(state: Make.state(open: ["A1"]))
            let model = model()
            await model.refresh()
            server.reply("GET", "state", status)
            await model.refresh()
            let asked = count("quests/state")
            await model.refresh()
            await model.openChapter("C1")
            XCTAssertEqual(count("quests/state"), asked, "\(status)")
            XCTAssertEqual(count("quests/chapter/C1"), 0, "\(status)")
            XCTAssertEqual(model.page, .ready)
            XCTAssertEqual(model.open.count, 1)
            model.discard()
        }
    }

    // MARK: Kept on the phone

    func testOutOfReachTheLastOnesAreShown() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        let first = await loaded()
        await first.openChapter("C1")
        first.discard()

        server.goOffline()
        let model = await loaded()
        XCTAssertEqual(model.page, .ready)
        XCTAssertTrue(model.isStale)
        XCTAssertEqual(model.open.count, 1)
        await model.openChapter("C1")
        guard case .content = model.details(of: "A1") else { return XCTFail() }
    }

    func testWhatIsKeptSaysWhenTheServerLastSaidIt() async throws {
        let first = await loaded()
        XCTAssertEqual(try XCTUnwrap(first.asOf).timeIntervalSinceNow, 0, accuracy: 60)
        first.discard()
        let file = folder.appending(path: "state").path
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file)

        server.goOffline()
        let second = await loaded()
        XCTAssertEqual(try XCTUnwrap(second.asOf).timeIntervalSince(old), 0, accuracy: 1)
        // The same answer again is news too.
        server.goOnline()
        server.reply("GET", "state", 304)
        await second.refresh()
        XCTAssertEqual(try XCTUnwrap(second.asOf).timeIntervalSinceNow, 0, accuracy: 60)
        second.discard()

        server.goOffline()
        let third = await loaded()
        XCTAssertEqual(try XCTUnwrap(third.asOf).timeIntervalSinceNow, 0, accuracy: 60)
    }

    func testOutOfReachWithNothingKeptSaysSo() async {
        server.goOffline()
        let model = await loaded()
        XCTAssertEqual(model.page, .offline)
        XCTAssertFalse(model.isStale)
    }

    func testAChapterNeverOpenedCannotBeReadOutOfReach() async {
        let model = await loaded()
        server.goOffline()
        await model.openChapter("C1")
        XCTAssertEqual(model.details(of: "A1"), .offline)
        server.goOnline()
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]))
        await model.refresh()
        guard case .content = model.details(of: "A1") else { return XCTFail() }
    }

    func testABrokenCacheIsNoCacheAndIsFilledAgain() async throws {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        let first = await loaded()
        await first.openChapter("C1")
        first.discard()
        let kept = files.filter { !$0.hasPrefix("icons") }
        XCTAssertEqual(kept.count, 3, "\(kept)")

        for name in kept {
            let file = folder.appending(path: name)
            let original = try Data(contentsOf: file)
            for broken in [Data(), Data("{\"book\":1}".utf8), original.prefix(original.count / 2)] {
                try broken.write(to: file)
                let before = server.requests.count
                let model = await loaded()
                await model.openChapter("C1")
                XCTAssertEqual(model.page, .ready, name)
                guard case .content = model.details(of: "A1") else { return XCTFail(name) }
                let path = name == "book" ? "quests" : name == "state" ? "quests/state" : "quests/chapter/C1"
                let again = server.requests.dropFirst(before).filter {
                    $0.url?.path.hasSuffix("/api/v1/" + path) == true
                }
                XCTAssertEqual(again.count, 1, name)
                XCTAssertNil(again.first?.value(forHTTPHeaderField: "If-None-Match"), name)
                model.discard()
            }
        }
    }

    func testTheCacheOfAnotherLanguageIsNotUsed() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        let first = await loaded(language: "en")
        await first.openChapter("C1")
        first.discard()

        let before = server.requests.count
        let model = await loaded(language: "zh-Hant")
        await model.openChapter("C1")
        let again = server.requests.dropFirst(before)
        XCTAssertEqual(again.count, 3)
        XCTAssertTrue(again.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        XCTAssertTrue(again.allSatisfy { $0.url?.query == "lang=zh-Hant" })
    }

    func testAnswersThatComeAfterTheModelIsDiscardedChangeNothing() async {
        for part in ["quests/state", "quests?", "quests/chapter", "quests/icons"] {
            let icon = hexName(1)
            reply(
                book: Make.book([Make.chapter("C1", [Make.quest("A1", icon: icon)])]),
                state: Make.state(open: ["A1"]))
            server.reply("GET", "C1", 200, Make.details("C1", ["A1"]))
            server.reply("POST", "icons", 200, Make.icons([icon: Make.png(8, 8)]))
            server.hold(matching: part)
            let before = server.requests.count
            let model = model()
            let work = Task {
                await model.refresh()
                await model.openChapter("C1")
                await model.settled()
            }
            await waitFor(part) {
                server.requests.dropFirst(before).contains { $0.url!.absoluteString.contains(part) }
            }
            let page = model.page
            model.discard()
            try? FileManager.default.removeItem(at: folder)
            server.release()
            await work.value
            await model.settled()
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), part)
            XCTAssertEqual(model.page, page, part)
            if part == "quests/icons" { XCTAssertNil(model.picture(icon), part) }
        }
    }

    func testAHostileChapterIdIsNeitherAskedForNorAFileName() async {
        reply(
            book: Make.book([
                Make.chapter("../../out", [Make.quest("A1")]), Make.chapter("ab", [Make.quest("B1")]),
                Make.chapter("AB", [Make.quest("C1")]),
            ]))
        server.reply("GET", "ab", 200, Make.details("ab", ["B1"]))
        server.reply("GET", "AB", 200, Make.details("AB", ["C1"]))
        let model = await loaded()
        await model.openChapter("../../out")
        await model.openChapter("ab")
        await model.openChapter("AB")
        model.discard()

        XCTAssertEqual(model.details(of: "A1"), .offline)
        XCTAssertFalse(asked.contains { $0.contains("out") })
        let chapters = files.filter { $0.hasPrefix("chapter") }
        XCTAssertEqual(chapters.count, 2)
        // A file system that does not tell cases apart still keeps both.
        XCTAssertEqual(Set(chapters.map { $0.lowercased() }).count, 2, "\(chapters)")
    }

    // MARK: Pictures

    func testPicturesAreAskedForInBatchesAndOnlyOnce() async {
        let names = (0..<150).map(hexName)
        let server = server
        server.reply("POST", "icons", 200, Make.icons(Dictionary(uniqueKeysWithValues: names.map { ($0, Make.png(8, 8)) })))
        let model = await loaded()
        server.hold("POST")
        model.needIcons(names + names)
        await waitFor("first batch") { server.requests("POST", "icons").count == 1 }
        model.needIcons(names)
        server.release()
        await model.settled()

        let batches = server.requests("POST", "icons").map(sentNames)
        XCTAssertEqual(batches.map(\.count), [64, 64, 22])
        XCTAssertEqual(Set(batches.flatMap { $0 }), Set(names))
        XCTAssertTrue(names.allSatisfy { model.picture($0) != nil })
        model.needIcons(names)
        await model.settled()
        XCTAssertEqual(server.requests("POST", "icons").count, 3)
    }

    private func sentNames(_ request: URLRequest) -> [String] {
        let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: [String]]
        return body?["icons"] ?? []
    }

    func testAPictureTheServerDoesNotKnowIsNotAskedForUntilTheBookChanges() async {
        server.reply("POST", "icons", 200, Make.icons([:]))
        let model = await loaded()
        model.needIcons([hexName(1)])
        await model.settled()
        model.needIcons([hexName(1)])
        await model.settled()
        XCTAssertEqual(server.requests("POST", "icons").count, 1)

        reply(state: Make.state("tag2"))
        await model.refresh()
        model.needIcons([hexName(1)])
        await model.settled()
        XCTAssertEqual(server.requests("POST", "icons").count, 2)
    }

    func testAPictureThatDidNotArriveIsAskedForAgain() async {
        server.reply("POST", "icons", 500)
        let model = await loaded()
        model.needIcons([hexName(1)])
        await model.settled()
        server.reply("POST", "icons", 200, Make.icons([hexName(1): Make.png(8, 8)]))
        model.needIcons([hexName(1)])
        await model.settled()
        XCTAssertNotNil(model.picture(hexName(1)))
    }

    func testOnlySmallSquarePngsAreTaken() async {
        var pictures = [hexName(1): Make.png(64, 64), hexName(2): Make.png(1, 1)]
        pictures[hexName(3)] = Make.png(65, 65)
        pictures[hexName(4)] = Make.png(16, 8)
        pictures[hexName(5)] = Make.png(16, 16, padding: 64 * 1024)
        pictures[hexName(6)] = Data("not a picture".utf8)
        pictures[hexName(7)] = Make.png(16, 16).prefix(40)
        pictures[hexName(8)] = Make.png(0, 0)
        server.reply("POST", "icons", 200, Make.icons(pictures))
        let model = await loaded()
        model.needIcons(Array(pictures.keys) + ["../nothing", "", "xyz"])
        await model.settled()

        XCTAssertEqual(
            (1...8).filter { model.picture(hexName($0)) != nil }, [1, 2])
        XCTAssertEqual(files.filter { $0.hasPrefix("icons/") }.count, 2)
        XCTAssertEqual(server.requests("POST", "icons").map(sentNames).map(\.count), [8])
    }

    func testPicturesStayOnThePhoneWhileTheBookUsesThem() async {
        let used = hexName(1)
        let inChapter = hexName(2)
        let dropped = hexName(3)
        reply(
            book: Make.book([
                Make.chapter("C1", [Make.quest("A1", icon: used), Make.quest("A2", icon: dropped)])
            ]))
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"], icon: inChapter))
        server.reply(
            "POST", "icons", 200,
            Make.icons([used: Make.png(8, 8), inChapter: Make.png(9, 9), dropped: Make.png(10, 10)]))
        let first = await loaded()
        await first.openChapter("C1")
        first.needIcons([used, dropped])
        await first.settled()
        XCTAssertNotNil(first.picture(inChapter), "asked for with the chapter")
        first.discard()

        server.goOffline()
        let offline = await loaded()
        offline.needIcons([used, inChapter, dropped])
        await offline.settled()
        XCTAssertTrue([used, inChapter, dropped].allSatisfy { offline.picture($0) != nil })
        offline.discard()

        server.goOnline()
        reply(
            book: Make.book([Make.chapter("C1", [Make.quest("A1", icon: used)])]),
            state: Make.state("tag2"))
        await loaded().discard()
        XCTAssertEqual(files.filter { $0.hasPrefix("icons/") }.count, 2, "\(files)")
    }

    func testTheNumberOfPicturesInMemoryIsBounded() async {
        let names = (0..<QuestModel.pictureLimit + 10).map(hexName)
        let picture = Make.png(8, 8)
        server.reply("POST", "icons", 200, Make.icons(Dictionary(uniqueKeysWithValues: names.map { ($0, picture) })))
        let model = await loaded()
        model.needIcons(names)
        await model.settled()
        XCTAssertEqual(names.filter { model.picture($0) != nil }.count, QuestModel.pictureLimit)
        XCTAssertNil(model.picture(names[0]))
        // From the phone, without the server.
        model.needIcons([names[0]])
        let asked = server.requests("POST", "icons").count
        await model.settled()
        XCTAssertNotNil(model.picture(names[0]))
        XCTAssertEqual(server.requests("POST", "icons").count, asked)
    }

    // MARK: Files and memory that differ

    /// A write that fails leaves the old file, which is what putting the old bytes back does.
    func testABookThatCouldNotBeWrittenIsNotStampedAsNewer() async throws {
        let model = await loaded()
        let file = folder.appending(path: "book")
        let old = try Data(contentsOf: file)
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 200, Make.book([Make.chapter("C9", [Make.quest("Q")])]), etag: "\"book2\"")
        await model.refresh()
        try old.write(to: file)
        reply(state: Make.state("tag3"))
        server.reply("GET", "quests", 304)
        await model.refresh()
        model.discard()

        let before = server.requests.count
        let next = await loaded()
        let again = server.requests.dropFirst(before).first { $0.url?.path.hasSuffix("/api/v1/quests") == true }
        XCTAssertEqual(again?.value(forHTTPHeaderField: "If-None-Match"), "\"book1\"")
        next.discard()
    }

    func testAChapterThatCouldNotBeWrittenIsNotStampedAsNewer() async throws {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        let model = await loaded()
        await model.openChapter("C1")
        let file = folder.appending(path: "chapter-4331")
        let old = try Data(contentsOf: file)
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        server.reply("GET", "C1", 200, Make.details("C1", ["A1", "A2"]), etag: "\"c2\"")
        await model.refresh()
        try old.write(to: file)
        reply(state: Make.state("tag3"))
        server.reply("GET", "C1", 304)
        await model.refresh()
        model.discard()

        let before = server.requests.count
        let next = await loaded()
        await next.openChapter("C1")
        let again = server.requests.dropFirst(before).first { $0.url?.path.hasSuffix("/chapter/C1") == true }
        XCTAssertEqual(again?.value(forHTTPHeaderField: "If-None-Match"), "\"c1\"")
    }

    func testAClosedStoreWritesNothing() async {
        let store = QuestStore(folder: folder)
        store.close()
        await store.keepBook(Data(simpleBook.utf8), etag: "\"book1\"", tag: "tag1", language: "en")
        _ = await store.keepPicture(Make.png(8, 8), hexName(1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAConfirmedFileGetsTheNewTag() async {
        let store = QuestStore(folder: folder)
        let details = Data(Make.details("C1", ["A1"]).utf8)
        await store.keepChapter("C1", details, etag: "\"c1\"", tag: "tag1", language: "en")
        await store.confirmChapter("C1", tag: "tag2", etag: "\"c1\"", language: "en")
        let confirmed = await store.chapter("C1", language: "en")
        XCTAssertEqual(confirmed?.tag, "tag2")
    }

    // MARK: Out of sight

    func testPicturesStopBetweenBatchesWhileTheTabOrTheAppIsAway() async {
        let names = (0..<150).map(hexName)
        server.reply(
            "POST", "icons", 200,
            Make.icons(Dictionary(uniqueKeysWithValues: names.map { ($0, Make.png(8, 8)) })))
        for away in [{ (model: QuestModel, gone: Bool) in model.setVisible(!gone) },
            { model, gone in model.setActive(!gone) }]
        {
            let before = server.requests("POST", "icons").count
            let model = model(folder: temporaryFolder())
            model.setActive(true)
            model.setVisible(true)
            await model.refresh()
            server.hold("POST")
            model.needIcons(names)
            await waitFor("first batch") { server.requests("POST", "icons").count == before + 1 }
            away(model, true)
            server.release()
            await model.settled()
            XCTAssertEqual(server.requests("POST", "icons").count, before + 1)
            away(model, false)
            await waitFor("the rest") { names.allSatisfy { model.picture($0) != nil } }
            XCTAssertEqual(server.requests("POST", "icons").count, before + 3)
            model.discard()
        }
    }

    func testARoundThatEndsAfterLeavingAsksForNoPictures() async {
        server.reply("POST", "icons", 500)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await model.refresh()
        model.needIcons([hexName(1)])
        await model.settled()
        server.reply("POST", "icons", 200, Make.icons([hexName(1): Make.png(8, 8)]))
        server.hold(matching: "quests/state")
        let round = Task { await model.refresh() }
        await waitFor("asked") { count("quests/state") == 2 }
        model.setVisible(false)
        server.release()
        await round.value
        await model.settled()
        XCTAssertEqual(server.requests("POST", "icons").count, 1)
        model.setVisible(true)
        await waitFor("back") { model.picture(hexName(1)) != nil }
    }

    func testAPictureUnknownBeforeIsAskedForAgainByTheModelWhenTheBookChanges() async {
        server.reply("POST", "icons", 200, Make.icons([:]))
        let model = await loaded()
        model.needIcons([hexName(1)])
        await model.settled()
        server.reply("POST", "icons", 200, Make.icons([hexName(1): Make.png(8, 8)]))
        reply(state: Make.state("tag2"))
        await model.refresh()
        await model.settled()
        XCTAssertNotNil(model.picture(hexName(1)))
    }

    func testAChapterStillBeingReadIsAskedForSoonWithNoRoundUnderWayAndNotAfterLeaving() async {
        server.reply("GET", "C1", 503, retryAfter: 2)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("first") { ticks.durations == [.seconds(30)] }
        await model.settled()
        await model.openChapter("C1")
        await waitFor("soon") { ticks.durations == [.seconds(30), .seconds(2)] }
        ticks.end()
        await waitFor("again") { count("quests/chapter/C1") == 2 && ticks.durations.count == 3 }
        XCTAssertEqual(ticks.durations.last, .seconds(2))
        model.setVisible(false)
        ticks.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(count("quests/chapter/C1"), 2)
    }

    func testAFileOfAnotherLanguageDoesNotGetTheNewTag() async {
        let store = QuestStore(folder: folder)
        let details = Data(Make.details("C1", ["A1"]).utf8)
        await store.keepChapter("C1", details, etag: "\"c1\"", tag: "tag1", language: "en")
        await store.confirmChapter("C1", tag: "tag2", etag: "\"c1\"", language: "zh-Hant")
        let kept = await store.chapter("C1", language: "en")
        XCTAssertEqual(kept?.tag, "tag1")
    }

    // MARK: Pictures of what is on screen

    func testTheOpenChapterGetsThePicturesANewBookBrings() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]))
        server.reply("POST", "icons", 200, Make.icons([hexName(1): Make.png(8, 8)]))
        let model = await loaded()
        await model.openChapter("C1")
        reply(
            book: Make.book([Make.chapter("C1", [Make.quest("A1", icon: hexName(1))])]),
            state: Make.state("tag2"))
        await model.refresh()
        await model.settled()
        XCTAssertNotNil(model.picture(hexName(1)))
    }

    func testPicturesOfTheOpenChapterThatFailedAreAskedForAgain() async {
        let onMap = hexName(1)
        let ofTask = hexName(2)
        reply(book: Make.book([Make.chapter("C1", [Make.quest("A1", icon: onMap)])]))
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"], icon: ofTask))
        server.reply("POST", "icons", 503)
        let model = await loaded()
        await model.openChapter("C1")
        await model.settled()
        server.reply("POST", "icons", 200, Make.icons([onMap: Make.png(8, 8), ofTask: Make.png(9, 9)]))
        server.reply("GET", "state", 304)
        await model.refresh()
        await model.settled()
        XCTAssertNotNil(model.picture(onMap))
        XCTAssertNotNil(model.picture(ofTask))
    }

    /// The lists ask once; the model sees to the rest.
    func testPicturesAListAskedForAreTriedAgainByTheModel() async {
        server.reply("POST", "icons", 500)
        let model = await loaded()
        model.needIcons([hexName(1)])
        await model.settled()
        server.reply("POST", "icons", 200, Make.icons([hexName(1): Make.png(8, 8)]))
        server.reply("GET", "state", 304)
        await model.refresh()
        await model.settled()
        XCTAssertNotNil(model.picture(hexName(1)))
    }

    func testAnOlderKeptChapterShowsItsPicturesOutOfReach() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"], icon: hexName(2)), etag: "\"c1\"")
        server.reply("POST", "icons", 200, Make.icons([hexName(2): Make.png(9, 9)]))
        let first = await loaded()
        await first.openChapter("C1")
        await first.settled()
        first.discard()
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        await loaded().discard()

        server.goOffline()
        let model = await loaded()
        await model.openChapter("C1")
        await model.settled()
        XCTAssertNotNil(model.picture(hexName(2)))
    }

    // MARK: Odd moments and odd answers

    func testAChapterStillBeingReadIsAskedForSoonAlsoDuringARound() async {
        reply(
            book: Make.book([
                Make.chapter("C1", [Make.quest("A1")]), Make.chapter("C2", [Make.quest("B1")]),
            ]))
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]), etag: "\"c1\"")
        server.reply("GET", "C2", 503, retryAfter: 2)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("first") { ticks.durations.count == 1 }
        await model.openChapter("C1")
        reply(state: Make.state("tag2"))
        server.reply("GET", "quests", 304)
        server.hold(matching: "chapter/C1")
        ticks.end()
        await waitFor("round on C1") { count("quests/chapter/C1") == 2 }
        await model.openChapter("C2")
        server.release()
        await waitFor("next wait") { ticks.durations.count >= 2 }
        await model.settled()
        XCTAssertEqual(ticks.durations.last, .seconds(2))
    }

    func testAQuestTheConfirmedChapterDoesNotSpeakOfIsNotLoadingForEver() async {
        server.reply("GET", "C1", 200, Make.details("C1", ["A1"]))
        let model = await loaded()
        await model.openChapter("C1")
        XCTAssertEqual(model.details(of: "A2"), .offline)
    }

    func testAGroupWithoutAnIdIsNoGroup() async {
        reply(
            book: Make.book(
                [Make.chapter("C1", [Make.quest("A1")]), Make.chapter("C2", group: "", [])], groups: [""]))
        let model = await loaded()
        XCTAssertEqual(model.chapters.map(\.group?.id), [nil])
        XCTAssertEqual(model.chapters.flatMap { $0.chapters.map(\.id) }, ["C1", "C2"])
    }

    // MARK: Where a chapter was looked at

    func testThePlaceIsKeptForEachServer() async {
        let model = await loaded()
        let place = QuestPlace(chapter: "C1", x: 1.5, y: -2, unit: 40)
        model.place = place
        XCTAssertEqual(model.place, place)
        let again = await loaded()
        XCTAssertEqual(again.place, place)
        let other = self.model(folder: temporaryFolder(), placeKey: "quests.place.two")
        await other.refresh()
        XCTAssertNil(other.place)
    }

    func testAPlaceThatCannotBeIsNone() async {
        let model = await loaded()
        model.place = QuestPlace(chapter: "gone", x: 0, y: 0, unit: 1)
        XCTAssertNil(model.place)
        for (x, y, unit) in [(Double.nan, 0, 1), (0, .infinity, 1), (0, 0, .nan), (0, 0, 0)] {
            model.place = QuestPlace(chapter: "C1", x: x, y: y, unit: unit)
            XCTAssertNil(model.place)
        }
        // As kept by something else than this app.
        defaults.set(["chapter": "C1", "x": Double.nan, "y": 0, "unit": 1], forKey: "quests.place.one")
        let next = await loaded()
        XCTAssertNil(next.place)
    }

    // MARK: The demo

    func testTheDemoSendsAndWritesNothing() async {
        let demo = DemoServer(language: "en")
        let model = QuestModel(
            client: APIClient(baseURL: demo.server.address, token: DemoServer.token, transport: demo),
            language: "en", store: nil, placeKey: nil, defaults: defaults)
        await model.refresh()
        XCTAssertEqual(model.page, .ready)
        model.place = QuestPlace(chapter: "D1", x: 0, y: 0, unit: 1)
        XCTAssertEqual(model.place?.chapter, "D1", "for as long as the app runs")
        await model.openChapter("D1")
        model.needIcons([hexName(1)])
        await model.settled()
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("quests.") }, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}

/// The quests of the server on screen.
@MainActor
final class QuestServerTests: XCTestCase {
    private let server = FakeServer()
    private let tokens = MemoryTokenStore()
    private var directory: URL!
    private let id = UUID(uuidString: Fixtures.serverID)!

    override func setUp() async throws {
        directory = temporaryFolder()
        server.reply("DELETE", "device", 204)
        server.reply("GET", "state", 200, Make.state(open: ["A1"]))
        server.reply("GET", "quests", 200, Make.book([Make.chapter("C1", [Make.quest("A1")])]))
    }

    private func store() -> ServerStore {
        ServerStore(directory: directory, tokens: tokens, makeTransport: server.transport)
    }

    private func pair(_ store: ServerStore, player: Player = Fixtures.alex) async throws {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "t-\(player.name)", player: player))
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
    }

    private var folder: URL { directory.appending(path: "quests-\(Fixtures.serverID)") }
    private var kept: Bool { FileManager.default.fileExists(atPath: folder.path) }
    private let placeKey = "quests.place.\(Fixtures.serverID)"

    private func paired() async throws -> ServerStore {
        let store = store()
        XCTAssertNil(store.quests)
        try await pair(store)
        await store.quests?.refresh()
        XCTAssertEqual(store.quests?.page, .ready)
        XCTAssertTrue(kept)
        store.quests?.place = QuestPlace(chapter: "C1", x: 0, y: 0, unit: 1)
        XCTAssertNotNil(UserDefaults.standard.object(forKey: placeKey))
        return store
    }

    func testRemovingAServerDeletesItsQuestsAndNothingBringsThemBack() async throws {
        let store = try await paired()
        let model = try XCTUnwrap(store.quests)
        server.hold("GET")
        server.reply("GET", "state", 200, Make.state("tag2"))
        let late = Task { await model.refresh() }
        await waitFor("asked") { server.requests("GET", "state").count == 2 }
        await store.remove(id)
        server.release()
        await late.value

        XCTAssertNil(store.quests)
        XCTAssertFalse(kept)
        XCTAssertNil(UserDefaults.standard.object(forKey: placeKey))
    }

    func testPairingAsAnotherPlayerDeletesTheQuests() async throws {
        let store = try await paired()
        let old = store.quests
        server.goOffline()
        server.goOnline()
        server.reply("GET", "state", 500)
        try await pair(store, player: Fixtures.sam)
        await store.quests?.refresh()

        XCTAssertFalse(old === store.quests)
        XCTAssertEqual(store.quests?.page, .offline)
        XCTAssertEqual(store.quests?.open.count, 0)
    }

    func testPairingAgainAsTheSamePlayerKeepsTheQuests() async throws {
        let store = try await paired()
        let old = store.quests
        server.reply("GET", "state", 500)
        try await pair(store)
        await store.quests?.refresh()

        XCTAssertFalse(old === store.quests)
        XCTAssertEqual(store.quests?.page, .ready)
        XCTAssertEqual(store.quests?.open.count, 1)
        await store.remove(id)
    }

    func testTheDemoHasItsOwnQuestsAndKeepsNothing() async throws {
        let store = store()
        store.enterDemo(language: "en")
        await store.quests?.refresh()
        XCTAssertEqual(store.quests?.page, .ready)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        store.leaveDemo()
        XCTAssertNil(store.quests)
    }
}
