import Foundation
import MainfoKit

// What a widget shows, without anything of WidgetKit or a view, so that it can be tested in the
// app and on Linux.

/// One event as a widget tells it.
struct WidgetLine: Equatable, Sendable {
    let type: EventType
    /// For the small one, which has two short lines of room.
    let short: String
    let long: String
    /// The time, or the date if it was on another day.
    let when: String
}

/// Words in the language of the app. The system may run the extension in another.
struct WidgetWords: Sendable {
    /// Keys of the catalog.
    enum Key: String, CaseIterable {
        case started = "Server started"
        case stopped = "Server stopped"
        case completed = "%@ completed %@"
        case reached = "%@ reached %@"
        case online = "Online %lld"
        case nobody = "Nobody is online"
        case offline = "Offline"
        case updated = "Last updated %@"
        case nothing = "No activity yet"
        case me = "Me"
        case join = "Join a server"
        case pairAgain = "Pair again to continue"
        case blocked = "You cannot use this server"
    }

    /// `zh-Hant` or `en`.
    let language: String
    private let words: [Key: String]

    init(language: String) { self.init(language: language, find: Self.table(language)) }

    /// `find` gives the words for a key.
    init(language: String, find: (String) -> String) {
        self.language = language
        words = Dictionary(uniqueKeysWithValues: Key.allCases.map { ($0, find($0.rawValue)) })
    }

    /// The table of one language. `String(localized:)` always takes that of the system.
    private static func table(_ language: String) -> (String) -> String {
        let bundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
        return { bundle?.localizedString(forKey: $0, value: nil, table: nil) ?? $0 }
    }

    subscript(key: Key) -> String { words[key] ?? key.rawValue }

    /// `players` are the names that are not to be taken for a mob.
    func line(
        _ event: ServerEvent, players: Set<String>, at now: Date, timeZone: TimeZone
    ) -> WidgetLine {
        let body = EventWords.body(of: event, players: players, chinese: language == "zh-Hant")
        let short: String
        let long: String
        switch event.type {
        case .serverStart: (short, long) = (self[.started], self[.started])
        case .serverStop: (short, long) = (self[.stopped], self[.stopped])
        case .advancement: (short, long) = (body, sentence(.reached, event.player, body))
        case .quest: (short, long) = (body, sentence(.completed, event.player, body))
        default: (short, long) = (death(event, body, players), body)
        }
        let time = Date(timeIntervalSince1970: Double(event.time) / 1000)
        return WidgetLine(
            type: event.type, short: Self.clipped(short), long: Self.clipped(long),
            when: WidgetClock.text(time, at: now, timeZone: timeZone))
    }

    /// More than there is room for. What a server sends has no limit of its own, and laying out a
    /// megabyte of it may take all that the extension has.
    /// Not by characters, as one can have any number of accents.
    static func clipped(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(200)))
    }

    private func sentence(_ key: Key, _ player: Player?, _ title: String) -> String {
        // The server cannot always tell who finished a quest.
        guard let player else { return title }
        return GameText.fill(self[key], [player.name, title]) ?? title
    }

    /// The mob alone, or what happened without the name of who died.
    private func death(_ event: ServerEvent, _ body: String, _ players: Set<String>) -> String {
        if let mob = Self.mob(behind: event, players) {
            return language == "zh-Hant" ? GameText.mobs[mob] ?? mob : mob
        }
        // The game may put the team before the name, and then says it so in the arguments.
        for name in [event.args?.first, event.player?.name].compactMap(\.self)
        where !name.isEmpty && body.hasPrefix(name) {
            let rest = body.dropFirst(name.count)
            // "Sam" is not the start of "Samuel".
            if let next = rest.first, next.isASCII, next.isLetter || next.isNumber || next == "_" {
                continue
            }
            let words = rest.trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { return words.prefix(1).uppercased() + words.dropFirst() }
        }
        return body.isEmpty ? event.player?.name ?? "" : body
    }

    /// With `.player` at its end a key names whoever was near, such as the one who was fled from.
    /// These are the ones that blame them all the same.
    private static let blaming: Set<String> = [
        "death.attack.cramming.player", "death.attack.dragonBreath.player",
        "death.attack.explosion.player", "death.attack.freeze.player",
    ]

    /// `nil` for a player, whose name alone would look like that of who died.
    private static func mob(behind event: ServerEvent, _ players: Set<String>) -> String? {
        guard let key = event.key, let args = event.args, args.count > 1 else { return nil }
        let name = args[1]
        guard !name.isEmpty, !players.contains(name),
            // The arguments can have more than the sentence says, such as the block that fell.
            event.text?.contains(name) == true,
            key != "death.attack.player", key != "death.attack.player.item",
            // Its second argument is a link.
            key != "death.attack.badRespawnPoint.message",
            !key.hasSuffix(".player") || blaming.contains(key)
        else { return nil }
        return name
    }
}

