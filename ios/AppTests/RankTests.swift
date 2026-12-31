import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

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

/// An answer with one row in each list, told apart by its time.
private func answer(_ active: Int, before: Int? = nil) -> String {
    let older = before.map { #","before":\#($0)"# } ?? ""
    let row =
        #"{"rank":1,"player":{"uuid":"\#(Fixtures.alex.uuid)","name":"Alex"},"active":\#(active),"afk":0\#(older)}"#
    return #"{"podium":[\#(row)],"today":[\#(row)],"week":[\#(row)],"month":[\#(row)],"all":[\#(row)]}"#
}

private let oldMod = #"{"error":"not_found"}"#

@MainActor
final class RankModelTests: XCTestCase {
    private let server = FakeServer()
    private let clock = TestClock()
    private let ticks = Ticks()
    private var directory: URL!
    private let id = UUID(uuidString: Fixtures.serverID)!

    override func setUp() async throws {
        directory = temporaryFolder()
        server.reply("GET", "playtime", 200, answer(100))
    }

    private var file: URL { directory.appending(path: "playtime-\(Fixtures.serverID).json") }
    private var kept: Bool { FileManager.default.fileExists(atPath: file.path) }
    private var asked: Int { server.requests("GET", "playtime").count }

    private func model(store: Bool = true) -> RankModel {
        let client = APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in })
        let model = RankModel(
            client: client, store: store ? RankStore(directory: directory, server: id) : nil,
            now: { [clock] in clock.now })
        model.pause = { [ticks] in try await ticks.pause($0) }
        return model
    }

    /// Gives what was cancelled or ended the time to ask, if it were to.
    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    func testNothingIsAvailableBeforeTheServerAnswers() async {
        let model = model()
        XCTAssertFalse(model.available)
        XCTAssertNil(model.times)
        server.hold()
        let first = Task { await model.refresh() }
        await waitFor("asked") { asked == 1 }
        XCTAssertFalse(model.available)
        server.release()
        await first.value
        XCTAssertTrue(model.available)
        XCTAssertEqual(model.times?.week.first?.active, 100)
    }

    func testAnAnswerIsKeptAndShownAfterARestartWithoutTheServer() async {
        await model().refresh()
        XCTAssertTrue(kept)
        server.goOffline()
        let again = model()
        XCTAssertTrue(again.available)
        XCTAssertEqual(again.times?.all.first?.active, 100)
        await again.refresh()
        XCTAssertEqual(asked, 2, "what was kept does not count as just asked")
        XCTAssertEqual(again.times?.all.first?.active, 100)
    }

    func testTheListSaysWhenItWasLastTold() async throws {
        let model = model()
        XCTAssertNil(model.updated)
        await model.refresh()
        XCTAssertEqual(model.updated, clock.now)
        clock.advance(61)
        server.goOffline()
        await model.refresh()
        XCTAssertEqual(model.updated, clock.now.addingTimeInterval(-61), "a failure is no news")
        // After a restart, when the file was written.
        let written = Date(timeIntervalSince1970: 1_790_000_000)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)
        let again = self.model()
        XCTAssertEqual(try XCTUnwrap(again.updated).timeIntervalSince(written), 0, accuracy: 1)
    }

    func testAnOldModLeavesNoTime() async {
        let model = model()
        await model.refresh()
        clock.advance(61)
        server.reply("GET", "playtime", 404, oldMod)
        await model.refresh()
        XCTAssertNil(model.updated)
    }

    func testAModelWithoutAStoreKeepsNothing() async {
        let model = model(store: false)
        await model.refresh()
        XCTAssertTrue(model.available)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testABrokenFileCountsAsNone() async throws {
        try Data("not json".utf8).write(to: file)
        let model = model()
        XCTAssertFalse(model.available)
        XCTAssertNil(model.times)
        await model.refresh()
        XCTAssertEqual(self.model().times?.today.first?.active, 100)
    }

    func testHugeNumbersDoNotTrap() async {
        server.reply("GET", "playtime", 200, answer(Int.max, before: Int.max))
        let model = model()
        await model.refresh()
        XCTAssertEqual(model.times?.all.first?.counted, Int.max)
        XCTAssertEqual(self.model().times?.all.first?.counted, Int.max)
    }

    func testAnAnswerIsNotAskedForAgainWithinAMinute() async {
        let model = model()
        await model.refresh()
        clock.advance(59)
        await model.refresh()
        XCTAssertEqual(asked, 1)
        clock.advance(1)
        await model.refresh()
        XCTAssertEqual(asked, 2)
    }

    func testAClockTurnedBackMakesAnAnswerOld() async {
        let model = model()
        await model.refresh()
        clock.advance(-10)
        await model.refresh()
        XCTAssertEqual(asked, 2)
    }

    func testAFailureKeepsTheLastAndCanBeAskedAgainAtOnce() async {
        let model = model()
        await model.refresh()
        clock.advance(60)
        server.goOffline()
        await model.refresh()
        server.goOnline()
        for (status, body) in [(500, ""), (502, ""), (200, "{}"), (429, "")] {
            server.reply("GET", "playtime", status, body)
            await model.refresh()
            XCTAssertEqual(model.times?.week.first?.active, 100, "\(status)")
            XCTAssertTrue(model.available, "\(status)")
        }
        XCTAssertEqual(asked, 6)
        XCTAssertTrue(kept)
        server.reply("GET", "playtime", 200, answer(200))
        await model.refresh()
        XCTAssertEqual(model.times?.week.first?.active, 200)
    }

    func testTwoAsksAtOnceSendOneQuestion() async {
        let model = model()
        server.hold()
        let first = Task { await model.refresh() }
        await waitFor("asked") { asked == 1 }
        var done = false
        let second = Task {
            await model.refresh()
            done = true
        }
        await settle()
        XCTAssertFalse(done, "it waits for the same answer")
        XCTAssertEqual(asked, 1)
        server.release()
        await first.value
        await second.value
        XCTAssertEqual(asked, 1)
    }

    func testAnOldModShowsNothingAndForgetsWhatWasKept() async {
        let model = model()
        await model.refresh()
        clock.advance(60)
        server.reply("GET", "playtime", 404, oldMod)
        await model.refresh()
        XCTAssertNil(model.times)
        XCTAssertFalse(model.available)
        XCTAssertFalse(kept)

        // The owner of the server updates the mod.
        server.reply("GET", "playtime", 200, answer(300))
        await model.refresh()
        XCTAssertEqual(asked, 3, "an old mod can be asked again at once")
        XCTAssertTrue(model.available)
        XCTAssertEqual(model.times?.month.first?.active, 300)
        XCTAssertTrue(kept)
    }

    func testADeviceThatIsTurnedAwayIsNotAskedUntilTheAppComesBack() async {
        for status in [401, 403] {
            let model = model()
            model.setActive(true)
            server.reply("GET", "playtime", 200, answer(100))
            await model.refresh()
            clock.advance(60)
            let before = asked
            server.reply("GET", "playtime", status)
            await model.refresh()
            await model.refresh()
            model.setActive(true)
            await model.refresh()
            XCTAssertEqual(asked, before + 1, "\(status)")
            XCTAssertEqual(model.times?.week.first?.active, 100)
            XCTAssertTrue(model.available)
            model.setActive(false)
            model.setActive(true)
            await model.refresh()
            XCTAssertEqual(asked, before + 2, "\(status)")
        }
    }

    func testAnOpenListAsksEveryMinute() async {
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("the first wait") { ticks.durations == [.seconds(60)] }
        XCTAssertEqual(asked, 1)
        clock.advance(60)
        ticks.end()
        await waitFor("asked again") { asked == 2 && ticks.durations == [.seconds(60), .seconds(60)] }
        model.setVisible(false)
    }

    func testAnOpenListWaitsOutTheRestOfTheMinute() async {
        let model = model()
        model.setActive(true)
        await model.refresh()
        clock.advance(40)
        model.setVisible(true)
        await waitFor("the wait") { ticks.durations == [.seconds(20)] }
        XCTAssertEqual(asked, 1)
        clock.advance(20)
        ticks.end()
        await waitFor("asked") { asked == 2 }
        model.setVisible(false)
    }

    func testAnOpenListTriesAgainAMinuteAfterAFailure() async {
        server.reply("GET", "playtime", 500)
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("the wait") { ticks.durations == [.seconds(60)] }
        clock.advance(60)
        ticks.end()
        await waitFor("asked again") { asked == 2 && ticks.durations.count == 2 }
        XCTAssertEqual(ticks.durations.last, .seconds(60))
        model.setVisible(false)
    }

    func testAClosedListIsNotAskedAgain() async {
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("the wait") { ticks.durations.count == 1 }
        model.setVisible(false)
        clock.advance(120)
        ticks.end()
        await settle()
        XCTAssertEqual(asked, 1)
    }

    func testTheBackgroundStopsTheListAndComingBackGoesOn() async {
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("the wait") { ticks.durations.count == 1 }
        model.setActive(false)
        clock.advance(120)
        ticks.end()
        await settle()
        XCTAssertEqual(asked, 1)
        model.setActive(true)
        await waitFor("back") { asked == 2 && ticks.durations.count == 2 }
        model.setVisible(false)
    }

    func testAListOpenedInTheBackgroundAsksWhenTheAppComes() async {
        let model = model()
        model.setVisible(true)
        await settle()
        XCTAssertEqual(asked, 0)
        model.setActive(true)
        await waitFor("asked") { asked == 1 }
        model.setVisible(false)
    }

    func testADiscardedModelTakesNoAnswer() async {
        let model = model()
        server.hold()
        let late = Task { await model.refresh() }
        await waitFor("asked") { asked == 1 }
        model.discard()
        server.release()
        await late.value
        XCTAssertNil(model.times)
        XCTAssertFalse(model.available)
        XCTAssertFalse(kept)
    }

    func testAnOldModsAnswerAfterDiscardLeavesTheFile() async {
        let model = model()
        await model.refresh()
        clock.advance(60)
        server.reply("GET", "playtime", 404, oldMod)
        server.hold()
        let late = Task { await model.refresh() }
        await waitFor("asked") { asked == 2 }
        model.discard()
        server.release()
        await late.value
        XCTAssertTrue(model.available)
        XCTAssertTrue(kept)
    }

    func testADiscardedModelAsksNothing() async {
        let model = model()
        model.setActive(true)
        model.setVisible(true)
        await waitFor("the wait") { ticks.durations.count == 1 }
        model.discard()
        clock.advance(120)
        ticks.end()
        model.setActive(false)
        model.setActive(true)
        await model.refresh()
        await settle()
        XCTAssertEqual(asked, 1)
    }
}

