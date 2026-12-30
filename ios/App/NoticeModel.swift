import Foundation
import MainfoKit
import Observation

/// What the notification page shows.
enum NoticePage: Equatable {
    /// The one button that turns the notifications of the iPhone on.
    case start
    /// The switches of the notifications of the iPhone.
    case apple
    /// The same, while the iPhone does not show any.
    case paused
    /// The three steps.
    case setup
    /// Another address, while the old one keeps working.
    case edit
    /// The notification service no longer knows the address.
    case bad
    /// A test went out, and the person has not said yet that it arrived.
    case sent
    case on
}

enum NoticeProblem: Equatable {
    case badAddress, testFailed, notSaved
}

/// Why notifications that are on do not arrive.
enum NoticeTrouble: Equatable {
    case bark, systemOff, other
}

enum NoticeStep: Equatable {
    case waiting, current, done
}

/// What a tapped notification or widget asks to see.
enum LinkTarget: Equatable {
    case chat(UUID)
    /// The name is known too, from a notification only the server can have made.
    case player(Player)
    case feed
    case home
}

/// The notifications of one server. Every server has its own, so nothing typed or set for one can
/// reach another. The address is a secret: it stays in memory.
@MainActor @Observable
final class NoticeModel {
    static let followLimit = 50

    /// Whether there is anything to set up: not before the first answer, not with an older mod.
    private(set) var available = false
    /// Whether the mod can tell about finished quests. Not before the first answer.
    private(set) var knowsQuests = false
    private(set) var state = PushState.off
    /// The way the server sends, `bark` or `apns`.
    private(set) var method: String?
    /// Whether this server can reach this app through Apple.
    private(set) var appleUsable = false
    /// Notifications of the iPhone are being turned on.
    private(set) var enabling = false
    /// The last try to switch from Bark met a system that does not allow notifications.
    private var refused = false
    /// The test that could not be sent was one for turning on.
    private var enableFailed = false
    /// Changes when a turning on is given up.
    @ObservationIgnored private var attempt = 0
    /// The visit in which the settings of the phone were opened.
    @ObservationIgnored private var settingsVisit: Int?
    @ObservationIgnored private var retired = false
    /// As the switches show them, which is ahead of the server while a change is on its way.
    private(set) var settings = PushSettings()
    /// What the page says went wrong. A change nobody knows the fate of stays on it until the
    /// server says what it has.
    var problem: NoticeProblem? { failure ?? (unsure && waiting == 0 ? .notSaved : nil) }
    private var failure: NoticeProblem?
    /// Whether an answer has what the change that was not saved wanted.
    @ObservationIgnored private var hasWanted: (PushStatus) -> Bool = { _ in false }
    /// That change was the address of a test that arrived, whose page is done once it is saved.
    /// Leaving the page clears `failure`, so this never moves another one.
    private var endsFlow = false
    /// Neither a change nor the question after it was answered, so `confirmed` may be wrong.
    private var unsure = false
    /// A test, or the change that follows it, is on its way.
    private(set) var busy = false
    /// The row of another test says for a moment that it went out.
    private(set) var rowSent = false
    /// Whole seconds until the server takes another test. `refresh` counts it down.
    private(set) var secondsLeft = 0
    /// The field of the address.
    var address = "" {
        didSet { if address != oldValue { failure = nil } }
    }
    /// Waits out the moment above. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    private var sent = false
    private var editing = false
    /// How many of the three steps were taken.
    private var step = 0
    /// The settings and the address the server has confirmed.
    private var confirmed = PushSettings()
    private var url: String?
    private var tokenHash: String?
    /// The address the last test went to, which is the one to turn on.
    private var tested: String?
    private var turningOff = false
    private var answered = false
    private static let retries: [Duration] = [.seconds(3), .seconds(10)]
    /// Changes when the page is left, so that late answers do not move it.
    private(set) var visit = 0
    private var rows = 0
    /// Changes to the server run one after the other.
    private var chain: Task<Void, Never>?
    private var waiting = 0
    private var changes = 0

    /// The server limits the tests of a device, whatever page they are sent from.
    private var pausedUntil: Date?

    private let client: APIClient
    private let language: String
    private let now: () -> Date
    /// `nil` in a build that no server can reach through Apple.
    let phone: ApplePhone?
    /// The last answer.
    @ObservationIgnored private var heard: PushStatus?

