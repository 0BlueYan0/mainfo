import Foundation
import Observation
import WaypostKit
#if canImport(ImageIO)
import CoreGraphics
#endif

/// A quest with some progress.
struct QuestHalfEntry: Hashable, Identifiable, Sendable {
    let quest: Quest
    let chapter: QuestChapter
    /// 0 to 100.
    let percent: Int
    var id: String { quest.id }
}

/// The quests of one chapter in a list.
struct QuestSection: Hashable, Identifiable, Sendable {
    let chapter: QuestChapter
    let quests: [Quest]
    var id: String { chapter.id }
}

struct QuestList: Hashable, Sendable {
    var sections: [QuestSection] = []
    var count = 0
}

struct QuestChapterRow: Hashable, Identifiable, Sendable {
    let chapter: QuestChapter
    /// Without the links, which count in their own chapter.
    let done, total: Int
    var id: String { chapter.id }
}

struct QuestChapterGroup: Hashable, Identifiable, Sendable {
    /// `nil` for the chapters before all groups.
    let group: QuestGroup?
    let chapters: [QuestChapterRow]
    var id: String { group?.id ?? "" }
}

/// All that is looked up in a book and a state, made once when either changes: a big pack has
/// thousands of quests, too many to go through whenever the screen is drawn.
///
/// Nothing of the server is taken for granted. An id that comes twice counts the first time, and no
/// list follows `needs` further than one step, so that quests that need each other do no harm.
struct QuestIndex: Sendable {
    private(set) var half: [QuestHalfEntry] = []
    private(set) var unclaimed = QuestList()
    private(set) var open = QuestList()
    private(set) var chapters: [QuestChapterGroup] = []
    private var quests: [String: (quest: Quest, chapter: QuestChapter)] = [:]
    private var bookChapters: [String: QuestChapter] = [:]
    private var marks: [String: QuestMark] = [:]
    private var progress: [String: QuestProgress.Half] = [:]

    init() {}

    init(book: QuestBook, progress state: QuestProgress) {
        progress = Dictionary(state.half.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [QuestChapterRow] = []
        for chapter in book.chapters where bookChapters[chapter.id] == nil {
            bookChapters[chapter.id] = chapter
            var done = 0
            var total = 0
            var unclaimedHere: [Quest] = []
            var openHere: [Quest] = []
            for quest in chapter.quests where quests[quest.id] == nil {
                quests[quest.id] = (quest, chapter)
                total += 1
                let mark = mark(quest.id, state)
                marks[quest.id] = mark
                if case .done(let waiting) = mark {
                    done += 1
                    if waiting { unclaimedHere.append(quest) }
                } else if let some = progress[quest.id] {
                    half.append(
                        QuestHalfEntry(
                            quest: quest, chapter: chapter, percent: Self.percent(some.percent)))
                } else if mark == .open {
                    openHere.append(quest)
                }
            }
            Self.add(unclaimedHere, of: chapter, to: &unclaimed)
            Self.add(openHere, of: chapter, to: &open)
            rows.append(QuestChapterRow(chapter: chapter, done: done, total: total))
        }
        // An empty id is that of the chapters without a group.
        let groups = Set(book.groups.map(\.id)).subtracting([""])
        let first = rows.filter { row in row.chapter.group.map { !groups.contains($0) } ?? true }
        if !first.isEmpty { chapters.append(QuestChapterGroup(group: nil, chapters: first)) }
        let grouped = Dictionary(grouping: rows) { $0.chapter.group ?? "" }
        var listed: Set<String> = []
        for group in book.groups where groups.contains(group.id) && listed.insert(group.id).inserted {
            if let inside = grouped[group.id] {
                chapters.append(QuestChapterGroup(group: group, chapters: inside))
            }
        }
    }

    /// Away from the screen.
    static func build(_ book: QuestBook, _ progress: QuestProgress) async -> QuestIndex {
        QuestIndex(book: book, progress: progress)
    }

    private static func percent(_ value: Int) -> Int { min(max(value, 0), 100) }

    private static func add(_ quests: [Quest], of chapter: QuestChapter, to list: inout QuestList) {
        guard !quests.isEmpty else { return }
        list.sections.append(QuestSection(chapter: chapter, quests: quests))
        list.count += quests.count
    }

    private func mark(_ id: String, _ state: QuestProgress) -> QuestMark {
        if state.done.contains(id) { return .done(unclaimed: state.unclaimed.contains(id)) }
        if let some = progress[id] {
            return some.isLocked ? .locked : .half(percent: Self.percent(some.percent))
        }
        return state.open.contains(id) ? .open : .locked
    }

    func mark(of quest: String) -> QuestMark { marks[quest] ?? .locked }
    func progress(of quest: String) -> QuestProgress.Half? { progress[quest] }
    func quest(_ id: String) -> (quest: Quest, chapter: QuestChapter)? { quests[id] }
    func chapter(_ id: String) -> QuestChapter? { bookChapters[id] }
}

/// The quests of one server: what is kept on the phone first, then what the server says, asked for
/// while the tab is on screen and the app in front.
@MainActor @Observable
final class QuestModel {
    enum Page: Equatable {
        case loading
        /// The server has no quests.
        case none
        /// Out of reach, with nothing kept.
        case offline
        case ready
    }