@MainActor
final class RankServerTests: XCTestCase {
    private let server = FakeServer()
    private let tokens = MemoryTokenStore()
    private let clock = TestClock()
    private let ticks = Ticks()
    private var directory: URL!
    private let id = UUID(uuidString: Fixtures.serverID)!
    private let other = "1d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a11"
    private let elsewhere = URL(string: "https://b.example")!

    override func setUp() async throws {
        directory = temporaryFolder()
        server.reply("DELETE", "device", 204)
        server.reply("GET", "playtime", 200, answer(100))
    }

    private func store() -> ServerStore {
        ServerStore(
            directory: directory, tokens: tokens, makeTransport: server.transport,
            now: { [clock] in clock.now })
    }

    private func pair(_ store: ServerStore, player: Player = Fixtures.alex) async throws {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "t-\(player.name)", player: player))
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
    }

    private func pairSecond(_ store: ServerStore) async throws {
        server.reply(
            "POST", "pair", 200, Fixtures.pairResponse(token: "second", server: other), host: "b.example")
        try await store.pair(base: elsewhere, code: "ABCD2345", deviceName: "Test phone")
    }

    private func file(_ server: String = Fixtures.serverID) -> URL {
        directory.appending(path: "playtime-\(server).json")
    }
    private var kept: Bool { FileManager.default.fileExists(atPath: file().path) }
    private var asked: Int { server.requests("GET", "playtime").count }

    private func paired() async throws -> ServerStore {
        let store = store()
        XCTAssertNil(store.ranks)
        try await pair(store)
        await store.ranks?.refresh()
        XCTAssertEqual(store.ranks?.available, true)
        XCTAssertTrue(kept)
        return store
    }

    func testARestartShowsTheLastWithoutTheServer() async throws {
        _ = try await paired()
        server.goOffline()
        let again = store()
        XCTAssertEqual(again.ranks?.times?.week.first?.active, 100)
        XCTAssertEqual(again.ranks?.available, true)
    }

    func testRemovingAServerDeletesTheFileAndALateAnswerDoesNotBringItBack() async throws {
        let store = try await paired()
        let model = try XCTUnwrap(store.ranks)
        clock.advance(60)
        server.reply("GET", "playtime", 200, answer(200))
        server.hold("GET")
        let late = Task { await model.refresh() }
        await waitFor("asked") { asked == 2 }
        await store.remove(id)
        server.release()
        await late.value
        XCTAssertNil(store.ranks)
        XCTAssertFalse(kept)
        XCTAssertEqual(model.times?.week.first?.active, 100)
    }

    func testRemovingAServerThatIsNotOnScreenDeletesItsFile() async throws {
        let store = try await paired()
        try await pairSecond(store)
        XCTAssertTrue(kept)
        await store.remove(id)
        XCTAssertFalse(kept)
    }

    func testALateAnswerDoesNotReachTheNextServer() async throws {
        let store = try await paired()
        try await pairSecond(store)
        store.select(id)
        let first = try XCTUnwrap(store.ranks)
        clock.advance(60)
        server.reply("GET", "playtime", 200, answer(200))
        server.hold(matching: "a.example")
        let late = Task { await first.refresh() }
        await waitFor("asked") { asked == 2 }
        store.select(UUID(uuidString: other)!)
        let next = try XCTUnwrap(store.ranks)
        XCTAssertFalse(next === first)
        server.release()
        await late.value
        XCTAssertNil(next.times)
        XCTAssertFalse(next.available)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(other).path))
        XCTAssertEqual(first.times?.week.first?.active, 100)
        XCTAssertEqual(RankStore(directory: directory, server: id).read()?.week.first?.active, 100)
    }

    func testPairingAsAnotherPlayerDeletesTheFile() async throws {
        let store = try await paired()
        let old = store.ranks
        try await pair(store, player: Fixtures.sam)
        XCTAssertFalse(old === store.ranks)
        XCTAssertFalse(kept)
        XCTAssertNil(store.ranks?.times)
    }

    func testPairingAgainAsTheSamePlayerKeepsTheFile() async throws {
        let store = try await paired()
        let old = store.ranks
        try await pair(store)
        XCTAssertFalse(old === store.ranks)
        XCTAssertTrue(kept)
        XCTAssertEqual(store.ranks?.times?.week.first?.active, 100)
    }

    func testANewServerDoesNotShowWhatWasLeftUnderItsId() async throws {
        try Data(answer(5).utf8).write(to: file())
        let store = store()
        try await pair(store)
        XCTAssertFalse(kept)
        XCTAssertNil(store.ranks?.times)
    }

    func testTheStoreTellsTheModelWhereTheAppIs() async throws {
        server.reply("GET", "events", 200, Fixtures.page([]))
        let store = store()
        try await pair(store)
        let ranks = try XCTUnwrap(store.ranks)
        ranks.pause = { [ticks] in try await ticks.pause($0) }
        ranks.setVisible(true)
        store.setActive(true)
        await waitFor("asked") { asked == 1 && ticks.durations.count == 1 }
        store.setActive(false)
        clock.advance(120)
        ticks.end()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asked, 1)
    }

    func testAModelMadeWhileTheAppIsInFrontAsksForItsOpenList() async throws {
        server.reply("GET", "events", 200, Fixtures.page([]))
        let store = store()
        store.setActive(true)
        try await pair(store)
        let ranks = try XCTUnwrap(store.ranks)
        ranks.pause = { [ticks] in try await ticks.pause($0) }
        ranks.setVisible(true)
        await waitFor("asked") { asked == 1 }
        ranks.setVisible(false)
        store.setActive(false)
    }

    func testTheDemoHasARankingAndKeepsNothing() async throws {
        let store = store()
        store.setActive(true)
        store.enterDemo(language: "en")
        // The open list asks by itself, as it does on a real server.
        store.ranks?.setVisible(true)
        await waitFor("asked") { store.ranks?.available == true }
        XCTAssertEqual(store.ranks?.times?.podium.count, 3)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        store.leaveDemo()
        XCTAssertNil(store.ranks)
    }
}