    init(
        client: APIClient,
        language: String = NoticeModel.language(Bundle.main.preferredLocalizations),
        now: @escaping () -> Date = { Date() }, phone: ApplePhone? = nil
    ) {
        self.phone = phone
        self.client = client
        self.language = language
        self.now = now
    }

    /// The language of the notifications, from the one the app is shown in.
    nonisolated static func language(_ localizations: [String]) -> String {
        localizations.first?.hasPrefix("zh") == true ? "zh-Hant" : "en"
    }

    /// `nil` before it is read, and in a build that cannot be reached through Apple.
    var allowed: NoticeAllowed? { phone?.allowed }

    var page: NoticePage {
        if sent { return .sent }
        if method == "apns" && state != .off {
            guard appleUsable else { return .setup }
            if state == .on && allowed == .allowed { return .apple }
            if state == .on && allowed == .denied { return .paused }
            return .start
        }
        switch state {
        case .off: return appleUsable ? .start : .setup
        case .failed: return .bad
        case .on: return editing ? .edit : .on
        }
    }

    var canTest: Bool { canRepeatTest && !trimmed.isEmpty }

    /// For a test of an address that is known already.
    var canRepeatTest: Bool { !busy && !enabling && secondsLeft == 0 }

    var canEnable: Bool { canRepeatTest && !turningOff }

    /// Whether the page of Bark offers the notifications of the iPhone.
    var canSwitch: Bool {
        appleUsable && method != "apns" && (page == .on || page == .bad)
    }

    var switchDenied: Bool { canSwitch && refused && allowed == .denied }

    var switchFailed: Bool { canSwitch && enableFailed && failure == .testFailed }

    /// Also `nil` while the permission is not read, so that no dot flashes.
    var trouble: NoticeTrouble? {
        guard state != .off else { return nil }
        guard method == "apns" else { return state == .failed ? .bark : nil }
        if allowed == .denied { return .systemOff }
        return state == .failed || allowed == .unasked ? .other : nil
    }

    /// Runs four times a second while the page is open.
    func refresh() {
        let left = pausedUntil.map { Outbox.seconds(until: $0, from: now()) } ?? 0
        if left == 0 { pausedUntil = nil }
        // Setting it redraws the screen, even to the same number.
        if left != secondsLeft { secondsLeft = left }
    }

    /// Whether the field has the red edge.
    var addressMarked: Bool {
        problem == .badAddress || (state == .failed && address == url)
    }

    func stepState(_ index: Int) -> NoticeStep {
        if index < 2 {
            if step > index { return .done }
            return step == index && trimmed.isEmpty ? .current : .waiting
        }
        if !trimmed.isEmpty && problem != .badAddress { return .done }
        return step >= 2 || !trimmed.isEmpty ? .current : .waiting
    }

    // MARK: Asking

    /// Asks what is set. Until the server has answered once, a failure is asked again, or the
    /// bell would be missing until the next connection.
    func load() async {
        for wait in Self.retries {
            if await ask() || answered { return }
            guard (try? await pause(wait)) != nil else { return }
        }
        _ = await ask()
    }

    /// Whether there was an answer. Out of reach, what is known stays.
    private func ask() async -> Bool {
        let before = changes
        // Before the question: the page must not show before both are known.
        await phone?.readAllowed()
        do {
            let status = try await client.push()
            answered = true
            heard = status
            appleUsable = canUseApple(status)
            available = status.methods.contains("bark") || appleUsable
            knowsQuests = status.knowsQuests
            // An answer to a question asked before a change says nothing about what is set now.
            guard before == changes, waiting == 0 else { return true }
            let notSaved = failure == .notSaved
            let had = method
            adopt(status)
            settings = status.settings
            // The change may have come through after all.
            if notSaved { failure = hasWanted(status) ? nil : .notSaved }
            if notSaved && failure == nil && endsFlow {
                // As when the answer to the change had come.
                if had == "apns" { phone?.forget() }
                finish()
            }
        } catch APIError.notSupported {
            answered = true
            heard = nil
            available = false
            appleUsable = false
            knowsQuests = false
        } catch {
            return false
        }
        return true
    }

    private func canUseApple(_ status: PushStatus) -> Bool {
        guard let phone else { return false }
        return status.methods.contains("apns") && status.apple == phone.topic
    }

    private func adopt(_ status: PushStatus) {
        unsure = false
        state = status.state
        method = status.method
        tokenHash = status.tokenHash
        url = status.url
        confirmed = status.settings
        if state == .failed && address.isEmpty { address = status.url ?? "" }
        if state != .on { editing = false }
    }

