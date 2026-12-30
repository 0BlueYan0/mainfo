import Foundation
import MainfoKit

/// What the system is given to show until it asks again.
struct WidgetTimeline: Sendable {
    struct Entry: Equatable, Sendable {
        let date: Date
        let picture: WidgetPicture
    }

    var entries: [Entry]
    /// Of those on the seats. Without one they have a letter.
    var faces: [UUID: HeadImage] = [:]
    /// `nil` if there is nothing to ask before the app says so.
    var reload: Date?
}

/// What asking a server came to.
enum WidgetAnswer: Sendable {
    /// Without the events if only those failed.
    case fresh(ServerStatus, [ServerEvent]?)
    /// Something says that the server is not there.
    case down
    /// No answer, or nothing that can be read. It may be the phone that has no network.
    case silent
    case refused(WidgetDoor)

    init(_ status: Result<ServerStatus, any Error>, _ events: Result<[ServerEvent], any Error>) {
        switch (Self.door(status), Self.door(events), status) {
        case (let door?, _, _), (nil, let door?, _): self = .refused(door)
        case (_, _, .success(let status)): self = .fresh(status, try? events.get())
        case (_, _, .failure(let error)): self = Self.isDown(error) ? .down : .silent
        }
    }

    private static func door(_ result: Result<some Any, any Error>) -> WidgetDoor? {
        guard case .failure(let error) = result else { return nil }
        return switch error as? APIError {
        case .unauthorized: .pairAgain
        case .notAllowed: .blocked
        default: nil
        }
    }

    /// Any 5xx. A proxy without a server behind it answers one too.
    private static func isDown(_ error: any Error) -> Bool {
        switch error as? APIError {
        case .server(let status): (500...599).contains(status)
        case .busy, .pushFailed: true
        default: false
        }
    }
}

enum WidgetSchedule {
    static let usual: TimeInterval = 30 * 60
    static let retry: TimeInterval = 10 * 60
    static let refused: TimeInterval = 60 * 60
    /// How long a server is not told again where Apple reaches the widgets.
    static let registered: TimeInterval = 6 * 60 * 60
    /// After this long without an answer a widget says when the last one was.
    static let old: TimeInterval = 60 * 60

    /// Whether `time` is `span` or longer ago. A time that is as far ahead was noted before the
    /// clock of the phone was set back, and counts too, or it would hold until then.
    static func isOver(_ span: TimeInterval, since time: Date, at now: Date) -> Bool {
        now >= time + span || time >= now + span
    }

    /// The picture of now, and those of when it will look different without another answer: the
    /// hour is over, and what happened today happened yesterday. The system may ask much later than
    /// it is told to.
    static func entries(
        of snapshot: WidgetSnapshot, server: UUID, from now: Date, words: WidgetWords,
        timeZone: TimeZone
    ) -> [WidgetTimeline.Entry] {
        let calendar = WidgetClock.calendar(timeZone)
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        let later = [snapshot.fetched.map { $0 + old }, midnight].compactMap(\.self).filter { $0 > now }
        var entries: [WidgetTimeline.Entry] = []
        for date in [now] + later.sorted() {
            let picture = snapshot.picture(server, at: date, words, timeZone)
            if picture != entries.last?.picture { entries.append(.init(date: date, picture: picture)) }
        }
        return entries
    }
}

extension WidgetSnapshot {
    /// Notes an answer and says when to ask again.
    mutating func take(_ answer: WidgetAnswer, at now: Date) -> Date {
        switch answer {
        case .fresh(let status, let events):
            refresh(status, events)
            (refused, offline, failing, fetched) = (nil, false, nil, now)
            return now + WidgetSchedule.usual
        case .refused(let door):
            self = WidgetSnapshot(pairing: pairing, me: me, name: name)
            refused = door
            return now + WidgetSchedule.refused
        case .down, .silent:
            // The last thing it said is still true.
            if refused != nil { return now + WidgetSchedule.refused }
        }

        // By the time and not by how often: opening and closing the app in a lift fails twice.
        let first = failing.flatMap { $0 > now ? nil : $0 } ?? now
        failing = first
        let early = !WidgetSchedule.isOver(WidgetSchedule.retry, since: first, at: now)
        let recent = fetched.map { !WidgetSchedule.isOver(WidgetSchedule.old, since: $0, at: now) }
        if case .silent = answer {
            // The last picture stays, whether that was lit or not.
            if early && recent == true { return now + WidgetSchedule.retry }
            offline = true
            // Nobody is told anything yet by a widget that has just been put there.
            return now + (early && recent == nil ? WidgetSchedule.retry : WidgetSchedule.usual)
        }
        offline = true
        return now + (early ? WidgetSchedule.retry : WidgetSchedule.usual)
    }

    fileprivate func picture(
        _ server: UUID, at now: Date, _ words: WidgetWords, _ timeZone: TimeZone
    ) -> WidgetPicture {
        if let refused {
            return WidgetPicture(scene: .door(refused), server: server, language: words.language)
        }
        var room = WidgetPicture.Room()
        room.name = WidgetWords.clipped(name)
        room.me = me
        room.offline = offline
        // Three have a seat each. With more, the third seat is for how many do not fit. Without the
        // server nobody can say how many there are.
        let crowd = online > 3 && !offline
        room.seats = crowd ? Array(seats.prefix(2)) : seats
        room.more = crowd ? online - 2 : 0
        room.events = events?.map { words.line($0, players: names, at: now, timeZone: timeZone) }
        if let fetched {
            if !offline { room.online = online }
            if offline || WidgetSchedule.isOver(WidgetSchedule.old, since: fetched, at: now) {
                room.updated = WidgetClock.text(fetched, at: now, timeZone: timeZone)
            }
        }
        return WidgetPicture(scene: .room(room), server: server, language: words.language)
    }
}
