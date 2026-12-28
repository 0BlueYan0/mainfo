import Foundation
import MainfoKit
import Observation
import Synchronization

/// Gets the picture of the head with this code from the web.
typealias HeadFetch = @Sendable (_ code: String) async throws -> Data

/// The heads kept on the phone, one file for each code, shared by all servers. The system may
/// empty the folder at any time.
actor HeadStore {
    static let capacity = 1000
    /// The site may have answered with a stand-in while something was wrong, so old pictures are
    /// asked for again.
    static let lifetime: TimeInterval = 30 * 86_400
    /// The last use is noted no more often than this, so that showing a head writes nothing.
    static let useStep: TimeInterval = 86_400

    private struct Entry: Codable {
        var fetched: Date
        var used: Date
    }

    private let folder: URL
    private var entries: [String: Entry]?

    init(folder: URL) {
        self.folder = folder
    }

    /// The kept picture and when it was downloaded.
    func read(_ code: String, now: Date) -> (image: HeadImage, fetched: Date)? {
        var all = load()
        guard let data = try? Data(contentsOf: file(code)), let image = HeadPicture.decode(data) else {
            if all.removeValue(forKey: code) != nil {
                try? FileManager.default.removeItem(at: file(code))
                save(all)
            }
            return nil
        }
        var entry = all[code] ?? Entry(fetched: .distantPast, used: .distantPast)
        if now.timeIntervalSince(entry.used) >= Self.useStep {
            entry.used = now
            all[code] = entry
            save(all)
        }
        return (image, entry.fetched)
    }

    /// Keeps a download. `nil`, and nothing kept, when it is not a head.
    func keep(_ data: Data, for code: String, now: Date) -> HeadImage? {
        guard let image = HeadPicture.decode(data) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var all = load()
        // A picture that cannot be written is still shown.
        guard (try? data.write(to: file(code), options: .atomic)) != nil else { return image }
        all[code] = Entry(fetched: now, used: now)
        while all.count > Self.capacity,
            let oldest = all.min(by: { ($0.value.used, $0.key) < ($1.value.used, $1.key) })?.key
        {
            all[oldest] = nil
            try? FileManager.default.removeItem(at: file(oldest))
        }
        save(all)
        return image
    }

    /// Says that a head held in memory was shown again.
    func use(_ code: String, now: Date) {
        var all = load()
        guard var entry = all[code], now.timeIntervalSince(entry.used) >= Self.useStep else { return }
        entry.used = now
        all[code] = entry
        save(all)
    }

    private var list: URL { folder.appending(path: "index.json") }

    private func file(_ code: String) -> URL { folder.appending(path: code) }

    /// The list on disk, made to agree with the files that are there.
    private func load() -> [String: Entry] {
        if let entries { return entries }
        let kept = (try? Data(contentsOf: list))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var all: [String: Entry] = [:]
        for name in names where SkinCode.isValid(name) {
            all[name] = kept[name] ?? lost(name)
        }
        entries = all
        return all
    }

    /// A file that the list lost was downloaded when it was last written.
    private func lost(_ code: String) -> Entry {
        let written = (try? file(code).resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
        return Entry(fetched: written, used: written)
    }

    private func save(_ all: [String: Entry]) {
        entries = all
        try? JSONEncoder().encode(all).write(to: list, options: .atomic)
    }
}

/// How many still wait for one head. A cancellation arrives on any thread, so the count has its
/// own lock.
private final class Waiters: Sendable {
    private let count = Mutex(0)
    var isEmpty: Bool { count.withLock { $0 == 0 } }
    func add(_ change: Int) { count.withLock { $0 += change } }
}

/// The heads for the screen: from memory, then from the phone, then from the web.
@MainActor @Observable
final class Heads {
    static let parallel = 4
    /// After a failed download.
    static let rest: TimeInterval = 600
    /// Between two times that the return of the server has the screen ask again.
    static let comebackPause: TimeInterval = 30

    /// Changes when the app comes back to the front and when the server is back, for what is on
    /// screen to ask again.
    private(set) var round = 0
    /// Times the app came back to the front.
    @ObservationIgnored private var returns = 0
    /// Times the screen was asked again because the server was back.
    @ObservationIgnored private var comebacks = 0
    @ObservationIgnored private var cameBack: Date?
    @ObservationIgnored private var waitingComeback: Task<Void, Never>?
    /// Waits between two comebacks. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    private var images: [String: HeadImage] = [:]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var fetched: [String: Date] = [:]
    @ObservationIgnored private var used: [String: Date] = [:]
    /// When a download failed, and whether the site was not reached at all.
    @ObservationIgnored private var failed: [String: (at: Date, unreached: Bool)] = [:]
    @ObservationIgnored private var running: [String: (task: Task<Void, Never>, waiters: Waiters)] = [:]
    @ObservationIgnored private var free = Heads.parallel
    @ObservationIgnored private var queue: [CheckedContinuation<Void, Never>] = []
    private let store: HeadStore
    private let now: @Sendable () -> Date
    private let fetch: HeadFetch

    init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }, fetch: @escaping HeadFetch) {
        store = HeadStore(folder: folder)
        self.now = now
        self.fetch = fetch
    }

    /// For the demo: its pictures are here from the start and never age, so nothing is read,
    /// written or downloaded.
    convenience init(pictures: [String: Data]) {
        self.init(folder: URL.temporaryDirectory.appending(path: "no-heads")) { _ in
            throw URLError(.unsupportedURL)
        }
        for (code, data) in pictures {
            images[code] = HeadPicture.decode(data)
            fetched[code] = .distantFuture
        }
    }

    /// Nothing is downloaded while the app is not in front.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active {
            returns += 1
            round += 1
        }
    }

    /// Called when the server is reached again after it was not. The network was likely away, so
    /// what it kept from being downloaded no longer has to rest. A server that comes and goes
    /// counts once in 30 seconds, and the one that has to wait is not forgotten.
    func reconnected() {
        guard waitingComeback == nil else { return }
        let left = cameBack.map { Self.comebackPause - now().timeIntervalSince($0) } ?? 0
        guard left > 0 else { return askAgain() }
        waitingComeback = Task {
            // Not more than the whole pause, should the clock have been set back.
            try? await pause(.seconds(min(left, Self.comebackPause)))
            waitingComeback = nil
            askAgain()
        }
    }

    private func askAgain() {
        cameBack = now()
        // A head that has a picture is not worth another request.
        failed = failed.filter { !$0.value.unreached || images[$0.key] != nil }
        comebacks += 1
        round += 1
    }

    /// Only what is in memory, so that drawing never waits.
    func image(for code: String) -> HeadImage? { images[code] }

    /// Whether the picture on screen is old enough to be asked for again.
    func isStale(_ code: String) -> Bool { images[code] != nil && stale(code) }

    /// Called when a head appears on screen. However often it is wanted, one load runs per code.
    /// Cancelling the call says that this one no longer waits.
    func load(_ code: String) async {
        guard SkinCode.isValid(code) else { return }
        let waiters: Waiters
        let task: Task<Void, Never>
        if let current = running[code] {
            (task, waiters) = current
        } else {
            if images[code] != nil && !stale(code) { return await noteUse(code) }
            let new = Waiters()
            waiters = new
            task = Task {
                await bring(code, for: new)
                running[code] = nil
            }
            running[code] = (task, new)
        }
        // Counted before the task gets to run, as both are on the main actor.
        waiters.add(1)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            waiters.add(-1)
        }
    }

    private func stale(_ code: String) -> Bool {
        fetched[code].map { now().timeIntervalSince($0) >= HeadStore.lifetime } ?? true
    }

    private func noteUse(_ code: String) async {
        let time = now()
        guard time.timeIntervalSince(used[code] ?? .distantPast) >= HeadStore.useStep else { return }
        used[code] = time
        await store.use(code, now: time)
    }

    private func bring(_ code: String, for waiters: Waiters) async {
        if images[code] == nil {
            let time = now()
            if let kept = await store.read(code, now: time) {
                images[code] = kept.image
                fetched[code] = kept.fetched
                used[code] = time
            }
        } else {
            await noteUse(code)
        }
        if images[code] != nil && !stale(code) { return }
        guard active, !resting(code) else { return }
        await takeSlot()
        defer { freeSlot() }
        // While this waited for its turn, the app may have left the front, or the rows that wanted
        // the head may have scrolled away. Then nothing is sent and nothing counts as failed.
        while active && !waiters.isEmpty {
            let started = (returns: returns, comebacks: comebacks)
            do {
                let data = try await fetch(code)
                let time = now()
                guard let image = await store.keep(data, for: code, now: time) else {
                    failed[code] = (time, false)
                    return
                }
                images[code] = image
                fetched[code] = time
                used[code] = time
                failed[code] = nil
                return
            } catch {
                // Leaving the app cuts downloads off, which says nothing about the next one, and
                // neither does a network that has come back since. Either error may only arrive
                // afterwards, and then the download is tried again here. For the network only
                // without a picture, as in `askAgain`.
                let unreached = Self.unreached(error)
                let cameBack = unreached && started.comebacks != comebacks && images[code] == nil
                if started.returns == returns && !cameBack {
                    if active { failed[code] = (now(), unreached) }
                    return
                }
            }
        }
    }

    private func resting(_ code: String) -> Bool {
        failed[code].map { now().timeIntervalSince($0.at) < Self.rest } ?? false
    }

    /// Whether the site was not reached at all, unlike an answer that cannot be used.
    private static func unreached(_ error: any Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
            .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff:
            true
        default: false
        }
    }

    private func takeSlot() async {
        if free > 0 {
            free -= 1
        } else {
            await withCheckedContinuation { queue.append($0) }
        }
    }

    private func freeSlot() {
        if queue.isEmpty { free += 1 } else { queue.removeFirst().resume() }
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    /// The codes of the skins of the players of the server on screen.
    @Entry var skins: [UUID: String] = [:]
}
#endif