    /// A change can reach the server and its answer be lost, so what is set is asked before the
    /// change is given up. Called in the turn of that change.
    private func askAgain() async {
        guard let status = try? await client.push() else {
            unsure = true
            return
        }
        adopt(status)
    }

    private func failToSave(endsFlow: Bool = false, _ hasWanted: @escaping (PushStatus) -> Bool) {
        self.hasWanted = hasWanted
        self.endsFlow = endsFlow
        failure = .notSaved
    }

    /// Those after the change in hand still send what the switches show.
    private func showConfirmed() {
        if waiting == 1 { settings = confirmed }
    }

    // MARK: The three steps

    func tookStep(_ index: Int) {
        step = max(step, index + 1)
    }

    func paste(_ text: String?) {
        guard let text else { return }
        address = BarkAddress.find(in: text) ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        step = 2
        failure = nil
    }

    private var trimmed: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Turns nothing on. From the page of notifications that are on, it tests the stored address.
    func sendTest() async {
        refresh()
        guard canRepeatTest else { return }
        let apple = page == .apple
        let inline = page == .on || apple
        let before = page
        enableFailed = false
        var target: String?
        if !inline {
            guard let found = BarkAddress.find(in: address) else {
                sent = false
                failure = .badAddress
                return
            }
            target = found
        }
        failure = nil
        rowSent = false
        sent = false
        busy = true
        let asked = visit
        do {
            if apple {
                try await client.testPush(apple: nil, language: language)
            } else {
                try await client.testPush(url: target, language: language)
            }
            guard asked == visit else { return }
            busy = false
            if inline {
                showRowSent()
            } else {
                tested = target
                sent = true
            }
        } catch APIError.rateLimited(let seconds?) {
            // Also after the page was left: the limit is there when it is opened again.
            pausedUntil = now().addingTimeInterval(Double(seconds))
            refresh()
            guard asked == visit else { return }
            busy = false
            // The test before this one may still have arrived.
            sent = before == .sent
        } catch {
            guard asked == visit else { return }
            busy = false
            failure = error as? APIError == .badURL ? .badAddress : .testFailed
        }
    }

    private func showRowSent() {
        rows += 1
        let shown = rows
        rowSent = true
        Task {
            try? await pause(.seconds(3))
            if shown == rows { rowSent = false }
        }
    }

    /// The person has the test, so the address is turned on.
    func arrived() async {
        guard page == .sent, !busy, let target = tested else { return }
        busy = true
        failure = nil
        let asked = visit
        await enqueue { [self] in
            let wanted = settings
            let before = method
            do {
                try await client.setPush(url: target, language: language, settings: wanted)
                unsure = false
                state = .on
                method = "bark"
                url = target
                confirmed = wanted
            } catch {
                await askAgain()
                guard !unsure, state == .on, confirmed == wanted, url == target else {
                    showConfirmed()
                    guard asked == visit else { return }
                    busy = false
                    failToSave(endsFlow: true) {
                        $0.state == .on && $0.settings == wanted && $0.url == target
                    }
                    return
                }
            }
            // Nothing comes through Apple any more.
            if before == "apns" { phone?.forget() }
            guard asked == visit else { return }
            finish()
        }.value
    }

    private func finish() {
        leave()
        step = 0
    }

    // MARK: Leaving

    func changeAddress() {
        editing = true
        address = ""
        failure = nil
        rowSent = false
        // Or a late answer would take the field away while it is being typed in.
        stopEnabling()
    }

    /// Whether the page is to close. From a change of address it goes back to the settings.
    func back() -> Bool {
        let wasEditing = editing
        leave()
        return !wasEditing
    }

    /// Drops the flow, not what is on its way to the server.
    func leave() {
        visit += 1
        busy = false
        sent = false
        editing = false
        rowSent = false
        failure = nil
        tested = nil
        refused = false
        stopEnabling()
        if state == .on && method != "apns" { address = "" }
    }

    private func stopEnabling() {
        attempt += 1
        enabling = false
    }

    // MARK: Changes

    func toggle(_ key: WritableKeyPath<PushSettings, Bool>) {
        var new = settings
        new[keyPath: key].toggle()
        change(new)
    }