/// What the catalog says, as the app would in each language.
private enum Catalog {
    static let table: [String: [String: String]] = {
        struct File: Decodable {
            struct Entry: Decodable { let localizations: [String: Localization]? }
            struct Localization: Decodable { let stringUnit: Unit? }
            struct Unit: Decodable { let value: String }
            let strings: [String: Entry]
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "App/Localizable.xcstrings")
        let file = try! JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        var table: [String: [String: String]] = [:]
        for (key, entry) in file.strings {
            for (language, text) in entry.localizations ?? [:] {
                table[language, default: [:]][key] = text.stringUnit?.value
            }
        }
        return table
    }()

    static func words(_ language: String) -> PlayTimeWords {
        PlayTimeWords { table[language]?[$0] ?? "no \($0)" }
    }
}

final class PlayTimeWordsTests: XCTestCase {
    func testHowATimeIsWritten() {
        let cases: [(Int, String, String)] = [
            (0, "0 分", "0 min"),
            (59, "0 分", "0 min"),
            (60, "1 分", "1 min"),
            (1259, "20 分", "20 min"),
            (3599, "59 分", "59 min"),
            (3600, "1 小時", "1 h"),
            (3659, "1 小時", "1 h"),
            (12000, "3 小時 20 分", "3 h 20 min"),
            (99 * 3600 + 59 * 60, "99 小時 59 分", "99 h 59 min"),
            (100 * 3600, "100 小時", "100 h"),
            (100 * 3600 + 30 * 60, "100 小時", "100 h"),
            (12345 * 3600, "12345 小時", "12345 h"),
            (-5, "0 分", "0 min"),
            (Int.min, "0 分", "0 min"),
        ]
        for (seconds, chinese, english) in cases {
            XCTAssertEqual(Catalog.words("zh-Hant").text(seconds), chinese, "\(seconds)")
            XCTAssertEqual(Catalog.words("en").text(seconds), english, "\(seconds)")
        }
        XCTAssertEqual(Catalog.words("en").text(Int.max), "\(Int.max / 3600) h")
    }
}