    /// What a quest says, which comes with its chapter.
    enum Details: Equatable {
        case loading
        case content(QuestDetail)
        case offline
    }

    static let pace = Duration.seconds(30)
    /// While the server still reads the quests.
    static let busyPace = Duration.seconds(2)
    /// At least half a minute of them, far more than the largest pack took.
    static let busyLimit = 15
    static let pictureBatch = 64
    static let pictureLimit = 1024

    private struct Chapter {
        /// The `book` it was last confirmed under.
        var tag: String
        let etag: String?
        let quests: [String: QuestDetail]
        let icons: [String]

        init(tag: String, etag: String?, _ details: QuestDetails) {
            self.tag = tag
            self.etag = etag
            quests = Dictionary(details.quests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            icons = details.icons
        }
    }

    private enum Outcome {
        case ok, busy, gone
    }

    private(set) var page = Page.loading
    /// What is shown is what was kept, and the server does not answer now.
    private(set) var isStale = false
    /// When the server last said what is shown.
    private(set) var asOf: Date?
    private(set) var book: QuestBook?
    private var index = QuestIndex()
    private var chapterDetails: [String: Chapter] = [:]
    private var unreachable: Set<String> = []
    private var pictures: [String: QuestImage] = [:]
    private var keptPlace: QuestPlace?

    /// Waits between two questions. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    @ObservationIgnored private var progress: QuestProgress?
    @ObservationIgnored private var stateETag: String?
    @ObservationIgnored private var bookETag: String?
    @ObservationIgnored private var bookTag: String?
    /// A chapter of the book was gone, so the book is asked for whatever its tag says.
    @ObservationIgnored private var bookSuspect = false
    /// Whether `index` is that of `book` and `progress`.
    @ObservationIgnored private var indexed = false
    @ObservationIgnored private var openID: String?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var active = false
    /// The tab or the app was left, and pictures wait. Not so for a model never yet on screen.
    @ObservationIgnored private var away = false
    /// The server turned this device away. The timeline sees to pairing again.
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var discarded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    /// Asked for again while a question was on its way, whose answer may be older than the reason.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Answers in a row that said to ask again in a moment.
    @ObservationIgnored private var busyAnswers = 0
    /// Such an answer came for a chapter while a round was under way.
    @ObservationIgnored private var chapterWaits = false
    @ObservationIgnored private var confirming: [String: Task<Outcome, Never>] = [:]
    /// Pictures the server said it does not know, not asked for again until the book changes.
    @ObservationIgnored private var unknown: Set<String> = []
    /// Pictures wanted and not there yet, those of `queue` and of the batch on its way.
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var queue: [String] = []
    /// Pictures that did not arrive, tried again after the next round that gets through.
    @ObservationIgnored private var missed: Set<String> = []
    @ObservationIgnored private var pump: Task<Void, Never>?
    /// Oldest first, to know which to let go.
    @ObservationIgnored private var held: [String] = []
    /// Times the book changed.
    @ObservationIgnored private var editions = 0