    /// `opened` is the visit a list was opened in, which a link may have ended since.
    func follow(_ players: [Player], since opened: Int? = nil) {
        guard opened == nil || opened == visit else { return }
        var new = settings
        new.followed = Array(players.prefix(Self.followLimit))
        change(new)
    }

    /// The switch moves at once and is saved after those before it.
    private func change(_ new: PushSettings) {
        guard new != settings, !turningOff, state != .off else { return }
        settings = new
        failure = nil
        enqueue { [self] in
            // Whatever is shown now, so that several changes may go out as one.
            let wanted = settings
            guard wanted != confirmed || unsure, state != .off else { return }
            do {
                // No address: the server keeps the one it has, of the way it sends by now.
                if method == "apns" {
                    try await client.setPush(apple: nil, language: language, settings: wanted)
                } else {
                    try await client.setPush(url: nil, language: language, settings: wanted)
                }
                unsure = false
                confirmed = wanted
            } catch {
                await askAgain()
                // The last one in line decides what to say.
                guard waiting == 1 else { return }
                showConfirmed()
                if unsure || confirmed != wanted {
                    failToSave { $0.state != .off && $0.settings == wanted }
                }
            }
        }
    }

    func turnOff() async {
        guard !turningOff else { return }
        turningOff = true
        stopEnabling()
        await enqueue { [self] in
            do {
                try await client.deletePush()
                unsure = false
                state = .off
                method = nil
                url = nil
                confirmed = PushSettings()
            } catch {
                await askAgain()
            }
            if state == .off {
                // What still comes is no longer for this phone to read.
                phone?.forget()
                settings = confirmed
                leave()
                address = ""
                step = 0
            } else {
                showConfirmed()
                failToSave { $0.state == .off }
            }
            turningOff = false
        }.value
    }

    // MARK: Apple

    /// Asks the system, sends a test, and only then turns the notifications of the iPhone on,
    /// with the switches as they are.
    func enable() async {
        refresh()
        guard canEnable, appleUsable, let phone else { return }
        failure = nil
        enableFailed = false
        refused = false
        rowSent = false
        enabling = true
        let mine = attempt
        let allowed = await phone.ask()
        guard mine == attempt else { return }
        guard allowed == .allowed else {
            enabling = false
            refused = true
            return
        }
        let address: AppleAddress
        do {
            address = try await phone.address()
            guard mine == attempt else { return }
            try await client.testPush(apple: address, language: language)
        } catch {
            if case APIError.rateLimited(let seconds?) = error {
                pausedUntil = now().addingTimeInterval(Double(seconds))
                refresh()
                if mine == attempt { enabling = false }
            } else if mine == attempt {
                enabling = false
                enableFailed = true
                failure = .testFailed
            }
            return
        }
        guard mine == attempt, !retired else { return }
        await enqueue { [self] in
            // The changes before this one may have taken long enough for the person to leave.
            guard !retired, mine == attempt else { return }
            let wanted = settings
            do {
                try await client.setPush(apple: address, language: language, settings: wanted)
                unsure = false
                state = .on
                method = "apns"
                url = nil
                tokenHash = address.tokenHash
                confirmed = wanted
            } catch {
                await askAgain()
                guard !unsure, state == .on, method == "apns", confirmed == wanted,
                    tokenHash == address.tokenHash
                else {
                    showConfirmed()
                    guard mine == attempt else { return }
                    enabling = false
                    failToSave {
                        $0.state == .on && $0.method == "apns" && $0.settings == wanted
                            && $0.tokenHash == address.tokenHash
                    }
                    return
                }
            }
            // Also after the page was left: the address of Bark is of no use any more.
            self.address = ""
            guard mine == attempt else { return }
            enabling = false
            editing = false
            showRowSent()
        }.value
    }

    /// The person is on the way to the settings of the phone, to allow what was refused.
    func openedSettings() {
        settingsVisit = visit
    }

    /// The permission may have changed while the app was away. Whoever went to allow it does not
    /// have to press the button again.
    func becameActive() async {
        guard let phone else { return }
        let went = settingsVisit
        settingsVisit = nil
        let allowed = await phone.readAllowed()
        guard went == visit, allowed == .allowed, page == .start || (refused && canSwitch) else {
            return
        }
        await enable()
    }

