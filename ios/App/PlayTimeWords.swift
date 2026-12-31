import Foundation

/// A time that was played, as it is written: `3 h 20 min`.
struct PlayTimeWords {
    private let minutes, hours, both: String

    /// `find` gives the words for a key of the catalog.
    init(find: @escaping (String) -> String) {
        minutes = find("%lld min")
        hours = find("%lld h")
        both = find("%lld h %lld min")
    }

    /// In the language of the app.
    static var app: PlayTimeWords {
        PlayTimeWords { Bundle.main.localizedString(forKey: $0, value: nil, table: nil) }
    }

    /// Whole minutes, cut off. From 100 hours on the minutes are left out.
    func text(_ seconds: Int) -> String {
        let seconds = max(seconds, 0)
        let hour = seconds / 3600
        let minute = seconds % 3600 / 60
        if hour == 0 { return String(format: minutes, Int64(minute)) }
        if hour >= 100 || minute == 0 { return String(format: hours, Int64(hour)) }
        return String(format: both, Int64(hour), Int64(minute))
    }
}