    private let client: APIClient
    private let language: String
    /// `nil` for the demo, which keeps nothing.
    private let store: QuestStore?
    private let placeKey: String?
    private let defaults: UserDefaults

    init(
        client: APIClient, language: String, store: QuestStore?, placeKey: String?,
        defaults: UserDefaults = .standard
    ) {
        self.client = client
        self.language = language
        self.store = store
        self.placeKey = placeKey
        self.defaults = defaults
        keptPlace = placeKey.flatMap { Self.place(from: defaults.dictionary(forKey: $0)) }
    }

    // MARK: What the screens show

    /// Every quest with some progress, also the locked ones, in the order of the book.
    var half: [QuestHalfEntry] { index.half }
    var unclaimed: QuestList { index.unclaimed }
    var open: QuestList { index.open }
    var chapters: [QuestChapterGroup] { index.chapters }

    func mark(of quest: String) -> QuestMark { index.mark(of: quest) }

    func progress(of quest: String) -> QuestProgress.Half? { index.progress(of: quest) }

    /// `nil` for a quest that is not in the book, such as a secret one a link points at.
    func quest(_ id: String) -> (quest: Quest, chapter: QuestChapter)? { index.quest(id) }
    func chapter(_ id: String) -> QuestChapter? { index.chapter(id) }

    func row(of chapter: String) -> QuestChapterRow? {
        for group in index.chapters {
            if let row = group.chapters.first(where: { $0.id == chapter }) { return row }
        }
        return nil
    }

    /// The quests before this one that are not done yet.
    func missing(for quest: String) -> [Quest] {
        (index.quest(quest)?.quest.needs ?? []).compactMap { need in
            if case .done = index.mark(of: need) { return nil }
            return index.quest(need)?.quest
        }
    }

    /// What a quest says. It comes once its chapter was opened.
    func details(of quest: String) -> Details {
        guard let chapter = index.quest(quest)?.chapter.id else { return .offline }
        if let kept = chapterDetails[chapter] {
            if let detail = kept.quests[quest] { return .content(detail) }
            // Confirmed and not spoken of: nothing more is coming.
            if kept.tag == bookTag { return .offline }
        }
        return unreachable.contains(chapter) || refused ? .offline : .loading
    }

    /// Where a chapter was looked at last, unless that chapter is gone.
    var place: QuestPlace? {
        get { keptPlace.flatMap { index.chapter($0.chapter) == nil ? nil : $0 } }
        set {
            guard !discarded else { return }
            keptPlace = newValue.flatMap { Self.isPlace($0) ? $0 : nil }
            guard let placeKey else { return }
            guard let place = keptPlace else { return defaults.removeObject(forKey: placeKey) }
            defaults.set(
                ["chapter": place.chapter, "x": place.x, "y": place.y, "unit": place.unit],
                forKey: placeKey)
        }
    }

    private static func isPlace(_ place: QuestPlace) -> Bool {
        place.x.isFinite && place.y.isFinite && place.unit.isFinite && place.unit > 0
    }

    private static func place(from kept: [String: Any]?) -> QuestPlace? {
        guard let chapter = kept?["chapter"] as? String,
            let x = (kept?["x"] as? NSNumber)?.doubleValue,
            let y = (kept?["y"] as? NSNumber)?.doubleValue,
            let unit = (kept?["unit"] as? NSNumber)?.doubleValue
        else { return nil }
        let place = QuestPlace(chapter: chapter, x: x, y: y, unit: unit)
        return isPlace(place) ? place : nil
    }

