import Foundation
import MainfoKit

// Without a view of its own, so that a widget can say the same.

/// The words of an event that come from the game.
enum EventWords {
    static var chinese: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    }

    /// Death messages and advancement names are translated, and quests are called as on their page.
    /// Everything else is as sent.
    static func body(
        of event: ServerEvent, players: Set<String>, chinese: Bool = Self.chinese
    ) -> String {
        let body = event.text ?? ""
        guard chinese else { return body }
        switch event.type {
        case .death:
            return GameText.death(key: event.key, args: event.args, text: body, players: players)
        case .advancement:
            return GameText.advancement(key: event.key, text: body)
        case .quest:
            return event.textZh ?? body
        default:
            return body
        }
    }
}

extension EventType {
    var icon: Icon {
        switch self {
        case .chat: .chat
        case .msg: .message
        case .join: .join
        case .leave: .leave
        case .death: .death
        case .advancement: .advancement
        case .quest: .quest
        case .serverStart: .start
        case .serverStop: .stop
        }
    }
}

/// Always 21:22, as in the design, whatever clock the phone is set to.
enum ClockTime {
    static func text(_ milliseconds: Int64, timeZone: TimeZone = .current) -> String {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(
            Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: timeZone, calendar: Calendar(identifier: .gregorian)))
    }
}

/// Who gets a place on the sofa, and how many do not.
struct SofaSeats {
    let players: [Player]
    let more: Int

    init(_ online: [Player]) {
        players = Array(online.prefix(3))
        more = online.count - players.count
    }
}