extension WidgetDoor {
    var words: WidgetWords.Key {
        switch self {
        case .join: .join
        case .pairAgain: .pairAgain
        case .blocked: .blocked
        }
    }
}

extension WidgetWords {
    /// For where there is no room for one line. The system would end the first one in 伺服器.
    func lines(of door: WidgetDoor) -> String {
        self[door.words].replacing("使用這個", with: "使用\n這個")
    }

    /// All of a widget in one go, as it is one thing to tap. While the phone keeps names and events
    /// to itself, they are `hidden` here too.
    func spoken(_ picture: WidgetPicture, wide: Bool, hidden: Bool) -> String {
        guard case .room(let room) = picture.scene else {
            if case .door(let door) = picture.scene { return self[door.words] }
            return ""
        }
        var parts: [String] = []
        if !hidden { parts.append(room.name) }
        if room.offline {
            parts.append(self[.offline])
        } else if let online = room.online {
            parts.append(
                online == 0
                    ? self[.nobody] : self[.online].replacing("%lld", with: String(online)))
        }
        if let updated = room.updated {
            parts.append(GameText.fill(self[.updated], [updated]) ?? updated)
        }
        if !hidden {
            parts += room.seats.map(\.name)
            // The small one has no room for them without the server.
            if let events = room.events, wide || !room.offline {
                if events.isEmpty { parts.append(self[.nothing]) }
                for event in events.prefix(wide ? 2 : 1) { parts += [event.long, event.when] }
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension WidgetLine {
    /// The words with a line break where a word ends, if they need two lines and it can be done.
    /// Chinese has no spaces, and the system would as soon leave the last character of a word alone
    /// on the second line.
    func lines(small: Bool, fits: (String) -> Bool) -> String {
        let text = small ? short : long
        guard !fits(text) else { return text }
        let all = Array(text)
        for end in ends(all, small: small).reversed() {
            let first = String(all[..<end]).trimmingCharacters(in: .whitespaces)
            let second = String(all[end...]).trimmingCharacters(in: .whitespaces)
            if fits(first), fits(second) { return first + "\n" + second }
        }
        return text
    }

    /// The words, and in how many lines to draw them. The letters may shrink to `least` of their
    /// size, and `measure` is for all of it. Slightly smaller ones are better than a word in two
    /// parts, and the system only makes them smaller for a line it is not allowed to break.
    func fitted(
        small: Bool, width: Double, least: Double, measure: (String) -> Double
    ) -> (text: String, lines: Int) {
        let text = small ? short : long
        if measure(text) * 0.93 <= width { return (text, 1) }
        for scale in [0.93, 0.85, 0.77] where scale >= least {
            let lines = lines(small: small) { measure($0) * scale <= width }
            if lines.contains("\n") { return (lines, 2) }
        }
        return (text, 2)
    }

    /// Where the second line may start.
    private func ends(_ all: [Character], small: Bool) -> [Int] {
        switch type {
        case .death:
            // Before 炸死了 or 摔下來, which nearly all of them end with, or 被燒死了.
            var verb = all.last.map("了來".contains) == true ? all.count - 3 : nil
            if let at = verb, at > 0, all[at - 1] == "被" { verb = at - 1 }
            return (1..<max(all.count, 1)).filter {
                "的時裡後".contains(all[$0 - 1]) || all[$0] == "用" || $0 == verb
            }
        case .quest, .advancement:
            // Before the title, or in the middle of one that is by itself.
            if !small { return long.count > short.count && long.hasSuffix(short) ? [all.count - short.count] : [] }
            return all.allSatisfy(GameText.isChinese) ? [(all.count + 1) / 2] : []
        default:
            return []
        }
    }
}

enum WidgetClock {
    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// 21:20, or 12/28 if that is on another day than `now`.
    static func text(_ time: Date, at now: Date, timeZone: TimeZone) -> String {
        let calendar = calendar(timeZone)
        if calendar.isDate(time, inSameDayAs: now) {
            return ClockTime.text(Int64(time.timeIntervalSince1970 * 1000), timeZone: timeZone)
        }
        return time.formatted(
            Date.VerbatimFormatStyle(
                format: "\(month: .defaultDigits)/\(day: .defaultDigits)", timeZone: timeZone,
                calendar: calendar))
    }
}