    // MARK: Coming and going

    /// The quest tab is on screen.
    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        if !visible { away = true }
        changed()
    }

    /// The app is in front.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        // A device that was not allowed may be by now.
        if active { refused = false } else { away = true }
        changed()
    }

    /// For good: nothing that arrives from now on is taken or written.
    func discard() {
        discarded = true
        store?.close()
        timer?.cancel()
        timer = nil
    }

    private var stopped: Bool { discarded || refused }

    private func changed() {
        if visible && active {
            away = false
            startPump()
        }
        guard visible, active, !stopped else {
            timer?.cancel()
            timer = nil
            return
        }
        if running != nil {
            again = true
        } else {
            Task { await ask() }
        }
    }

    /// Asks now and returns once there is an answer. One under way is waited for, not doubled.
    func refresh() async {
        await ask()
    }

    private func ask(mayReask: Bool = true) async {
        if let running { return await running.value }
        guard !stopped else { return }
        let task = Task {
            var mayReask = mayReask
            var wait = Self.pace
            repeat {
                again = false
                chapterWaits = false
                let before = busyAnswers
                let outcome = await pass()
                if busyAnswers == before { busyAnswers = 0 }
                wait = outcome == .busy ? Self.busyPace : Self.pace
                // Once, or a chapter that stays gone would be asked for without end.
                if outcome == .gone && mayReask {
                    mayReask = false
                    again = true
                }
            } while again && !stopped
            running = nil
            schedule(chapterWaits ? Self.busyPace : wait)
        }
        running = task
        await task.value
    }

    private func schedule(_ wait: Duration) {
        timer?.cancel()
        timer = nil
        guard visible, active, !stopped else { return }
        timer = Task { [weak self, pause] in
            guard (try? await pause(wait)) != nil, !Task.isCancelled else { return }
            await self?.ask()
        }
    }

    // MARK: Asking

    /// What was kept, read once and before anything is asked.
    private func load() async {
        if let loading { return await loading.value }
        let task = Task {
            guard let store else { return }
            let keptBook = await store.book(language: language)
            let keptState = await store.state(language: language)
            let keptDate = await store.stateDate()
            guard !discarded else { return }
            if let keptBook {
                book = keptBook.value
                bookETag = keptBook.etag
                bookTag = keptBook.tag
            }
            progress = keptState?.value
            stateETag = keptState?.etag
            if let book, let progress {
                let built = await QuestIndex.build(book, progress)
                guard !discarded else { return }
                index = built
                indexed = true
                asOf = keptDate
                page = .ready
            }
        }
        loading = task
        await task.value
    }

    /// One round: the state, the book if its tag changed, and the open chapter.
    private func pass() async -> Outcome {
        await load()
        guard !stopped else { return .ok }
        do {
            let answer = try await client.questProgress(language: language, etag: stateETag)
            guard !discarded else { return .ok }
            guard let state = answer?.value ?? progress else { throw APIError.invalidResponse }
            var fresh: Tagged<QuestBook>?
            if book == nil || bookTag != state.book || bookSuspect {
                fresh = try await client.quests(
                    language: language, etag: book == nil ? nil : bookETag)
                guard !discarded else { return .ok }
                // The tag from before the book was asked for: a change on the way is seen next time.
                if let fresh {
                    await store?.keepBook(
                        fresh.data, etag: fresh.etag, tag: state.book, language: language)
                } else {
                    await store?.confirmBook(tag: state.book, etag: bookETag, language: language)
                }
            }
            guard let newest = fresh?.value ?? book else { throw APIError.invalidResponse }
            if fresh != nil || !indexed || state != progress {
                let built = await QuestIndex.build(newest, state)
                guard !discarded else { return .ok }
                // Together, so that no screen sees a new state with an old book.
                index = built
                indexed = true
            }
            if let fresh {
                book = fresh.value
                bookETag = fresh.etag
            }
            bookTag = state.book
            bookSuspect = false
            progress = state
            if let answer {
                stateETag = answer.etag
                await store?.keepState(answer.data, etag: answer.etag, language: language)
            } else {
                await store?.confirmState()
            }
            if fresh != nil { await bookChanged(newest) }
            guard !discarded else { return .ok }
            page = .ready
            isStale = false
            asOf = Date()
            needIcons(Array(missed))
            guard let openID else { return .ok }
            // A new book may have brought pictures the chapter did not have when it was opened.
            needIcons(index.chapter(openID)?.quests.compactMap(\.icon) ?? [])
            return await confirm(openID)
        } catch APIError.noQuests {
            await forget()
        } catch APIError.unauthorized, APIError.notAllowed {
            refused = true
        } catch APIError.busy where isWorthWaiting() {
            guard !discarded else { return .ok }
            page = indexed ? .ready : .loading
            isStale = false
            return .busy
        } catch is CancellationError {
        } catch {
            guard !discarded else { return .ok }
            page = indexed ? .ready : .offline
            isStale = indexed
        }
        return .ok
    }

