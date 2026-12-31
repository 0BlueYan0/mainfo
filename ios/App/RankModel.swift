import Foundation
import MainfoKit
import Observation

/// The ranges a list of playtime can be of.
enum RankRange: CaseIterable {
    case today, week, month, all
}

/// Who has played the longest on one server: what is kept on the phone first, then what the server
/// says, asked for when a screen wants it and every minute while the list is open.
@MainActor @Observable
final class RankModel {
    static let pace: TimeInterval = 60

    /// The last answer, `nil` before there was one.
    private(set) var times: PlayTimes?
    /// When the server said so, also if that was before the app was started.
    private(set) var updated: Date?
    /// Not before an answer, so that nothing appears for a mod that is too old and goes again.
    private(set) var available: Bool

    /// Waits between two questions. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    /// When the server last answered.
    @ObservationIgnored private var answered: Date?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var active = false
    /// The server turned this device away. The timeline sees to pairing again.
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var discarded = false
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    private let client: APIClient
    /// `nil` for the demo, which keeps nothing.
    private let store: RankStore?
    private let now: () -> Date

    init(client: APIClient, store: RankStore?, now: @escaping () -> Date = { Date() }) {
        self.client = client
        self.store = store
        self.now = now
        let kept = store?.read()
        times = kept
        available = kept != nil
        updated = kept == nil ? nil : store?.written
    }

    /// Asks the server, unless it answered within the last minute. Whoever asks while a question
    /// is on its way gets the same answer.
    func refresh() async {
        if let asking { return await asking.value }
        guard !discarded, !refused, secondsFresh == nil else { return }
        let task = Task { await ask() }
        asking = task
        await task.value
    }

    /// The list is open.
    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        schedule()
    }

    /// The app is in front. Called by `ServerStore`.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active { refused = false }
        schedule()
    }

    /// Nothing is shown or written after this: the server may be gone, and its file with it.
    func discard() {
        discarded = true
        schedule()
    }

    /// How much longer the last answer counts as new. A clock that was turned back makes it old.
    private var secondsFresh: TimeInterval? {
        guard let answered else { return nil }
        let age = now().timeIntervalSince(answered)
        return age >= 0 && age < Self.pace ? Self.pace - age : nil
    }

    private func ask() async {
        defer { asking = nil }
        do {
            let answer = try await client.playTimes()
            guard !discarded else { return }
            times = answer
            available = true
            answered = now()
            updated = answered
            store?.write(answer)
        } catch APIError.notSupported {
            guard !discarded else { return }
            times = nil
            updated = nil
            available = false
            // The mod may be updated at any time.
            answered = nil
            store?.delete()
        } catch APIError.unauthorized, APIError.notAllowed {
            refused = true
        } catch {
            // Out of reach, or an answer that cannot be read: the last one stays.
        }
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard visible, active, !discarded else { return }
        let pause = pause
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.turn() else { return }
                do { try await pause(.seconds(wait)) } catch { return }
            }
        }
    }

    /// One round of the open list. Says how long to wait for the next, `nil` for no more.
    private func turn() async -> TimeInterval? {
        await refresh()
        return refused || discarded ? nil : secondsFresh ?? Self.pace
    }
}
