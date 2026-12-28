import Foundation
import WaypostKit

/// Where someone is in the quests: on the list of what can be done or on the map of a chapter, with
/// a sheet over either. It outlives the list, which is as it was left on the way back.
struct QuestNav: Equatable {
    enum Sheet: Identifiable {
        case chapters, quest
        var id: Self { self }
    }

    /// The chapter on the map. `nil` for the list.
    private(set) var chapter: String?
    /// The quest marked on the map.
    var selected: String?
    var sheet: Sheet?
    /// The quest of the sheet. It stays while the sheet closes, which still shows it.
    private(set) var reading: String?

    var showsAllHalf = false
    var showsUnclaimed = false
    private var openSections: Set<String> = []
    /// How far the list was scrolled when it was left, in points.
    var listTop = 0.0

    func isOpen(_ section: String) -> Bool { openSections.contains(section) }

    mutating func toggle(_ section: String) {
        if openSections.remove(section) == nil { openSections.insert(section) }
    }

    /// Opens the map of a chapter.
    mutating func show(_ chapter: String) {
        sheet = nil
        guard chapter != self.chapter else { return }
        self.chapter = chapter
        selected = nil
    }

    mutating func read(_ quest: String) {
        reading = quest
        sheet = .quest
    }

    /// From what a quest says to one that comes before it. A map under the sheet goes along.
    mutating func follow(_ quest: String, in chapter: String) {
        reading = quest
        guard self.chapter != nil else { return }
        self.chapter = chapter
        selected = quest
    }

    /// From what a quest says to its place on the map.
    mutating func locate(_ quest: String, in chapter: String) {
        sheet = nil
        self.chapter = chapter
        selected = quest
    }

    /// From the map to the list, which is as it was left.
    mutating func back() {
        chapter = nil
        selected = nil
        sheet = nil
    }

    /// Leaves what is no longer there, after the page or the book changed.
    mutating func keep(
        on page: QuestModel.Page, chapter hasChapter: (String) -> Bool, quest hasQuest: (String) -> Bool
    ) {
        switch page {
        case .ready: break
        case .none:
            sheet = nil
            return
        // Nothing is known yet, or no longer.
        case .loading, .offline: return
        }
        if let chapter, !hasChapter(chapter) {
            self.chapter = nil
            selected = nil
        }
        if let selected, !hasQuest(selected) { self.selected = nil }
        if sheet == .quest, reading.map(hasQuest) != true { sheet = nil }
    }
}

/// How the lists put what the model has.
enum QuestLists {
    /// Those shown before "all" is asked for.
    static let short = 5
    static let foldLimit = 20

    /// What is nearly done first, else in the order of the book.
    static func ranked(_ half: [QuestHalfEntry]) -> [QuestHalfEntry] {
        half.enumerated().sorted {
            ($1.element.percent, $0.offset) < ($0.element.percent, $1.offset)
        }.map(\.element)
    }

    static func foldsByChapter(_ list: QuestList) -> Bool { list.count > foldLimit }
}

/// How far one task of a quest is.
struct QuestCount: Equatable {
    let have, most: Int64

    var isMet: Bool { most > 0 && have >= most }
    /// 0 to 1.
    var part: Double { most > 0 ? Double(have) / Double(most) : 0 }

    /// `progress` comes with another answer than `tasks`, so either can be the longer one.
    static func of(_ tasks: [QuestTask], progress: [Int64]?, isDone: Bool) -> [QuestCount] {
        tasks.enumerated().map { index, task in
            let most = max(0, task.max)
            let said = progress.flatMap { index < $0.count ? $0[index] : nil } ?? 0
            return QuestCount(have: isDone ? most : min(max(0, said), most), most: most)
        }
    }
}