    /// The mod needs seconds to read the quests. A proxy that says the same without a server behind
    /// it would do so for as long as the server is down.
    private func isWorthWaiting() -> Bool {
        busyAnswers += 1
        return busyAnswers <= Self.busyLimit
    }

    private func bookChanged(_ book: QuestBook) async {
        editions += 1
        // The new book may bring them, also those of the lists, which ask only once.
        missed.formUnion(unknown)
        unknown = []
        chapterDetails = chapterDetails.filter { index.chapter($0.key) != nil }
        unreachable = unreachable.filter { index.chapter($0) != nil }
        if let openID, index.chapter(openID) == nil { self.openID = nil }
        await store?.prune(book)
    }

    private func forget() async {
        guard !discarded else { return }
        page = .none
        isStale = false
        asOf = nil
        book = nil
        index = QuestIndex()
        indexed = false
        progress = nil
        stateETag = nil
        bookETag = nil
        bookTag = nil
        chapterDetails = [:]
        unreachable = []
        openID = nil
        missed = []
        await store?.forget()
    }

    // MARK: Chapters

    /// Gets what the quests of a chapter say, and the pictures of the chapter.
    func openChapter(_ id: String) async {
        await load()
        guard !discarded, let chapter = index.chapter(id) else { return }
        openID = id
        needIcons(chapter.quests.compactMap(\.icon))
        switch await confirm(id) {
        case .ok: break
        case .busy:
            // A round under way schedules the next one itself, and would write over this.
            chapterWaits = true
            if running == nil { schedule(Self.busyPace) }
        case .gone:
            // One under way has read the book before this was known.
            again = running != nil
            await ask(mayReask: false)
        }
    }

    private func confirm(_ id: String) async -> Outcome {
        if let task = confirming[id] { return await task.value }
        let task = Task {
            let outcome = await fetch(id)
            confirming[id] = nil
            return outcome
        }
        confirming[id] = task
        return await task.value
    }

