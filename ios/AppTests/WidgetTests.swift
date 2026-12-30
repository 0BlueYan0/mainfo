import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

/// The words of the catalog in the source folder. A build has one table per language instead.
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

    static func words(_ language: String) -> WidgetWords {
        WidgetWords(language: language) { table[language]?[$0] ?? "no \($0)" }
    }
}

private func at(_ time: String) -> Date { try! Date(time, strategy: .iso8601) }

private let taipei = TimeZone(identifier: "Asia/Taipei")!
/// 21:20 in Taipei.
private let evening = at("2026-12-30T13:20:00Z")

private func event(_ json: String) -> ServerEvent {
    try! JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
}

private let sam = #""player":{"uuid":"\#(Fixtures.sam.uuid)","name":"Sam"}"#

private func death(
    _ text: String, key: String? = nil, args: [String]? = nil, seq: Int64 = 1, time: Date = evening
) -> ServerEvent {
    struct Body: Encodable {
        let seq: Int64
        let time: Int64
        let type = "death"
        let player = Fixtures.sam
        let text: String
        let key: String?
        let args: [String]?
    }
    let body = Body(
        seq: seq, time: Int64(time.timeIntervalSince1970 * 1000), text: text, key: key, args: args)
    return try! JSONDecoder().decode(ServerEvent.self, from: JSONEncoder().encode(body))
}

// MARK: - Words

final class WidgetWordsTests: XCTestCase {
    private func line(
        _ event: ServerEvent, _ language: String = "zh-Hant", players: Set<String> = ["Sam", "Alex"],
        at now: Date = evening
    ) -> WidgetLine {
        Catalog.words(language).line(event, players: players, at: now, timeZone: taipei)
    }

    private func short(
        _ key: String?, _ args: [String]?, _ text: String, _ language: String = "zh-Hant"
    ) -> String {
        line(death(text, key: key, args: args), language).short
    }

    func testAMobIsAllTheSmallOneSaysOfADeath() {
        let creeper = death(
            "Sam was blown up by Creeper", key: "death.attack.explosion.player", args: ["Sam", "Creeper"])
        XCTAssertEqual(line(creeper).short, "苦力怕")
        XCTAssertEqual(line(creeper).long, "Sam 被苦力怕炸死了")
        XCTAssertEqual(line(creeper, "en").short, "Creeper")
        XCTAssertEqual(line(creeper, "en").long, "Sam was blown up by Creeper")
        XCTAssertEqual(line(creeper).type, .death)
    }

    func testAMobOfAModKeepsItsName() {
        let args = ["Sam", "Rotten Knight"]
        XCTAssertEqual(short("death.attack.mob", args, "Sam was slain by Rotten Knight"), "Rotten Knight")
        // A death of the mod itself is only there in English.
        XCTAssertEqual(short("death.attack.rot", args, "Sam rotted away by Rotten Knight"), "Rotten Knight")
    }

    /// The name alone would look like the one who died.
    func testAPlayerIsNotAMob() {
        let text = "Sam was slain by Alex"
        XCTAssertEqual(short("death.attack.player", ["Sam", "Alex"], text), "被 Alex 殺死了")
        XCTAssertEqual(short("death.attack.player", ["Sam", "Alex"], text, "en"), "Was slain by Alex")
        // Whoever has not been seen by this widget is still a player by the key.
        XCTAssertEqual(
            short("death.attack.player.item", ["Sam", "Mia", "Axe"], "Sam was slain by Mia using Axe"),
            "被 Mia 用 Axe 殺死了")
        XCTAssertEqual(
            short("death.attack.arrow", ["Sam", "Alex"], "Sam was shot by Alex"), "被 Alex 射死了")
        XCTAssertEqual(
            short("death.attack.explosion.player", ["Sam", "Sam"], "Sam was blown up by Sam"),
            "被 Sam 炸死了")
    }

    /// The second name is what they ran from or a link, and not what killed them.
    func testWhatWasOnlyNearIsNotToBlame() {
        XCTAssertEqual(
            short(
                "death.attack.drown.player", ["Sam", "Zombie"],
                "Sam drowned while trying to escape Zombie"), "想逃離殭屍時溺死了")
        XCTAssertEqual(
            short(
                "death.attack.badRespawnPoint.message", ["Sam", "[Link]"], "Sam was killed by [Link]"),
            "死於 [Link]")
        XCTAssertEqual(
            short(
                "death.attack.wither.player", ["Sam", "Zombie"],
                "Sam withered away while fighting Zombie"), "Withered away while fighting Zombie")
        // The sentence does not say it, only the arguments do.
        XCTAssertEqual(
            short(
                "death.attack.fallingBlock", ["Sam", "Falling Block"],
                "Sam was squashed by a falling block"), "被掉下來的方塊壓死了")
    }

    func testADeathWithoutAMobIsTheSentenceWithoutTheName() {
        let fall = death(
            "Sam fell from a high place", key: "death.fell.accident.generic", args: ["Sam"])
        XCTAssertEqual(line(fall).short, "從高處摔下來")
        XCTAssertEqual(line(fall).long, "Sam 從高處摔下來")
        XCTAssertEqual(line(fall, "en").short, "Fell from a high place")
        // Without a key there is only the text of the server.
        XCTAssertEqual(short(nil, nil, "Sam slipped"), "Slipped")
        // The team is part of what the game calls somebody.
        XCTAssertEqual(short("death.attack.drown", ["[Red] Sam", ""], "[Red] Sam drowned"), "溺死了")
        XCTAssertEqual(short("death.attack.mine", ["[Red] Sam"], "[Red] Sam stepped"), "Stepped")
    }

    func testOnlyAWholeNameIsLeftOut() {
        XCTAssertEqual(short(nil, nil, "Samuel fell"), "Samuel fell")
        XCTAssertEqual(short(nil, nil, "A trap got Sam"), "A trap got Sam")
        // Nothing would be left of it.
        XCTAssertEqual(short(nil, nil, "Sam"), "Sam")
        XCTAssertEqual(short(nil, nil, ""), "Sam")
    }

    func testEveryKnownDeathHasShortWordsWithoutWhoDied() {
        XCTAssertEqual(GameText.deaths.count, 64)
        for (key, template) in GameText.deaths {
            // The English of the game is not in this repository. Only its names matter here.
            let named = (2...3).filter { template.contains("%\($0)$s") }
            let args = ["Sam", "Creeper", "Axe"]
            let text = "Sam met " + named.map { args[$0 - 1] }.joined(separator: " and ")
            for language in ["zh-Hant", "en"] {
                let line = line(death(text, key: key, args: args), language)
                XCTAssertFalse(line.short.isEmpty, key)
                XCTAssertFalse(line.short.contains("Sam"), "\(key): \(line.short)")
                XCTAssertFalse(line.short.contains("%"), "\(key): \(line.short)")
                XCTAssertTrue(line.long.hasPrefix("Sam "), "\(key): \(line.long)")
            }
        }
    }

