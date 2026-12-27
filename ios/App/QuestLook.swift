import Foundation

/// How a quest is drawn, everywhere it is shown.
enum QuestMark: Hashable, Sendable {
    /// With a reward this player has not taken yet, or without.
    case done(unclaimed: Bool)
    /// 0 to 100.
    case half(percent: Int)
    case open
    /// Something before it is missing, even if there is some progress, as in the game.
    case locked
}

/// Where a chapter was looked at.
struct QuestPlace: Codable, Hashable, Sendable {
    var chapter: String
    /// The middle of the visible part, in the units of the game.
    var x, y: Double
    /// Points on the screen for one unit of the game.
    var unit: Double
}