/// What the list makes of an answer.
final class RankListTests: XCTestCase {
    private func entry(
        _ rank: Int, _ last: Int, active: Int = 100, afk: Int = 0, before: Int? = nil
    ) -> PlayTimes.Entry {
        let id = String(format: "00000000-0000-0000-0000-%012d", last)
        let older = before.map { #","before":\#($0)"# } ?? ""
        let row = #"{"rank":\#(rank),"player":{"uuid":"\#(id)","name":"P\#(last)"},"active":\#(active),"afk":\#(afk)\#(older)}"#
        return try! JSONDecoder().decode(PlayTimes.Entry.self, from: Data(row.utf8))
    }

    private func names(_ entries: [PlayTimes.Entry]) -> [String] { entries.map(\.player.name) }

    // MARK: Who is where

    func testTheFirstThreeAreOnTheStageAndTheOthersBelow() {
        let rows = RankRows((1...5).map { entry($0, $0) })
        XCTAssertEqual((1...3).map { rows.onStage($0)?.player.name }, ["P1", "P2", "P3"])
        XCTAssertEqual(names(rows.belowStage), ["P4", "P5"])
        XCTAssertEqual(names(rows.all), ["P1", "P2", "P3", "P4", "P5"])
    }

    func testAPlaceWithoutAnybodyStaysEmpty() {
        let rows = RankRows([entry(1, 1), entry(2, 2)])
        XCTAssertNil(rows.onStage(3))
        XCTAssertTrue(rows.belowStage.isEmpty)
        XCTAssertNil(RankRows([]).onStage(1))
        XCTAssertTrue(RankRows([]).all.isEmpty)
    }

    func testSomebodySentTwiceIsShownOnce() {
        let rows = RankRows([entry(1, 1), entry(2, 2), entry(3, 1), entry(4, 4)])
        XCTAssertEqual(names(rows.all), ["P1", "P2", "P4"])
    }

    func testTwoOfTheSamePlaceAreBothShown() {
        let rows = RankRows([entry(1, 1), entry(1, 2)])
        XCTAssertEqual(rows.onStage(1)?.player.name, "P1")
        XCTAssertEqual(names(rows.belowStage), ["P2"])
    }

    // MARK: Bars

    func testTheLongestTimeInTheGameIsTheWholeBar() {
        // The second was in the game for longer, though most of it away.
        let first = entry(1, 1, active: 300, afk: 0)
        let second = entry(2, 2, active: 200, afk: 200)
        let rows = RankRows([first, second])
        let bar = RankBar(second, longest: rows.longest, track: 100)
        XCTAssertEqual(bar.played, 48, accuracy: 0.001)
        XCTAssertEqual(bar.afk, 48, accuracy: 0.001)
        XCTAssertEqual(bar.before, 0)
        XCTAssertEqual(RankBar(first, longest: rows.longest, track: 100).played, 72, accuracy: 0.001)
    }

    func testAShortPartCanStillBeSeenAndNoneIsLeftOut() {
        let long = entry(1, 1, active: 100_000, before: 900_000)
        let short = entry(2, 2, active: 60, afk: 1, before: 0)
        let longest = RankRows([long, short]).longest
        let bar = RankBar(short, longest: longest, track: 200)
        XCTAssertEqual(bar.played, RankBar.shortest)
        XCTAssertEqual(bar.afk, RankBar.shortest)
        XCTAssertEqual(bar.before, 0)
        XCTAssertEqual(RankBar(long, longest: longest, track: 200).before, 172.8, accuracy: 0.001)
    }

    func testABarFitsItsTrackWithTwoShortParts() {
        let one = entry(1, 1, active: 1_000_000, afk: 1, before: 1)
        let bar = RankBar(one, longest: RankRows([one]).longest, track: 244)
        XCTAssertLessThanOrEqual(bar.played + bar.before + bar.afk + 2 * RankBar.gap, 244)
    }

    func testStrangeNumbersMakeABarAllTheSame() {
        let huge = entry(1, 1, active: .max, afk: .max, before: .max)
        let below = entry(2, 2, active: -5, afk: -5)
        let longest = RankRows([huge, below]).longest
        XCTAssertEqual(RankBar(huge, longest: longest, track: 100).afk, 32, accuracy: 0.001)
        XCTAssertEqual(RankBar(below, longest: longest, track: 100).played, 0)
        // Nobody has any time.
        let none = entry(1, 3, active: 0)
        XCTAssertEqual(RankBar(none, longest: RankRows([none]).longest, track: 100).played, 0)
        XCTAssertEqual(RankBar(huge, longest: longest, track: 0).played, RankBar.shortest)
    }

    // MARK: From the stage to the list

    func testScrollingDownTurnsTheStageIntoRowsAndBack() {
        XCTAssertFalse(RankStage.isListed(at: 0, now: false))
        XCTAssertFalse(RankStage.isListed(at: 24, now: false))
        XCTAssertTrue(RankStage.isListed(at: 25, now: false))
        // Around the turn it stays what it is.
        XCTAssertTrue(RankStage.isListed(at: 20, now: true))
        XCTAssertFalse(RankStage.isListed(at: 20, now: false))
        XCTAssertFalse(RankStage.isListed(at: 16, now: true))
        XCTAssertFalse(RankStage.isListed(at: -30, now: true))
    }

    func testAScrollComesToRestOnOneOfTheTwo() {
        XCTAssertEqual(RankStage.rest(at: -5), -5)
        XCTAssertEqual(RankStage.rest(at: 0), 0)
        XCTAssertEqual(RankStage.rest(at: 19), 0)
        XCTAssertEqual(RankStage.rest(at: 20), RankStage.travel)
        XCTAssertEqual(RankStage.rest(at: 39), RankStage.travel)
        XCTAssertEqual(RankStage.rest(at: 41), 41)
        // What it rests on is what is shown there, whichever it was before.
        for now in [true, false] {
            XCTAssertTrue(RankStage.isListed(at: RankStage.travel, now: now))
            XCTAssertFalse(RankStage.isListed(at: 0, now: now))
        }
    }

    func testTheOwnRowIsHeldAtTheEdgeItWentPast() {
        XCTAssertEqual(OwnRow.place(top: 100, bottom: 164, from: 36, to: 500), .inSight)
        XCTAssertEqual(OwnRow.place(top: 436, bottom: 500, from: 36, to: 500), .inSight)
        XCTAssertEqual(OwnRow.place(top: 437, bottom: 501, from: 36, to: 500), .below)
        XCTAssertEqual(OwnRow.place(top: 36, bottom: 100, from: 36, to: 500), .inSight)
        XCTAssertEqual(OwnRow.place(top: 35, bottom: 99, from: 36, to: 500), .above)
        // Open and higher than the view, it is not in the way of itself.
        XCTAssertEqual(OwnRow.place(top: 30, bottom: 600, from: 36, to: 500), .inSight)
    }

    // MARK: Words

    func testATimeFoldsBetweenHoursAndMinutes() {
        XCTAssertEqual(PlayTimeWords.folded("12 小時 30 分"), "12\u{00A0}小時\n30\u{00A0}分")
        XCTAssertEqual(PlayTimeWords.folded("12 h 30 min"), "12\u{00A0}h\n30\u{00A0}min")
        XCTAssertEqual(PlayTimeWords.folded("312 小時"), "312\u{00A0}小時")
        XCTAssertEqual(PlayTimeWords.folded("5 min"), "5\u{00A0}min")
    }
}