    func testAnAdvancementAndAQuest() {
        let advancement = event(
            #"{"seq":1,"time":0,"type":"advancement",\#(sam),"text":"Acquire Hardware","key":"advancements.story.smelt_iron.title"}"#
        )
        XCTAssertEqual(line(advancement).short, "鐵器時代")
        XCTAssertEqual(line(advancement).long, "Sam 達成鐵器時代")
        XCTAssertEqual(line(advancement, "en").long, "Sam reached Acquire Hardware")
        let quest = event(
            #"{"seq":1,"time":0,"type":"quest",\#(sam),"text":"First machine","textZh":"第一台機器"}"#)
        XCTAssertEqual(line(quest).short, "第一台機器")
        XCTAssertEqual(line(quest).long, "Sam 完成第一台機器")
        XCTAssertEqual(line(quest, "en").short, "First machine")
        XCTAssertEqual(line(quest, "en").long, "Sam completed First machine")
        // Nobody can tell who finished it.
        let nobody = event(#"{"seq":1,"time":0,"type":"quest","text":"First machine"}"#)
        XCTAssertEqual(line(nobody).long, "First machine")
        XCTAssertEqual(line(nobody).short, "First machine")
    }

    /// A pack may have its quests in one language only, and names are not a format.
    func testATitleIsPutInAsItIs() {
        let mixed = event(#"{"seq":1,"time":0,"type":"quest",\#(sam),"text":"第一台 %1$@ 100%"}"#)
        XCTAssertEqual(line(mixed, "en").long, "Sam completed 第一台 %1$@ 100%")
        XCTAssertEqual(line(mixed).long, "Sam 完成第一台 %1$@ 100%")
        let english = event(#"{"seq":1,"time":0,"type":"quest",\#(sam),"text":"Ship"}"#)
        XCTAssertEqual(line(english).long, "Sam 完成 Ship")
    }

    func testTheServer() {
        for (type, chinese, english) in [
            ("server_start", "伺服器啟動", "Server started"), ("server_stop", "伺服器關閉", "Server stopped"),
        ] {
            let event = event(#"{"seq":1,"time":0,"type":"\#(type)"}"#)
            XCTAssertEqual(line(event).short, chinese)
            XCTAssertEqual(line(event).long, chinese)
            XCTAssertEqual(line(event, "en").short, english)
        }
    }

    func testTheTimeIsADateOnAnotherDay() {
        let midnight = at("2026-12-30T16:00:00Z")
        let times: [(Date, Date, String)] = [
            (evening, evening, "21:20"),
            (evening, midnight - 1, "21:20"),
            (evening, midnight, "12/30"),
            (at("2026-12-29T16:00:00Z"), evening, "00:00"),
            (at("2026-12-29T15:59:59Z"), evening, "12/29"),
            (at("2026-01-04T16:30:00Z"), evening, "1/5"),
            // The clock of the server may be ahead.
            (at("2026-12-30T17:00:00Z"), evening, "12/31"),
        ]
        for (time, now, text) in times {
            XCTAssertEqual(WidgetClock.text(time, at: now, timeZone: taipei), text)
        }
        XCTAssertEqual(line(death("Sam died"), at: evening).when, "21:20")
        XCTAssertEqual(line(death("Sam died"), at: midnight).when, "12/30")
    }

    /// The numbers come from the server. One it made up must not stop every widget of the phone.
    func testATimeThatCannotBeIsStillShown() {
        for time in [Int64.max, .min, 0] {
            let event = event(#"{"seq":1,"time":\#(time),"type":"server_start"}"#)
            XCTAssertFalse(line(event).when.isEmpty)
        }
    }

    func testEveryWordIsInTheCatalog() {
        for key in WidgetWords.Key.allCases {
            for language in ["zh-Hant", "en"] {
                XCTAssertNotNil(Catalog.table[language]?[key.rawValue], "\(key.rawValue) in \(language)")
            }
        }
    }

    // MARK: Where a line ends

    /// As wide as in the font of a widget, about: a Chinese character is a square.
    private func fits(_ squares: Double) -> (String) -> Bool {
        { text in
            text.reduce(0) { $0 + ($1 == " " ? 0.27 : $1.isASCII ? 0.6 : 1) } <= squares
        }
    }

    private func lines(_ line: WidgetLine, small: Bool = false) -> String {
        line.lines(small: small, fits: fits(small ? 6.4 : 7.6))
    }

    /// The second line starts with a word, where the system would leave one character alone.
    func testChineseGoesOnWithAWord() {
        let sentences: [(key: String, args: [String], long: String, short: String)] = [
            ("death.attack.explosion.player", ["Sam", "Creeper"], "Sam 被苦力怕\n炸死了", "苦力怕"),
            ("death.fell.accident.generic", ["Sam"], "Sam 從高處\n摔下來", "從高處摔下來"),
            ("death.attack.player", ["Sam", "Alex"], "Sam 被 Alex\n殺死了", "被 Alex\n殺死了"),
            (
                "death.attack.fallingStalactite", ["Sam"], "Sam 被掉下來的\n鐘乳石刺死了",
                "被掉下來的\n鐘乳石刺死了"
            ),
            ("death.attack.inFire", ["Sam"], "Sam 在火裡\n被燒死了", "在火裡\n被燒死了"),
            // Too long to end where a word does.
            (
                "death.attack.cactus.player", ["Sam", "Zombie"], "Sam 想逃離殭屍時撞上仙人掌",
                "想逃離殭屍時\n撞上仙人掌"
            ),
            ("death.attack.trident", ["Sam", "Drowned"], "Sam 被沉屍\n用三叉戟刺死了", "沉屍"),
            ("death.attack.drown", ["Sam"], "Sam 溺死了", "溺死了"),
        ]
        for (key, args, long, short) in sentences {
            let line = line(death(args.joined(separator: " by "), key: key, args: args))
            XCTAssertEqual(lines(line), long, key)
            XCTAssertEqual(lines(line, small: true), short, key)
        }
        // As much as fits on the first line.
        let breath = line(
            death("Sam by Dragon", key: "death.attack.dragonBreath.player", args: ["Sam", "Alex"]))
        XCTAssertEqual(breath.lines(small: true, fits: fits(8)), "被 Alex 用龍息\n燒死了")
        XCTAssertEqual(breath.lines(small: true, fits: fits(6.4)), "被 Alex\n用龍息燒死了")
    }

    func testATitleStaysInOnePiece() {
        func quest(_ title: String, _ name: String = "Alex") -> WidgetLine {
            line(event(#"{"seq":1,"time":0,"type":"quest","player":{"uuid":"\#(Fixtures.sam.uuid)","name":"\#(name)"},"text":"\#(title)"}"#))
        }
        XCTAssertEqual(lines(quest("第一台機器")), "Alex 完成\n第一台機器")
        XCTAssertEqual(lines(quest("第一台機器"), small: true), "第一台機器")
        XCTAssertEqual(lines(quest("第一台", "Al")), "Al 完成第一台")
        // In the middle, if it is too long for a line of its own.
        XCTAssertEqual(lines(quest("第一台大型機器"), small: true), "第一台大\n型機器")
        XCTAssertEqual(lines(quest("一座自動化鋼鐵工廠")), "Alex 完成一座自動化鋼鐵工廠")
        // With spaces the system knows where a word ends.
        XCTAssertEqual(lines(quest("Build the first machine"), small: true), "Build the first machine")
        XCTAssertEqual(lines(quest("ME 控制器與它的一切"), small: true), "ME 控制器與它的一切")
    }

    /// The letters get smaller before a word is torn apart, but not for one line instead of two.
    func testAWordStaysWholeInSmallerLetters() {
        func fitted(_ line: WidgetLine, _ squares: Double, small: Bool = true, least: Double = 0.5) -> String {
            let (text, count) = line.fitted(small: small, width: squares, least: least) { text in
                text.reduce(0) { $0 + ($1 == " " ? 0.27 : $1.isASCII ? 0.6 : 1) }
            }
            XCTAssertLessThanOrEqual(text.split(separator: "\n").count, count, text)
            return "\(count): \(text)"
        }
        // 6.94 squares, and 11.
        let killed = line(
            death("Sam by Alex", key: "death.attack.player", args: ["Sam", "Alex"]))
        let stone = line(death("Sam", key: "death.attack.fallingStalactite", args: ["Sam"]))
        XCTAssertEqual(fitted(killed, 7), "1: 被 Alex 殺死了")
        XCTAssertEqual(fitted(killed, 6.5), "1: 被 Alex 殺死了")
        XCTAssertEqual(fitted(killed, 6.4), "2: 被 Alex\n殺死了")
        XCTAssertEqual(fitted(stone, 6), "2: 被掉下來的\n鐘乳石刺死了")
        XCTAssertEqual(fitted(stone, 5.2), "2: 被掉下來的\n鐘乳石刺死了")
        XCTAssertEqual(fitted(stone, 4.7), "2: 被掉下來的\n鐘乳石刺死了")
        // Now they would be too small, and the system does what it can.
        XCTAssertEqual(fitted(stone, 4.5), "2: 被掉下來的鐘乳石刺死了")
        XCTAssertEqual(fitted(stone, 5.2, least: 0.9), "2: 被掉下來的鐘乳石刺死了")
        // With spaces the system can do that.
        let blown = line(
            death("Sam was blown up by Creeper", key: "death.attack.explosion.player", args: ["Sam", "Creeper"]),
            "en")
        XCTAssertEqual(fitted(blown, 12, small: false), "2: Sam was blown up by Creeper")
        XCTAssertEqual(fitted(blown, 15, small: false), "1: Sam was blown up by Creeper")
    }

    func testTheWordsOfADoorInTwoLines() {
        XCTAssertEqual(Catalog.words("zh-Hant").lines(of: .blocked), "不能使用\n這個伺服器")
        XCTAssertEqual(Catalog.words("zh-Hant").lines(of: .pairAgain), "需要重新配對")
        XCTAssertEqual(Catalog.words("en").lines(of: .blocked), "You cannot use this server")
    }

    func testNothingIsLostWhereALineEnds() {
        for (key, _) in GameText.deaths {
            let line = line(death("Sam by Creeper", key: key, args: ["Sam", "Creeper", "Sword"]))
            for small in [false, true] {
                let text = small ? line.short : line.long
                for squares in stride(from: 2.0, to: 20, by: 0.5) {
                    let lines = line.lines(small: small, fits: fits(squares))
                    XCTAssertLessThanOrEqual(lines.filter { $0 == "\n" }.count, 1)
                    XCTAssertEqual(
                        lines.filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace }, key)
                    let parts = lines.split(separator: "\n").map(String.init)
                    if parts.count == 2 {
                        XCTAssertFalse(fits(squares)(text), "\(key) at \(squares)")
                        XCTAssertTrue(parts.allSatisfy(fits(squares)), "\(key) at \(squares)")
                        XCTAssertFalse(parts.contains { $0.hasPrefix(" ") || $0.hasSuffix(" ") })
                        XCTAssertFalse("的了時裡後於".contains(parts[1].first!), "\(key): \(lines)")
                    }
                }
            }
        }
    }

    func testEnglishIsLeftToTheSystem() {
        let line = line(
            death("Sam was blown up by Creeper", key: "death.attack.explosion.player", args: ["Sam", "Creeper"]),
            "en")
        XCTAssertEqual(lines(line), "Sam was blown up by Creeper")
    }

    // MARK: What is said

    private func spoken(
        _ scene: WidgetPicture.Scene, _ language: String = "zh-Hant", wide: Bool = true, hidden: Bool = false
    ) -> String {
        Catalog.words(language).spoken(
            WidgetPicture(scene: scene, server: nil, language: language), wide: wide, hidden: hidden)
    }

    private var room: WidgetPicture.Room {
        guard case .room(let room) = WidgetPicture.sample(Catalog.words("zh-Hant")).scene else {
            fatalError("the sample is a room")
        }
        return room
    }

    func testARoomIsReadOut() {
        XCTAssertEqual(
            spoken(.room(room)),
            "All the Mons, 在線 3, Alex, Sam, Kai, Alex 完成第一台機器, 21:20, Sam 被苦力怕炸死了, 21:12")
        // The small one has the latest only, and room for less of it than there is to say.
        XCTAssertEqual(
            spoken(.room(room), wide: false),
            "All the Mons, 在線 3, Alex, Sam, Kai, Alex 完成第一台機器, 21:20")
        var full = room
        (full.seats, full.more, full.online) = (Array(room.seats.prefix(2)), 3, 5)
        full.events = []
        full.updated = "12/28"
        XCTAssertEqual(
            spoken(.room(full)), "All the Mons, 在線 5, 上次更新 12/28, Alex, Sam, 還沒有動態")
        XCTAssertEqual(
            spoken(.room(full), "en"), "All the Mons, Online 5, Last updated 12/28, Alex, Sam, No activity yet")
        full.seats = []
        (full.more, full.online, full.events, full.updated) = (0, 0, nil, nil)
        XCTAssertEqual(spoken(.room(full)), "All the Mons, 沒有人在線")
    }

    func testARoomWithoutItsServerIsReadOut() {
        var dark = room
        (dark.offline, dark.online, dark.updated) = (true, nil, "21:20")
        XCTAssertEqual(
            spoken(.room(dark), wide: false), "All the Mons, 離線, 上次更新 21:20, Alex, Sam, Kai")
        XCTAssertEqual(
            spoken(.room(dark)),
            "All the Mons, 離線, 上次更新 21:20, Alex, Sam, Kai, Alex 完成第一台機器, 21:20, Sam 被苦力怕炸死了, 21:12")
        XCTAssertEqual(spoken(.room(.init())), "")
    }

    /// VoiceOver must not tell what the lock screen leaves out.
    func testWhatIsHiddenIsNotReadOut() {
        XCTAssertEqual(spoken(.room(room), hidden: true), "在線 3")
        var dark = room
        (dark.offline, dark.online, dark.updated) = (true, nil, "21:20")
        XCTAssertEqual(spoken(.room(dark), hidden: true), "離線, 上次更新 21:20")
        XCTAssertEqual(spoken(.door(.pairAgain), hidden: true), "需要重新配對")
    }

    func testADoorIsReadOut() {
        for (door, chinese, english) in [
            (WidgetDoor.join, "加入伺服器", "Join a server"),
            (.pairAgain, "需要重新配對", "Pair again to continue"),
            (.blocked, "不能使用這個伺服器", "You cannot use this server"),
        ] {
            XCTAssertEqual(spoken(.door(door)), chinese)
            XCTAssertEqual(spoken(.door(door), "en"), english)
        }
    }

    #if canImport(Darwin)
    /// What the app is built with, whatever language the phone is in.
    func testTheWordsComeInTheLanguageAskedFor() {
        let start = event(#"{"seq":1,"time":0,"type":"server_start"}"#)
        let quest = event(#"{"seq":1,"time":0,"type":"quest",\#(sam),"text":"Ship"}"#)
        for (language, started, completed) in [
            ("zh-Hant", "伺服器啟動", "Sam 完成 Ship"), ("en", "Server started", "Sam completed Ship"),
        ] {
            let words = WidgetWords(language: language)
            XCTAssertEqual(words.line(start, players: [], at: evening, timeZone: taipei).short, started)
            XCTAssertEqual(words.line(quest, players: [], at: evening, timeZone: taipei).long, completed)
        }
    }
    #endif
}

// MARK: - What is kept and when it is shown

final class WidgetScheduleTests: XCTestCase {
    private let id = UUID(uuidString: Fixtures.serverID)!
    private let words = Catalog.words("zh-Hant")

    private func status(_ online: [Player]) -> ServerStatus {
        try! JSONDecoder().decode(ServerStatus.self, from: Data(Fixtures.status(online).utf8))
    }

    private func fresh(_ online: [Player] = [Fixtures.alex], _ events: [ServerEvent]? = []) -> WidgetAnswer {
        .fresh(status(online), events)
    }

    /// Answered this long before `evening`.
    private func snapshot(_ ago: TimeInterval = 0) -> WidgetSnapshot {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "Old name")
        _ = snapshot.take(
            fresh([Fixtures.alex], [death("Sam died", seq: 9, time: evening - 600)]), at: evening - ago)
        return snapshot
    }

    private func entries(_ snapshot: WidgetSnapshot, from now: Date = evening) -> [WidgetTimeline.Entry] {
        WidgetSchedule.entries(of: snapshot, server: id, from: now, words: words, timeZone: taipei)
    }

    private func room(_ snapshot: WidgetSnapshot, at now: Date = evening) throws -> WidgetPicture.Room {
        guard case .room(let room)? = entries(snapshot, from: now).first?.picture.scene else {
            XCTFail("no room")
            throw CancellationError()
        }
        return room
    }

    private func minutes(_ next: Date, after now: Date = evening) -> Double {
        next.timeIntervalSince(now) / 60
    }

    // MARK: The answers

    func testAnAnswerIsShownForHalfAnHour() throws {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "Old name")
        let next = snapshot.take(fresh([Fixtures.alex, Fixtures.sam], [death("Sam died")]), at: evening)
        XCTAssertEqual(minutes(next), 30)
        let room = try room(snapshot)
        XCTAssertEqual(room.name, "S")
        XCTAssertEqual(room.me, Fixtures.alex)
        XCTAssertEqual(room.online, 2)
        XCTAssertEqual(room.seats, [Fixtures.alex, Fixtures.sam])
        XCTAssertEqual(room.more, 0)
        XCTAssertEqual(room.events?.map(\.long), ["Sam died"])
        XCTAssertFalse(room.offline)
        XCTAssertNil(room.updated)
    }

    func testSilenceKeepsTheLastPictureForTenMinutes() throws {
        var snapshot = snapshot(1800)
        let before = try room(snapshot)
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening)), 10)
        XCTAssertEqual(try room(snapshot), before)
        // Opening and closing the app asks again at once, and proves nothing.
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening + 5), after: evening + 5), 10)
        XCTAssertEqual(try room(snapshot, at: evening + 5), before)
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening + 599), after: evening + 599), 10)
        XCTAssertFalse(try room(snapshot, at: evening + 599).offline)

        let later = evening + 600
        XCTAssertEqual(minutes(snapshot.take(.silent, at: later), after: later), 30)
        let room = try room(snapshot, at: later)
        XCTAssertTrue(room.offline)
        XCTAssertNil(room.online)
        XCTAssertEqual(room.updated, "20:50")
        // Whoever was there stays, in the dark.
        XCTAssertEqual(room.seats, before.seats)
        XCTAssertEqual(room.events, before.events)
        XCTAssertEqual(minutes(snapshot.take(.silent, at: later + 1800), after: later + 1800), 30)
    }

    func testSilenceLongAfterTheLastAnswerIsOfflineAtOnce() throws {
        var recent = snapshot(59 * 60)
        XCTAssertEqual(minutes(recent.take(.silent, at: evening)), 10)
        XCTAssertFalse(try room(recent).offline)
        var old = snapshot(61 * 60)
        XCTAssertEqual(minutes(old.take(.silent, at: evening)), 30)
        XCTAssertTrue(try room(old).offline)
        XCTAssertEqual(try room(old).updated, "20:19")
    }

    func testAnErrorOfTheServerIsOfflineAtOnce() throws {
        var snapshot = snapshot(60)
        XCTAssertEqual(minutes(snapshot.take(.down, at: evening)), 10)
        XCTAssertTrue(try room(snapshot).offline)
        XCTAssertEqual(try room(snapshot).updated, "21:19")
        // Silence after it does not turn the lights on again.
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening + 60), after: evening + 60), 10)
        XCTAssertTrue(try room(snapshot, at: evening + 60).offline)
        XCTAssertEqual(minutes(snapshot.take(.down, at: evening + 600), after: evening + 600), 30)
        // Back again, and the next failure counts from the start.
        XCTAssertEqual(minutes(snapshot.take(fresh(), at: evening + 700), after: evening + 700), 30)
        XCTAssertFalse(try room(snapshot, at: evening + 700).offline)
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening + 1400), after: evening + 1400), 10)
        XCTAssertFalse(try room(snapshot, at: evening + 1400).offline)
    }

    func testAServerNeverReachedIsAnEmptyDarkRoom() throws {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "Example")
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening)), 10)
        let room = try room(snapshot)
        XCTAssertEqual(room.name, "Example")
        XCTAssertTrue(room.offline)
        XCTAssertEqual(room.seats, [])
        XCTAssertNil(room.events)
        XCTAssertNil(room.updated)
        XCTAssertEqual(minutes(snapshot.take(.silent, at: evening + 600), after: evening + 600), 30)
    }

    func testARefusalForgetsWhatWasKnown() throws {
        for door in [WidgetDoor.pairAgain, .blocked] {
            var snapshot = snapshot(60)
            XCTAssertEqual(minutes(snapshot.take(.refused(door), at: evening)), 60)
            var empty = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
            empty.refused = door
            XCTAssertEqual(snapshot, empty)
            XCTAssertEqual(entries(snapshot).map(\.picture.scene), [.door(door)])
            XCTAssertEqual(entries(snapshot).first?.picture.server, id)
            // It is what the server said last, also when it is gone later.
            for answer in [WidgetAnswer.silent, .down] {
                XCTAssertEqual(minutes(snapshot.take(answer, at: evening + 3600), after: evening + 3600), 60)
                XCTAssertEqual(entries(snapshot).map(\.picture.scene), [.door(door)])
            }
            _ = snapshot.take(fresh(), at: evening + 7200)
            XCTAssertEqual(try room(snapshot, at: evening + 7200).online, 1)
        }
    }

    func testWhatTheAnswersMean() {
        func kind(_ status: (any Error)?, _ events: (any Error)? = nil) -> String {
            let first: Result<ServerStatus, any Error> =
                status.map { .failure($0) } ?? .success(self.status([]))
            let second: Result<[ServerEvent], any Error> = events.map { .failure($0) } ?? .success([])
            return switch WidgetAnswer(first, second) {
            case .fresh(_, let events): events == nil ? "without events" : "fresh"
            case .down: "down"
            case .silent: "silent"
            case .refused(let door): door.rawValue
            }
        }
        XCTAssertEqual(kind(nil), "fresh")
        let down: [APIError] = [
            .server(status: 500), .server(status: 502), .server(status: 599), .busy, .pushFailed,
        ]
        for error in down { XCTAssertEqual(kind(error), "down", "\(error)") }
        let silent: [APIError] = [
            .network(.timedOut), .network(.unknown), .invalidResponse, .server(status: 302),
            .server(status: 404), .server(status: 600), .rateLimited(retryAfter: 5), .badRequest,
        ]
        for error in silent { XCTAssertEqual(kind(error), "silent", "\(error)") }
        XCTAssertEqual(kind(CancellationError()), "silent")
        XCTAssertEqual(kind(APIError.unauthorized), "pairAgain")
        XCTAssertEqual(kind(APIError.notAllowed), "blocked")
        // Only the status says whether the server is there. Either can say no.
        XCTAssertEqual(kind(nil, APIError.server(status: 500)), "without events")
        XCTAssertEqual(kind(nil, APIError.unauthorized), "pairAgain")
        XCTAssertEqual(kind(APIError.network(.timedOut), APIError.notAllowed), "blocked")
        XCTAssertEqual(kind(APIError.busy, APIError.unauthorized), "pairAgain")
    }

    /// The clock of the phone was set back by a day. What was noted before must not last until then.
    func testATimeInTheFutureIsNotTrusted() throws {
        var answered = snapshot(-86_400)
        XCTAssertEqual(minutes(answered.take(.silent, at: evening)), 30)
        XCTAssertTrue(try room(answered).offline)

        var failed = snapshot(0)
        _ = failed.take(.silent, at: evening + 86_400)
        XCTAssertEqual(minutes(failed.take(.silent, at: evening)), 10)
        XCTAssertEqual(minutes(failed.take(.silent, at: evening + 600), after: evening + 600), 30)
    }

    // MARK: Who and what

    func testMoreThanThreeLeaveTheThirdSeatForTheirNumber() throws {
        let five = (1...5).map { Fixtures.player("00000000-0000-4000-8000-00000000000\($0)", "P\($0)") }
        for (count, seats, more) in [(0, 0, 0), (3, 3, 0), (4, 2, 2), (5, 2, 3)] {
            var snapshot = snapshot()
            _ = snapshot.take(fresh(Array(five.prefix(count))), at: evening)
            var room = try room(snapshot)
            XCTAssertEqual(room.online, count)
            XCTAssertEqual(room.seats, Array(five.prefix(seats)))
            XCTAssertEqual(room.more, more)
            _ = snapshot.take(.down, at: evening)
            room = try self.room(snapshot)
            // Without a number, as nobody can tell how many there are.
            XCTAssertEqual(room.seats, Array(five.prefix(min(count, 3))))
            XCTAssertEqual(room.more, 0)
        }
    }

    func testNobodyIsThereTwice() throws {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        _ = snapshot.take(
            fresh([Fixtures.alex, Fixtures.alex, Fixtures.sam, Fixtures.sam, Fixtures.kai]), at: evening)
        let room = try room(snapshot)
        XCTAssertEqual(room.seats, [Fixtures.alex, Fixtures.sam, Fixtures.kai])
        XCTAssertEqual(room.online, 3)
        XCTAssertEqual(room.more, 0)
    }

    func testTheTwoLatestOfWhatIsTold() {
        let page = [
            Fixtures.event(9, "chat"), Fixtures.event(8, "leave"), Fixtures.event(7, "quest"),
            Fixtures.event(6, "join"), Fixtures.event(5, "server_stop"), Fixtures.event(4, "death"),
            Fixtures.msg(3, from: Fixtures.sam, to: Fixtures.alex), Fixtures.event(2, "advancement"),
            Fixtures.event(1, "server_start"),
        ]
        func seqs(_ page: [ServerEvent], _ kept: [ServerEvent] = []) -> [Int64] {
            WidgetSnapshot.latest(page, over: kept).map(\.seq)
        }
        XCTAssertEqual(seqs(page), [7, 5])
        XCTAssertEqual(seqs(page.reversed()), [7, 5])
        XCTAssertEqual(seqs(Array(page.dropFirst(5))), [4, 2])
        XCTAssertEqual(seqs(Array(page.suffix(1))), [1])
        // Nothing but chat: what is kept stays.
        let kept = [Fixtures.event(5, "death"), Fixtures.event(4, "quest")]
        let chat = (6...205).reversed().map { Fixtures.event($0) }
        XCTAssertEqual(seqs(chat, kept), [5, 4])
        XCTAssertEqual(seqs(chat), [])
        XCTAssertEqual(seqs([Fixtures.event(206, "quest")] + chat, kept), [206, 5])
        XCTAssertEqual(seqs([], kept), [5, 4])
        // After a backup was restored the numbers start over, and what is kept never happened.
        XCTAssertEqual(seqs([Fixtures.event(3, "quest"), Fixtures.event(2)], kept), [3])
        XCTAssertEqual(seqs([Fixtures.event(5), Fixtures.event(3)], kept), [])
        // There is nothing to say about these.
        XCTAssertEqual(seqs([event(#"{"seq":1,"time":0,"type":"quest","text":""}"#)]), [])
        XCTAssertEqual(seqs([event(#"{"seq":1,"time":0,"type":"death",\#(sam)}"#)]), [])
    }

    func testNoEventsIsNotTheSameAsNotKnowing() throws {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        _ = snapshot.take(fresh([], nil), at: evening)
        XCTAssertNil(try room(snapshot).events)
        XCTAssertEqual(try room(snapshot).online, 0)
        _ = snapshot.take(fresh([], []), at: evening)
        XCTAssertEqual(try room(snapshot).events, [])
        _ = snapshot.take(fresh([], [death("Sam died")]), at: evening)
        _ = snapshot.take(fresh([], nil), at: evening + 1)
        XCTAssertEqual(try room(snapshot).events?.count, 1)
    }

    /// Nobody of the chat is to be found in what is kept, nor what they said.
    func testNothingOfTheChatIsKept() throws {
        let page = [
            event(#"{"seq":5,"time":0,"type":"chat","player":{"uuid":"\#(UUID())","name":"Talker"},"text":"secret one"}"#),
            event(#"{"seq":4,"time":0,"type":"msg",\#(sam),"to":{"uuid":"\#(UUID())","name":"Listener"},"text":"secret two"}"#),
            event(#"{"seq":3,"time":0,"type":"join","player":{"uuid":"\#(UUID())","name":"Creeper"}}"#),
            death("Sam was slain by Creeper", key: "death.attack.mob", args: ["Sam", "Creeper"], seq: 2),
        ]
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        _ = snapshot.take(fresh([Fixtures.alex], page), at: evening)
        let kept = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for word in ["secret", "Talker", "Listener"] { XCTAssertFalse(kept.contains(word), word) }
        // But that a name in a death is one of a player, although the page is gone next time.
        XCTAssertEqual(try room(snapshot).events?.map(\.short), ["被 Creeper 殺死了"])
        _ = snapshot.take(fresh([Fixtures.alex], [Fixtures.event(6)]), at: evening)
        XCTAssertEqual(try room(snapshot).events?.map(\.short), ["被 Creeper 殺死了"])
        XCTAssertEqual(
            try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }

    func testEndlessWordsAreCut() throws {
        let words = String(repeating: "字", count: 5000)
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: words)
        XCTAssertEqual(try room(snapshot).name.count, 200)
        _ = snapshot.take(fresh([], [death("Sam " + words)]), at: evening)
        let line = try XCTUnwrap(try room(snapshot).events?.first)
        XCTAssertEqual(line.short.count, 200)
        XCTAssertEqual(line.long.count, 200)
        // One character with a tower of accents is as long.
        let tower = "a" + String(repeating: "\u{301}", count: 5000)
        _ = snapshot.take(
            fresh([Fixtures.player(Fixtures.sam.uuid.uuidString, tower)], [death("Sam " + tower)]),
            at: evening)
        let room = try room(snapshot)
        XCTAssertEqual(room.seats.first?.name.unicodeScalars.count, 200)
        XCTAssertEqual(room.events?.first?.short.unicodeScalars.count, 200)
    }

    // MARK: The times

    func testTheHourAndMidnightHaveTheirOwnPictures() {
        let entries = entries(snapshot(600))
        XCTAssertEqual(entries.map(\.date), [evening, evening + 3000, at("2026-12-30T16:00:00Z")])
        let rooms = entries.map { entry -> WidgetPicture.Room in
            guard case .room(let room) = entry.picture.scene else { return WidgetPicture.Room() }
            return room
        }
        XCTAssertEqual(rooms.map(\.updated), [nil, "21:10", "12/30"])
        XCTAssertEqual(rooms.map(\.events?.first?.when), ["21:10", "21:10", "12/30"])
        // Still the same people, as nobody knows better.
        XCTAssertEqual(rooms.map(\.online), [1, 1, 1])
        XCTAssertEqual(rooms.map(\.offline), [false, false, false])
    }

    func testTheHourMayBeOverAlready() {
        let midnight = at("2026-12-30T16:00:00Z")
        XCTAssertEqual(entries(snapshot(3600)).map(\.date), [evening, midnight])
        XCTAssertEqual(entries(snapshot(3599)).map(\.date), [evening, evening + 1, midnight])
    }

    func testTimesThatFallTogetherAreOne() {
        let midnight = at("2026-12-30T16:00:00Z")
        var snapshot = snapshot()
        _ = snapshot.take(fresh([], []), at: midnight - 3600)
        XCTAssertEqual(entries(snapshot, from: midnight - 60).map(\.date), [midnight - 60, midnight])
        // At midnight itself the next one is a day away.
        _ = snapshot.take(fresh([], []), at: midnight)
        XCTAssertEqual(
            entries(snapshot, from: midnight).map(\.date), [midnight, midnight + 3600, midnight + 86_400])
    }

    /// With nothing that has a time, the picture at midnight would be the same once more.
    func testAPictureIsNotRepeated() {
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        XCTAssertEqual(entries(snapshot).count, 1)
        _ = snapshot.take(.silent, at: evening)
        XCTAssertEqual(entries(snapshot).count, 1)
    }

    /// Clocks go from 0:00 to 1:00 there on that day, so that it has no midnight.
    func testADayWithoutAMidnight() {
        let beirut = TimeZone(identifier: "Asia/Beirut")!
        let now = at("2026-03-28T19:00:00Z")
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        _ = snapshot.take(fresh([], [death("Sam died", time: now)]), at: now)
        let entries = WidgetSchedule.entries(
            of: snapshot, server: id, from: now, words: words, timeZone: beirut)
        XCTAssertEqual(entries.map(\.date), [now, now + 3600, at("2026-03-28T22:00:00Z")])
    }

    /// The clocks went on by an hour on that day, which is over after 23.
    func testADayAfterTheClocksChanged() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let now = at("2026-03-29T10:00:00Z")
        var snapshot = WidgetSnapshot(pairing: "p", me: Fixtures.alex, name: "S")
        _ = snapshot.take(fresh([], []), at: now)
        let entries = WidgetSchedule.entries(
            of: snapshot, server: id, from: now, words: words, timeZone: berlin)
        XCTAssertEqual(entries.last?.date, at("2026-03-29T22:00:00Z"))
    }

    // MARK: The picture

    func testATapOpensTheServer() throws {
        let picture = try XCTUnwrap(entries(snapshot()).first?.picture)
        XCTAssertEqual(picture.link.flatMap(AppLink.parse), .home(server: id))
        XCTAssertNil(WidgetPicture(scene: .door(.join), server: nil, language: "en").link)
    }

    func testTheSampleIsThatOfTheDesign() {
        for (language, quest) in [("zh-Hant", "第一台機器"), ("en", "First machine")] {
            let picture = WidgetPicture.sample(Catalog.words(language))
            guard case .room(let room) = picture.scene else { return XCTFail("no room") }
            XCTAssertEqual(room.name, "All the Mons")
            XCTAssertEqual(room.seats.map(\.name), ["Alex", "Sam", "Kai"])
            XCTAssertEqual(room.online, 3)
            XCTAssertEqual(room.events?.map(\.when), ["21:20", "21:12"])
            XCTAssertEqual(room.events?.first?.short, quest)
            XCTAssertEqual(room.events?.last?.type, .death)
            XCTAssertNil(picture.link)
            XCTAssertEqual(picture.language, language)
        }
    }
}

// MARK: - Asking the server

/// The Keychain, which can be locked.
private final class LockedServers: SharedServersStore, @unchecked Sendable {
    private let lock = NSLock()
    private var isLocked = false
    let inner: MemorySharedServers
    init(_ inner: MemorySharedServers) { self.inner = inner }
    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    func read() throws -> SharedServers? {
        if locked { throw KeychainError(status: -25308) }
        return inner.read()
    }
    func write(_ shared: SharedServers) throws { inner.write(shared) }
}

/// Has another token every time it is read.
private final class ChangingServers: SharedServersStore, @unchecked Sendable {
    private let lock = NSLock()
    private var server: SharedServers.Server
    private var reads = 0
    init(_ server: SharedServers.Server) { self.server = server }
    func read() throws -> SharedServers? {
        lock.withLock {
            reads += 1
            server.token = "secret-\(reads)"
            return SharedServers(servers: [server], selected: server.id)
        }
    }
    func write(_ shared: SharedServers) throws {}
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = evening
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// The site with the pictures of heads.
private final class HeadSite: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var pictures: [String: Data] = [:]
    private var stuck = false
    var asked: [String] { lock.withLock { log } }
    subscript(code: String) -> Data? {
        get { lock.withLock { pictures[code] } }
        set { lock.withLock { pictures[code] = newValue } }
    }
    func hang() { lock.withLock { stuck = true } }

    func fetch(_ code: String) async throws -> Data {
        let (picture, stuck) = lock.withLock {
            log.append(code)
            return (pictures[code], self.stuck)
        }
        if stuck { await forever() }
        guard let picture else { throw URLError(.badServerResponse) }
        return picture
    }
}

/// What the system says of where Apple reaches the widgets.
private final class PushAddress: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var stuck = false
    private var count = 0
    private var change: (@Sendable () -> Void)?
    var token: Data? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    var reads: Int { lock.withLock { count } }
    func hang() { lock.withLock { stuck = true } }
    /// Happens once, before the next answer.
    func meanwhile(_ change: @escaping @Sendable () -> Void) { lock.withLock { self.change = change } }

    func read() async -> Data? {
        let (token, stuck, change) = lock.withLock {
            count += 1
            defer { self.change = nil }
            return (value, self.stuck, self.change)
        }
        change?()
        if stuck { await forever() }
        return token
    }
}

/// Does not even stop when it is cancelled.
private func forever() async {
    await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
}

/// Never answers the requests whose address ends like this.
private struct SilentTransport: HTTPTransport {
    let silent: [String]
    let inner: any HTTPTransport
    func send(_ request: URLRequest) async throws -> HTTPReply {
        if silent.contains(request.url?.lastPathComponent ?? "") { await forever() }
        return try await inner.send(request)
    }
    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        try await inner.lines(request)
    }
}

@MainActor
final class WidgetSourceTests: XCTestCase {
    private let server = FakeServer()
    private let shared = MemorySharedServers()
    private lazy var servers = LockedServers(shared)
    private let clock = Clock()
    private let site = HeadSite()
    private let address = PushAddress()
    private var folder: URL!
    private let id = UUID(uuidString: Fixtures.serverID)!
    private let other = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let codes = ["a", "b", "c"].map { String(repeating: $0, count: 64) }

    override func setUp() async throws {
        folder = temporaryFolder().appending(path: "widget")
        shared.kept = SharedServers(
            servers: [entry(id, "One", "secret-one"), entry(other, "Two", "secret-two", host: "b.example")],
            selected: id, language: "zh-Hant")
        online([Fixtures.alex, Fixtures.sam])
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(3), death("Sam fell", seq: 2)]))
        server.reply("GET", "skins", 200, #"{"skins":{}}"#)
    }

    private func entry(
        _ id: UUID, _ name: String, _ token: String?, host: String = "a.example",
        player: Player = Fixtures.alex
    ) -> SharedServers.Server {
        SharedServers.Server(
            id: id, name: name, address: URL(string: "https://\(host)")!, player: player, token: token)
    }

    private func online(_ players: [Player], host: String = "") {
        server.reply("GET", "status", 200, Fixtures.status(players), host: host)
    }

    private func skins(_ skins: [(Player, String)]) {
        let list = skins.map { #""\#($0.0.uuid)":"\#($0.1)""# }.joined(separator: ",")
        server.reply("GET", "skins", 200, #"{"skins":{\#(list)}}"#)
    }

    private func source(
        _ limits: WidgetSource.Limits = .init(), transport: (any HTTPTransport)? = nil
    ) -> WidgetSource {
        let (clock, site, address) = (clock, site, address)
        return WidgetSource(
            shared: servers, folder: folder, language: "en", limits: limits, timeZone: taipei,
            now: { clock.now }, words: { Catalog.words($0) },
            transport: transport ?? server.transport { _ in }, head: { try await site.fetch($0) },
            pushToken: { await address.read() })
    }

    private func room(
        _ timeline: WidgetTimeline, file: StaticString = #filePath, line: UInt = #line
    ) throws -> WidgetPicture.Room {
        guard case .room(let room)? = timeline.entries.first?.picture.scene else {
            XCTFail("no room", file: file, line: line)
            throw CancellationError()
        }
        return room
    }

    private func scene(_ timeline: WidgetTimeline) -> WidgetPicture.Scene? {
        timeline.entries.first?.picture.scene
    }

    private func minutes(_ timeline: WidgetTimeline) -> Double? {
        timeline.reload.map { $0.timeIntervalSince(clock.now) / 60 }
    }

    /// All that is on the phone, as text.
    private var written: String {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (files?.compactMap { $0 as? URL } ?? [])
            .compactMap { try? String(decoding: Data(contentsOf: $0), as: UTF8.self) }.joined(separator: "\n")
    }

    // MARK: What is asked

    func testTheStatusAndTheEventsAreAskedFor() async throws {
        let timeline = await source().timeline(for: .app)
        let room = try room(timeline)
        XCTAssertEqual(room.name, "S")
        XCTAssertEqual(room.seats, [Fixtures.alex, Fixtures.sam])
        XCTAssertEqual(room.events?.map(\.long), ["Sam fell"])
        XCTAssertEqual(minutes(timeline), 30)
        XCTAssertEqual(timeline.entries.first?.date, evening)
        XCTAssertEqual(timeline.entries.first?.picture.server, id)
        XCTAssertEqual(timeline.entries.first?.picture.language, "zh-Hant")

        XCTAssertEqual(
            Set(server.requests.map { "\($0.httpMethod ?? "") \($0.url?.absoluteString ?? "")" }),
            [
                "GET https://a.example/api/v1/status", "GET https://a.example/api/v1/events?limit=200",
                "GET https://a.example/api/v1/skins",
            ])
        XCTAssertEqual(server.requests.count, 3)
        for request in server.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-one")
        }
    }

    func testTheLimitsAreThoseOfThePlan() {
        XCTAssertEqual(WidgetSource.Limits().answer, .seconds(6))
        XCTAssertEqual(WidgetSource.Limits().faces, .seconds(3))
    }

    func testAServerThatNeverAnswersDoesNotHoldUpThePicture() async throws {
        let limits = WidgetSource.Limits(answer: .milliseconds(50), faces: .milliseconds(50))
        let started = ContinuousClock.now
        let silent = SilentTransport(silent: ["status", "events"], inner: server.transport { _ in })
        let timeline = await source(limits, transport: silent).timeline(for: .app)
        XCTAssertTrue(try room(timeline).offline)
        XCTAssertEqual(try room(timeline).name, "One")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    /// The status is enough to know that it is there.
    func testEventsAndSkinsThatNeverComeDoNotHoldUpThePicture() async throws {
        let limits = WidgetSource.Limits(answer: .seconds(1), faces: .milliseconds(50))
        let started = ContinuousClock.now
        let half = SilentTransport(silent: ["events", "skins"], inner: server.transport { _ in })
        let timeline = await source(limits, transport: half).timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        XCTAssertNil(try room(timeline).events)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    func testTwoWidgetsAskOnce() async throws {
        server.hold(matching: "status")
        let (source, id) = (source(), id)
        async let small = source.timeline(for: .app)
        async let medium = source.timeline(for: .server(id))
        await waitFor("the request") { server.requests("GET", "status").count > 0 }
        // Time for a second one that must not come.
        try await Task.sleep(for: .milliseconds(100))
        server.release()
        let both = await [small, medium]
        XCTAssertEqual(both[0].entries, both[1].entries)
        XCTAssertEqual(try room(both[0]).online, 2)
        XCTAssertEqual(server.requests("GET", "status").count, 1)
        XCTAssertEqual(server.requests("GET", "events").count, 1)
        _ = await source.timeline(for: .app)
        XCTAssertEqual(server.requests("GET", "status").count, 2)
    }

    func testTwoServersAreAskedBoth() async throws {
        online([Fixtures.kai], host: "b.example")
        let (source, other) = (source(), other)
        async let first = source.timeline(for: .app)
        async let second = source.timeline(for: .server(other))
        let both = await [first, second]
        XCTAssertEqual(try room(both[0]).seats, [Fixtures.alex, Fixtures.sam])
        XCTAssertEqual(try room(both[1]).seats, [Fixtures.kai])
        XCTAssertEqual(
            server.requests("GET", "status").filter { $0.url?.host == "b.example" }
                .map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer secret-two"])
        // Both are remembered, whichever was done first.
        server.goOffline()
        let later = await [source.timeline(for: .app), source.timeline(for: .server(other))]
        XCTAssertEqual(try later.map { try room($0).online }, [2, 1])
    }

    // MARK: Which server

    func testAWidgetFollowsTheAppUnlessItIsFixed() async throws {
        online([Fixtures.kai], host: "b.example")
        let source = source()
        var timeline = await source.timeline(for: .server(other))
        XCTAssertEqual(timeline.entries.first?.picture.server, other)
        shared.kept?.selected = other
        timeline = await source.timeline(for: .app)
        XCTAssertEqual(timeline.entries.first?.picture.server, other)
        timeline = await source.timeline(for: .server(id))
        XCTAssertEqual(timeline.entries.first?.picture.server, id)
        shared.kept?.selected = nil
        timeline = await source.timeline(for: .app)
        XCTAssertEqual(timeline.entries.first?.picture.server, id)
    }

    func testAWidgetOfARemovedServerFollowsTheApp() async throws {
        online([Fixtures.kai], host: "b.example")
        let source = source()
        _ = await source.timeline(for: .server(other))
        XCTAssertTrue(written.contains("Kai"))
        shared.kept?.servers.removeLast()
        let timeline = await source.timeline(for: .server(other))
        XCTAssertEqual(timeline.entries.first?.picture.server, id)
        XCTAssertEqual(try room(timeline).seats, [Fixtures.alex, Fixtures.sam])
        XCTAssertFalse(written.contains("Kai"))
    }

    func testWithoutAServerThereIsNothingToAsk() async throws {
        let source = source()
        _ = await source.timeline(for: .app)
        XCTAssertTrue(written.contains("Sam"))
        let asked = server.requests.count
        for (none, language) in [(SharedServers(language: "zh-Hant"), "zh-Hant"), (nil, "en")] {
            shared.kept = none
            for choice in [WidgetChoice.app, .server(id)] {
                let timeline = await source.timeline(for: choice)
                let join = WidgetPicture(scene: .door(.join), server: nil, language: language)
                XCTAssertEqual(timeline.entries, [.init(date: evening, picture: join)])
                XCTAssertNil(timeline.reload)
            }
        }
        XCTAssertEqual(server.requests.count, asked)
        XCTAssertFalse(written.contains("Sam"))
    }

    func testAServerWithoutATokenHasToBePairedAgain() async throws {
        let source = source()
        _ = await source.timeline(for: .app)
        let asked = server.requests.count
        shared.kept?.servers[0].token = nil
        let timeline = await source.timeline(for: .app)
        XCTAssertEqual(scene(timeline), .door(.pairAgain))
        XCTAssertEqual(timeline.entries.first?.picture.server, id)
        XCTAssertEqual(minutes(timeline), 60)
        XCTAssertEqual(server.requests.count, asked)
        XCTAssertFalse(written.contains("Sam"))
    }

    // MARK: Failing

    func testTheLastPictureOutlivesTheExtension() async throws {
        _ = await source().timeline(for: .app)
        server.goOffline()
        clock.now = evening + 1800
        var timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        XCTAssertEqual(minutes(timeline), 10)
        clock.now = evening + 2400
        timeline = await source().timeline(for: .app)
        XCTAssertTrue(try room(timeline).offline)
        XCTAssertEqual(try room(timeline).updated, "21:20")
        XCTAssertEqual(try room(timeline).seats, [Fixtures.alex, Fixtures.sam])
        XCTAssertEqual(minutes(timeline), 30)
        server.goOnline()
        timeline = await source().timeline(for: .app)
        XCTAssertFalse(try room(timeline).offline)
    }

    func testAnswersThatSayNothingCountAsNone() async throws {
        for (status, body) in [(200, "<html>"), (200, "{}"), (302, ""), (404, ""), (204, ""), (429, "")] {
            folder = temporaryFolder().appending(path: "widget")
            online([Fixtures.alex])
            clock.now = evening
            _ = await source().timeline(for: .app)
            server.reply("GET", "status", status, body)
            clock.now = evening + 60
            let timeline = await source().timeline(for: .app)
            XCTAssertEqual(try room(timeline).online, 1, "\(status)")
            XCTAssertEqual(minutes(timeline), 10, "\(status)")
        }
    }

    /// As from a proxy without a server behind it.
    func testAnErrorOfTheServerTurnsTheLightsOff() async throws {
        for status in [500, 502, 503, 530] {
            folder = temporaryFolder().appending(path: "widget")
            online([Fixtures.alex])
            _ = await source().timeline(for: .app)
            server.reply("GET", "status", status, "<html>", retryAfter: status == 503 ? 60 : nil)
            let timeline = await source().timeline(for: .app)
            XCTAssertTrue(try room(timeline).offline, "\(status)")
            XCTAssertEqual(try room(timeline).updated, "21:20", "\(status)")
        }
    }

    func testARefusalForgetsTheNamesAndTheEvents() async throws {
        for (name, status, door) in [
            ("status", 401, WidgetDoor.pairAgain), ("events", 401, .pairAgain), ("status", 403, .blocked),
        ] {
            online([Fixtures.alex, Fixtures.sam])
            server.reply("GET", "events", 200, Fixtures.page([death("Sam fell", seq: 2)]))
            _ = await source().timeline(for: .app)
            XCTAssertTrue(written.contains("Sam fell"))
            server.reply("GET", name, status, #"{"error":"unauthorized"}"#)
            let timeline = await source().timeline(for: .app)
            XCTAssertEqual(scene(timeline), .door(door))
            XCTAssertEqual(minutes(timeline), 60)
            XCTAssertFalse(written.contains("Sam"))
        }
    }

    func testEventsThatFailLeaveTheOnesBefore() async throws {
        _ = await source().timeline(for: .app)
        server.reply("GET", "events", 500)
        online([])
        let timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 0)
        XCTAssertEqual(try room(timeline).events?.map(\.long), ["Sam fell"])
        XCTAssertEqual(minutes(timeline), 30)
    }

    /// As before the first unlock after a restart. It must not look like having no server.
    func testALockedPhoneKeepsTheLastPicture() async throws {
        servers.locked = true
        var timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline), WidgetPicture.Room())
        XCTAssertNil(timeline.entries.first?.picture.server)
        XCTAssertEqual(minutes(timeline), 10)
        XCTAssertEqual(server.requests.count, 0)

        servers.locked = false
        _ = await source().timeline(for: .app)
        let asked = server.requests.count
        servers.locked = true
        for choice in [WidgetChoice.app, .server(id), .server(UUID())] {
            timeline = await source().timeline(for: choice)
            XCTAssertEqual(try room(timeline).seats, [Fixtures.alex, Fixtures.sam])
            XCTAssertEqual(timeline.entries.first?.picture.server, id)
            XCTAssertEqual(timeline.entries.first?.picture.language, "zh-Hant")
            XCTAssertEqual(minutes(timeline), 10)
        }
        // That one is still there and was never asked. Its widget must not show the other.
        timeline = await source().timeline(for: .server(other))
        XCTAssertEqual(try room(timeline), WidgetPicture.Room())
        XCTAssertEqual(timeline.entries.first?.picture.server, other)
        XCTAssertEqual(server.requests.count, asked)
    }

    // MARK: Pairing again

    func testAnotherPairingStartsAnew() async throws {
        _ = await source().timeline(for: .app)
        shared.kept?.servers[0] = entry(id, "One", "secret-new", player: Fixtures.sam)
        server.goOffline()
        let timeline = await source().timeline(for: .app)
        let room = try room(timeline)
        XCTAssertTrue(room.offline)
        XCTAssertEqual(room.me, Fixtures.sam)
        XCTAssertEqual(room.seats, [])
        XCTAssertNil(room.events)
        XCTAssertNil(room.updated)
        XCTAssertFalse(written.contains("Sam fell"))
    }

    /// The link that pairs again opens the app, which has the widgets ask with the old token.
    func testAnAnswerToTheOldTokenIsNotShown() async throws {
        server.reply("GET", "status", 401, host: "a.example")
        online([Fixtures.kai], host: "c.example")
        server.hold(matching: "status")
        let source = source()
        async let asking = source.timeline(for: .app)
        await waitFor("the request") { server.requests("GET", "status").count == 1 }
        shared.kept?.servers[0] = entry(id, "One", "secret-new", host: "c.example", player: Fixtures.sam)
        server.release()
        let timeline = await asking
        XCTAssertEqual(try room(timeline).seats, [Fixtures.kai])
        XCTAssertEqual(try room(timeline).me, Fixtures.sam)
        XCTAssertEqual(
            server.requests("GET", "status").map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer secret-one", "Bearer secret-new"])
    }

    /// At the same address, where only the token tells the two pairings apart.
    func testAnAnswerToAnotherTokenIsNotShown() async throws {
        server.hold(matching: "status")
        let source = source()
        async let asking = source.timeline(for: .app)
        await waitFor("the request") { server.requests("GET", "status").count == 1 }
        shared.kept?.servers[0] = entry(id, "One", "secret-new", player: Fixtures.sam)
        server.release()
        let timeline = await asking
        XCTAssertEqual(try room(timeline).me, Fixtures.sam)
        XCTAssertEqual(
            server.requests("GET", "status").map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer secret-one", "Bearer secret-new"])
    }

    func testAnAnswerFromTheOldAddressIsNotShown() async throws {
        server.hold(matching: "status")
        let source = source()
        async let asking = source.timeline(for: .app)
        await waitFor("the request") { server.requests("GET", "status").count == 1 }
        shared.kept?.servers[0] = entry(id, "One", "secret-one", host: "c.example")
        server.release()
        _ = await asking
        XCTAssertEqual(
            server.requests("GET", "status").map { $0.url?.host }, ["a.example", "c.example"])
    }

    func testAWidgetFollowsTheAppWhileItIsAsking() async throws {
        online([Fixtures.kai], host: "b.example")
        server.hold(matching: "status")
        let source = source()
        async let following = source.timeline(for: .app)
        await waitFor("the request") { server.requests("GET", "status").count == 1 }
        shared.kept?.selected = other
        shared.kept?.language = "en"
        server.release()
        let timeline = await following
        XCTAssertEqual(timeline.entries.first?.picture.server, other)
        XCTAssertEqual(timeline.entries.first?.picture.language, "en")
        XCTAssertEqual(try room(timeline).seats, [Fixtures.kai])
        // What the first one said is not lost.
        let first = await source.picture(for: .server(id))
        XCTAssertEqual(try room(first).online, 2)
    }

    func testAnAnswerOfARemovedServerIsNotShown() async throws {
        server.hold(matching: "status")
        let source = source()
        async let asking = source.timeline(for: .app)
        await waitFor("the request") { server.requests("GET", "status").count == 1 }
        shared.kept = SharedServers(language: "en")
        server.release()
        let timeline = await asking
        XCTAssertEqual(scene(timeline), .door(.join))
        XCTAssertFalse(written.contains("Sam"))
    }

    /// Whatever changes meanwhile, there is an end to it.
    func testAListThatNeverRestsIsNotAskedAboutForever() async throws {
        let changing = ChangingServers(entry(id, "One", ""))
        let site = site
        let source = WidgetSource(
            shared: changing, folder: folder, language: "en", timeZone: taipei, now: { evening },
            words: { Catalog.words($0) }, transport: server.transport { _ in },
            head: { try await site.fetch($0) })
        let timeline = await source.timeline(for: .app)
        XCTAssertEqual(try room(timeline).name, "One")
        XCTAssertNil(try room(timeline).online)
        XCTAssertFalse(try room(timeline).offline)
        XCTAssertEqual(minutes(timeline), 10)
        XCTAssertEqual(server.requests("GET", "status").count, 2)
    }

    // MARK: What is written

    func testNoSecretAndNoChatIsWritten() async throws {
        let talk = (3...202).reversed().map {
            Fixtures.msg($0, from: Fixtures.kai, to: Fixtures.alex, text: "private words")
        }
        server.reply("GET", "events", 200, Fixtures.page(talk))
        let first = await source().timeline(for: .app)
        XCTAssertEqual(try room(first).events, [])
        for word in ["private", "Kai", "secret-one", "secret-two"] {
            XCTAssertFalse(written.contains(word), word)
        }
        XCTAssertTrue(written.contains("Alex"))
    }

    func testABrokenFileIsStartedAnew() async throws {
        _ = await source().timeline(for: .app)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { !$0.hasDirectoryPath }
        XCTAssertFalse(files.isEmpty)
        for file in files { try Data("broken".utf8).write(to: file) }
        server.goOffline()
        var timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline).seats, [])
        server.goOnline()
        timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
    }

    // MARK: The picture at once

    func testThePictureAtOnceAsksNobody() async throws {
        var picture = await source().picture(for: .app)
        XCTAssertEqual(try room(picture).name, "One")
        XCTAssertNil(try room(picture).online)
        XCTAssertFalse(try room(picture).offline)
        XCTAssertEqual(server.requests.count, 0)
        _ = await source().timeline(for: .app)
        let asked = server.requests.count
        picture = await source().picture(for: .app)
        XCTAssertEqual(try room(picture).online, 2)
        shared.kept?.servers[0].token = nil
        picture = await source().picture(for: .app)
        XCTAssertEqual(scene(picture), .door(.pairAgain))
        shared.kept = nil
        picture = await source().picture(for: .app)
        XCTAssertEqual(scene(picture), .door(.join))
        XCTAssertEqual(server.requests.count, asked)
    }

    // MARK: The faces

    func testTheFacesOfThoseOnTheSofa() async throws {
        skins([(Fixtures.alex, codes[0]), (Fixtures.sam, codes[1]), (Fixtures.kai, codes[2])])
        site[codes[0]] = DemoServer.alexHead
        let timeline = await source().timeline(for: .app)
        XCTAssertEqual(Set(timeline.faces.keys), [Fixtures.alex.uuid])
        // Kai is not in the game. Sam's cannot be had, and has a letter.
        XCTAssertEqual(Set(site.asked), [codes[0], codes[1]])
        XCTAssertFalse(written.contains(codes[2]))

        // Kept, also over the server being gone.
        server.goOffline()
        clock.now = evening + 7200
        let offline = await source().timeline(for: .app)
        XCTAssertTrue(try room(offline).offline)
        XCTAssertEqual(Set(offline.faces.keys), [Fixtures.alex.uuid])
        let atOnce = await source().picture(for: .app)
        XCTAssertEqual(Set(atOnce.faces.keys), [Fixtures.alex.uuid])
        XCTAssertEqual(site.asked.count, 2)
    }

    func testSkinsAreAskedForWhenSomebodyIsNewOrAfterAnHour() async throws {
        skins([(Fixtures.alex, codes[0]), (Fixtures.sam, codes[1])])
        func asked(after time: TimeInterval) async -> Int {
            clock.now = evening + time
            _ = await source().timeline(for: .app)
            return server.requests("GET", "skins").count
        }
        var count = await asked(after: 0)
        XCTAssertEqual(count, 1)
        count = await asked(after: 3599)
        XCTAssertEqual(count, 1)
        count = await asked(after: 3600)
        XCTAssertEqual(count, 2)
        online([Fixtures.alex, Fixtures.kai])
        count = await asked(after: 3700)
        XCTAssertEqual(count, 3)
        online([])
        count = await asked(after: 9999)
        XCTAssertEqual(count, 3)
    }

    func testAPictureOfAHeadIsKeptForAMonth() async throws {
        online([Fixtures.alex])
        skins([(Fixtures.alex, codes[0])])
        site[codes[0]] = DemoServer.alexHead
        for (days, downloads) in [(0.0, 1), (29, 1), (30, 2)] {
            clock.now = evening + days * 86_400
            let timeline = await source().timeline(for: .app)
            XCTAssertEqual(timeline.faces.count, 1)
            XCTAssertEqual(site.asked.count, downloads, "\(days)")
        }
        // The old one is better than a letter.
        site[codes[0]] = nil
        clock.now = evening + 90 * 86_400
        let timeline = await source().timeline(for: .app)
        XCTAssertEqual(timeline.faces.count, 1)
        XCTAssertEqual(site.asked.count, 3)
    }

    func testFacesThatTakeTooLongAreLetters() async throws {
        skins([(Fixtures.alex, codes[0]), (Fixtures.sam, codes[0])])
        site[codes[0]] = DemoServer.alexHead
        site.hang()
        let started = ContinuousClock.now
        let limits = WidgetSource.Limits(answer: .seconds(5), faces: .seconds(1))
        let timeline = await source(limits).timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        XCTAssertEqual(timeline.faces.count, 0)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        // Two with the same skin are one download.
        XCTAssertEqual(site.asked, [codes[0]])
    }

    func testSkinsThatFailLeaveTheOnesBefore() async throws {
        online([Fixtures.alex])
        skins([(Fixtures.alex, codes[0])])
        site[codes[0]] = DemoServer.alexHead
        _ = await source().timeline(for: .app)
        server.reply("GET", "skins", 404, #"{"error":"not_found"}"#)
        clock.now = evening + 7200
        let timeline = await source().timeline(for: .app)
        XCTAssertEqual(timeline.faces.count, 1)
        XCTAssertEqual(try room(timeline).online, 1)
    }

    // MARK: Where Apple reaches the widgets

    /// `PUT push/widget`, by host.
    private var registered: [String] {
        server.requests("PUT", "push/widget").compactMap { $0.url?.host }
    }

    /// The app was built for Apple, and the system has given the widgets `token`.
    private func push(_ token: UInt8? = 0x0a, status: Int = 204, _ body: String = "") {
        shared.kept?.topic = AppleTopic(topic: "app.ccysoft.mainfo", environment: "production")
        address.token = token.map { Data(repeating: $0, count: 32) }
        server.reply("PUT", "widget", status, body)
    }

    func testTheWidgetsAreRegisteredWithTheServerTheyAsk() async throws {
        push()
        let timeline = await source().timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        XCTAssertEqual(registered, ["a.example"])
        let request = try XCTUnwrap(server.requests("PUT", "push/widget").first)
        XCTAssertEqual(request.url?.absoluteString, "https://a.example/api/v1/push/widget")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-one")
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody)),
            [
                "topic": "app.ccysoft.mainfo", "environment": "production",
                "token": String(repeating: "0a", count: 32),
            ])
    }

    func testTheyAreRegisteredAgainAfterSixHours() async throws {
        push()
        let times: [(TimeInterval, Int)] = [(0, 1), (21_599, 1), (21_600, 2), (21_660, 2)]
        for (time, count) in times {
            clock.now = evening + time
            _ = await source().timeline(for: .app)
            XCTAssertEqual(registered.count, count, "\(time)")
        }
    }

    func testAnotherTokenAnotherPairingAndAnotherServerAreRegisteredAtOnce() async throws {
        push()
        _ = await source().timeline(for: .app)
        push(0x0b)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, ["a.example", "a.example"])
        shared.kept?.servers[0].token = "secret-new"
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, ["a.example", "a.example", "a.example"])
        XCTAssertEqual(
            server.requests("PUT", "push/widget").last?.value(forHTTPHeaderField: "Authorization"),
            "Bearer secret-new")
        shared.kept?.selected = other
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.last, "b.example")
        // The first one still knows.
        _ = await source().timeline(for: .server(id))
        XCTAssertEqual(registered.count, 4)
    }

    /// Without a key for Apple, or from before there were widgets.
    func testAServerThatCannotIsLeftAloneForSixHours() async throws {
        for (status, body) in [(400, #"{"error":"bad_request"}"#), (404, #"{"error":"not_found"}"#)] {
            shared.kept?.servers[0].token = "secret-\(status)"
            push(0x0a, status: status, body)
            let before = registered.count
            let times: [(TimeInterval, UInt8, Int)] = [(0, 0x0a, 1), (21_599, 0x0b, 1), (21_600, 0x0b, 2)]
            for (time, token, count) in times {
                clock.now = evening + time
                address.token = Data(repeating: token, count: 32)
                let timeline = await source().timeline(for: .app)
                XCTAssertEqual(try room(timeline).online, 2)
                XCTAssertEqual(registered.count - before, count, "\(status) \(time)")
            }
            // It may be another one by now.
            shared.kept?.servers[0].token = "secret-again-\(status)"
            _ = await source().timeline(for: .app)
            XCTAssertEqual(registered.count - before, 3, "\(status)")
        }
    }

    func testAnyOtherFailureIsTriedAgainTheNextTime() async throws {
        for status in [500, 502, 429, 401, 200] {
            push(0x0a, status: status)
            let before = registered.count
            for count in 1...2 {
                let timeline = await source().timeline(for: .app)
                XCTAssertEqual(try room(timeline).online, 2)
                XCTAssertEqual(try room(timeline).offline, false)
                XCTAssertEqual(minutes(timeline), 30)
                XCTAssertEqual(registered.count - before, count, "\(status)")
            }
        }
    }

    func testTheTokenTheAppReadIsUsedWhereTheWidgetHasNone() async throws {
        push(nil)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, [])
        shared.kept?.widgetToken = String(repeating: "0c", count: 32)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, ["a.example"])
        // The same one.
        push(0x0c)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, ["a.example"])
    }

    func testABuildThatAppleDoesNotReachRegistersNothing() async throws {
        push()
        shared.kept?.topic = nil
        shared.kept?.widgetToken = String(repeating: "0c", count: 32)
        _ = await source().timeline(for: .app)
        await source().register(Data(repeating: 0x0a, count: 32), for: [.app])
        XCTAssertEqual(registered, [])
    }

    func testAServerThatDoesNotAnswerIsNotAskedForThisToo() async throws {
        push()
        for status in [502, 401, 403] {
            server.reply("GET", "status", status)
            _ = await source().timeline(for: .app)
        }
        XCTAssertEqual(registered, [])
    }

    func testRegisteringDoesNotHoldUpThePicture() async throws {
        push()
        let limits = WidgetSource.Limits(answer: .seconds(5), faces: .milliseconds(50))
        let started = ContinuousClock.now
        let silent = SilentTransport(silent: ["widget"], inner: server.transport { _ in })
        var timeline = await source(limits, transport: silent).timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        // Nor does a system that never says the token.
        address.hang()
        timeline = await source(limits).timeline(for: .app)
        XCTAssertEqual(try room(timeline).online, 2)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        XCTAssertEqual(address.reads, 2)
        XCTAssertEqual(registered, [])
    }

    func testTwoWidgetsOfOneServerRegisterOnce() async throws {
        push()
        let (source, id) = (source(), id)
        async let first = source.timeline(for: .app)
        async let second = source.timeline(for: .server(id))
        _ = await (first, second)
        XCTAssertEqual(registered, ["a.example"])
    }

    func testANewTokenIsRegisteredForWhatTheWidgetsShow() async throws {
        push(nil)
        let token = Data(repeating: 0x0d, count: 32)
        await source().register(token, for: [])
        XCTAssertEqual(registered, [])
        servers.locked = true
        await source().register(token, for: [.app])
        XCTAssertEqual(registered, [])
        servers.locked = false
        await source().register(token, for: [.app, .server(id), .server(other)])
        XCTAssertEqual(Set(registered), ["a.example", "b.example"])
        XCTAssertEqual(registered.count, 2)
        // The system may say the same again, and the widgets find it done.
        await source().register(token, for: [.app])
        push(0x0d)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.count, 2)
    }

    /// The answer to the status was still on its way.
    func testAServerThatIsLeftWhileItAnswersIsNotTold() async throws {
        let one = shared.kept
        let changes: [(String, (inout SharedServers) -> Void)] = [
            ("removed", { ($0.servers, $0.selected) = (Array($0.servers.dropFirst()), nil) }),
            ("paired again", { $0.servers[0].token = "secret-new" }),
            ("at another address", { $0.servers[0].address = URL(string: "https://c.example")! }),
        ]
        for (what, change) in changes {
            shared.kept = one
            push()
            let before = server.requests("PUT", "push/widget").count
            server.hold("GET")
            let asked = server.requests.count
            let source = source()
            async let timeline = source.timeline(for: .app)
            await waitFor("the question") { server.requests.count >= asked + 2 }
            change(&shared.kept!)
            server.release()
            _ = await timeline
            let told = server.requests("PUT", "push/widget").dropFirst(before).map {
                "\($0.url?.host ?? "") \($0.value(forHTTPHeaderField: "Authorization") ?? "")"
            }
            XCTAssertEqual(told.count, 1, what)
            XCTAssertFalse(told.contains("a.example Bearer secret-one"), what)
            shared.kept?.servers = []
            _ = await self.source().timeline(for: .app)
        }
    }

    func testAServerThatIsLeftWhileTheTokenIsReadIsNotTold() async throws {
        push()
        let (shared, servers) = (shared, servers)
        address.meanwhile { shared.kept?.servers.removeFirst() }
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered, ["b.example"])
        // Nor while it cannot be known.
        push(0x0b)
        address.meanwhile { servers.locked = true }
        _ = await source().timeline(for: .app)
        XCTAssertEqual(address.reads, 3)
        XCTAssertEqual(registered, ["b.example"])
    }

    /// Until the app is opened again it has the one of before.
    func testATokenTheSystemHasReplacedIsNotUsedAgain() async throws {
        func token(_ byte: String) -> String { String(repeating: byte, count: 32) }
        func told() throws -> [String] {
            try server.requests("PUT", "push/widget").map {
                try JSONDecoder().decode([String: String].self, from: XCTUnwrap($0.httpBody))["token"] ?? ""
            }
        }
        push(nil)
        shared.kept?.widgetToken = token("0c")
        await source().register(Data(repeating: 0x0d, count: 32), for: [.app])
        XCTAssertEqual(try told(), [token("0d")])
        clock.now = evening + 21_600
        _ = await source().timeline(for: .app)
        XCTAssertEqual(try told(), [token("0d")])
        // Now the app has read it.
        shared.kept?.widgetToken = token("0d")
        _ = await source().timeline(for: .app)
        XCTAssertEqual(try told(), [token("0d"), token("0d")])

        // The same if the widget could read the new one once.
        push(0x0e)
        _ = await source().timeline(for: .app)
        push(nil)
        clock.now = evening + 43_200
        _ = await source().timeline(for: .app)
        XCTAssertEqual(try told(), [token("0d"), token("0d"), token("0e")])
        XCTAssertFalse(written.contains(token("0d")))

        // The system may go back to it.
        await source().register(Data(repeating: 0x0d, count: 32), for: [.app])
        clock.now = evening + 64_800
        _ = await source().timeline(for: .app)
        XCTAssertEqual(try told().suffix(2), [token("0d"), token("0d")])
        XCTAssertEqual(try told().count, 5)
    }

    func testAReplacedTokenIsNotUsedAlthoughNobodyWasToldOfTheNewOne() async throws {
        // The server is left alone for now.
        push(nil, status: 400, #"{"error":"bad_request"}"#)
        shared.kept?.widgetToken = String(repeating: "0c", count: 32)
        _ = await source().timeline(for: .app)
        await source().register(Data(repeating: 0x0d, count: 32), for: [.app])
        XCTAssertEqual(registered.count, 1)
        push(nil)
        clock.now = evening + 21_600
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.count, 1)

        // The system does not say which widgets there are.
        shared.kept?.widgetToken = String(repeating: "0d", count: 32)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.count, 2)
        await source().register(Data(repeating: 0x0e, count: 32), for: [])
        clock.now = evening + 43_200
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.count, 2)
    }

    /// It lets anyone with the key of the owner of a server wake the phone.
    func testTheTokenIsNotWritten() async throws {
        push()
        shared.kept?.widgetToken = String(repeating: "0c", count: 32)
        _ = await source().timeline(for: .app)
        XCTAssertEqual(registered.count, 1)
        for word in [String(repeating: "0a", count: 32), String(repeating: "0c", count: 32), "secret"] {
            XCTAssertFalse(written.contains(word), word)
        }
        // What is of a removed server goes with it.
        XCTAssertTrue(written.contains(id.uuidString))
        shared.kept?.servers.removeFirst()
        shared.kept?.selected = other
        _ = await source().timeline(for: .app)
        XCTAssertFalse(written.contains(id.uuidString))
    }

    /// More bytes than are allowed, from a server or whatever is in front of it.
    func testNoMoreIsReadThanAllowed() async throws {
        func stream(_ count: Int) -> AsyncStream<UInt8> {
            AsyncStream { continuation in
                for _ in 0..<count { continuation.yield(65) }
                continuation.finish()
            }
        }
        let all = try await HeadPicture.collect(stream(100), upTo: 100)
        XCTAssertEqual(all.count, 100)
        do {
            _ = try await HeadPicture.collect(stream(101), upTo: 100)
            XCTFail("too much was taken")
        } catch {
            XCTAssertTrue(error is HeadPicture.TooLarge)
        }
    }
}