    /// Tells the server where this phone is now, if it sends through Apple and has not heard yet.
    /// The settings stay as the server has them.
    func renew(_ token: Data) async {
        guard await ask(), let status = heard, isBehind(status, token) else { return }
        await enqueue { [self] in
            // Asked again in turn: the changes before this one are in the answer.
            guard let status = try? await client.push(), isBehind(status, token),
                let address = phone?.address(token: token)
            else { return }
            adopt(status)
            showConfirmed()
            do {
                try await client.setPush(
                    apple: address, language: language, settings: status.settings)
                state = .on
            } catch {
                // Tried again when the app comes back to the front.
            }
        }.value
    }

    /// Called when the server is removed or paired again.
    func retire() {
        retired = true
        phone?.retire()
    }

    private func isBehind(_ status: PushStatus, _ token: Data) -> Bool {
        guard let phone, let address = phone.address(token: token) else { return false }
        return status.method == "apns" && status.state != .off && status.apple == phone.topic
            && (status.state == .failed || status.tokenHash != address.tokenHash)
    }

    /// Returns once every change so far has been answered.
    func saved() async {
        await chain?.value
    }

    @discardableResult
    private func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = chain
        waiting += 1
        changes += 1
        let next = Task {
            await previous?.value
            await work()
            waiting -= 1
            changes += 1
        }
        chain = next
        return next
    }
}

/// Who can be followed: those in the game, those the phone has seen lately, and whoever is chosen
/// already but is neither.
struct FollowList {
    static let recentLimit = 30

    let online: [Player]
    let recent: [Player]

    /// `events` oldest first.
    init(online: [Player], events: [ServerEvent], chosen: [Player], me: Player) {
        var listed: Set<UUID> = [me.uuid]
        self.online = online.filter { listed.insert($0.uuid).inserted }
        var recent: [Player] = []
        for event in events.reversed() {
            for player in [event.player, event.to].compactMap({ $0 }) {
                if recent.count == Self.recentLimit { break }
                if listed.insert(player.uuid).inserted { recent.append(player) }
            }
        }
        self.recent = recent + chosen.filter { listed.insert($0.uuid).inserted }
    }
}

/// The player of a tapped notification, whose name has to come from what the phone holds.
enum LinkedPlayer {
    static func find(_ uuid: UUID, online: [Player], events: [ServerEvent], me: Player) -> Player? {
        guard uuid != me.uuid else { return nil }
        if let player = online.first(where: { $0.uuid == uuid }) { return player }
        for event in events.reversed() {
            if event.player?.uuid == uuid { return event.player }
            if event.to?.uuid == uuid { return event.to }
        }
        return nil
    }
}

/// The chat of a tapped notification, waiting for the name of the other player. Not for long: any
/// web page can make such a link, and the screen must not jump to a chat some time later.
@MainActor @Observable
final class PendingChat {
    /// How long after the server is reached its timeline and who is online may take.
    static let patience = Duration.seconds(5)
    /// How long after the tap a chat may still open, whatever the connection does.
    static let limit = Duration.seconds(15)
    private(set) var peer: UUID?
    /// Tells one tap from the next, also for the same player.
    private(set) var request = 0
    /// The connection was seen trying or up since the tap.
    private var tried = false
    private var tapped = ContinuousClock.now
    /// Waits out the time above. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    /// Goes on while the app is away. Replaced by tests.
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    func ask(_ peer: UUID?) {
        request += 1
        tried = false
        tapped = now()
        self.peer = peer
    }

    func cancel() {
        ask(nil)
    }

    /// The player to open the chat with, once. A name the phone has opens even out of reach. One
    /// it lacks is waited for, but not while the person has a menu, the players or pairing open,
    /// nor once the server is lost, nor for longer than `limit`.
    func take(
        online: [Player], events: [ServerEvent], me: Player, link: LinkState, elsewhere: Bool
    ) -> Player? {
        guard let wanted = peer else { return nil }
        // By the clock: a timer would start over with the view or the connection.
        guard !elsewhere, tapped.duration(to: now()) < Self.limit else {
            peer = nil
            return nil
        }
        if let player = LinkedPlayer.find(wanted, online: online, events: events, me: me) {
            peer = nil
            return player
        }
        switch link {
        case .connecting, .online: tried = true
        // Back from the background the link can still say offline until the app connects again.
        case .offline: if tried { peer = nil }
        case .needsPairing, .notAllowed: peer = nil
        }
        return nil
    }

    /// Called once the server is reached: who is still not found by then is not waited for.
    func expire() async {
        let asked = request
        guard (try? await pause(Self.patience)) != nil, asked == request else { return }
        peer = nil
    }
}
