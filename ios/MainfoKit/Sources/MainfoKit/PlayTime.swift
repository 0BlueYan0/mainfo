/// Who has played the longest, as `GET /api/v1/playtime` answers. `protocol/README.md` says what
/// each list covers.
public struct PlayTimes: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let rank: Int
        public let player: Player
        /// Seconds.
        public let active: Int
        public let afk: Int
        /// Only in `all`: from before the server counted.
        public let before: Int?

        /// The time the ranks go by.
        public var counted: Int {
            let (sum, overflow) = active.addingReportingOverflow(before ?? 0)
            // Adding the two must not trap, whatever a server sends.
            return overflow ? (active > 0 ? .max : .min) : sum
        }
    }

    public let podium, today, week, month, all: [Entry]
}