    private func fetch(_ id: String) async -> Outcome {
        if chapterDetails[id] == nil, let kept = await store?.chapter(id, language: language) {
            guard !discarded else { return .ok }
            chapterDetails[id] = Chapter(tag: kept.tag, etag: kept.etag, kept.value)
            // Also when the server cannot confirm them, what was kept is shown with its pictures.
            needIcons(kept.value.icons)
        }
        guard !stopped, let tag = bookTag else { return .ok }
        if chapterDetails[id]?.tag == tag {
            found(id)
            return .ok
        }
        do {
            let answer = try await client.questChapter(
                id, language: language, etag: chapterDetails[id]?.etag)
            guard !discarded else { return .ok }
            if let answer {
                guard answer.value.id == id else { throw APIError.invalidResponse }
                chapterDetails[id] = Chapter(tag: tag, etag: answer.etag, answer.value)
                await store?.keepChapter(
                    id, answer.data, etag: answer.etag, tag: tag, language: language)
            } else {
                chapterDetails[id]?.tag = tag
                await store?.confirmChapter(
                    id, tag: tag, etag: chapterDetails[id]?.etag, language: language)
            }
            found(id)
        } catch APIError.noChapter {
            guard !discarded else { return .ok }
            chapterDetails[id] = nil
            unreachable.insert(id)
            bookSuspect = true
            await store?.dropChapter(id)
            return .gone
        } catch APIError.busy where isWorthWaiting() {
            return .busy
        } catch APIError.unauthorized, APIError.notAllowed {
            refused = true
        } catch is CancellationError {
        } catch {
            guard !discarded else { return .ok }
            unreachable.insert(id)
        }
        return .ok
    }

    private func found(_ id: String) {
        guard !discarded else { return }
        unreachable.remove(id)
        needIcons(chapterDetails[id]?.icons ?? [])
    }

    // MARK: Pictures

    /// Whether a text can be an id or the name of a picture of the mod: a short run of hex digits.
    nonisolated static func isName(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count)
            && text.utf8.allSatisfy {
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }
    }

    /// Only what is in memory, so that drawing never waits. Ask with `needIcons`.
    func picture(_ name: String) -> QuestImage? { pictures[name] }

    #if canImport(ImageIO)
    func icon(_ name: String) -> CGImage? { pictures[name]?.image }
    #endif

    /// Brings the pictures into memory, from the phone or else from the server. Asking once is
    /// enough: the model itself tries again for those that did not arrive.
    func needIcons(_ names: [String]) {
        guard !discarded else { return }
        for name in names
        where pictures[name] == nil && !unknown.contains(name) && Self.isName(name)
            && pending.insert(name).inserted
        {
            missed.remove(name)
            queue.append(name)
        }
        startPump()
    }

    private func startPump() {
        guard !queue.isEmpty, pump == nil, !away, !discarded else { return }
        pump = Task {
            await bring()
            pump = nil
        }
    }

    private func bring() async {
        while !queue.isEmpty && !discarded && !away {
            let batch = Array(queue.prefix(Self.pictureBatch))
            queue.removeFirst(batch.count)
            var found = await store?.pictures(batch) ?? [:]
            let missing = batch.filter { found[$0] == nil }
            let edition = editions
            if !missing.isEmpty && !stopped, let answer = try? await client.questIcons(missing) {
                for name in missing where !discarded {
                    var picture: QuestImage?
                    if let data = answer[name] {
                        if let store {
                            picture = await store.keepPicture(data, name)
                        } else {
                            picture = await Self.decode(data)
                        }
                    }
                    if let picture {
                        found[name] = picture
                    } else if edition == editions {
                        unknown.insert(name)
                    }
                }
            }
            guard !discarded else { return }
            hold(batch, found)
            missed.formUnion(batch.filter { found[$0] == nil && !unknown.contains($0) })
            pending.subtract(batch)
        }
    }

    private nonisolated static func decode(_ data: Data) async -> QuestImage? {
        QuestImage.decode(data)
    }

    private func hold(_ batch: [String], _ found: [String: QuestImage]) {
        guard !found.isEmpty else { return }
        var all = pictures
        for name in batch {
            guard let picture = found[name] else { continue }
            if all.updateValue(picture, forKey: name) == nil { held.append(name) }
        }
        let over = max(0, all.count - Self.pictureLimit)
        for name in held.prefix(over) { all[name] = nil }
        held.removeFirst(over)
        pictures = all
    }

    /// Returns once nothing is under way, for tests.
    func settled() async {
        while true {
            if let running {
                await running.value
            } else if let pump {
                await pump.value
            } else if let task = confirming.values.first {
                _ = await task.value
            } else {
                return
            }
        }
    }
}
