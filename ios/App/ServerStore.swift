import CryptoKit
import Foundation
import MainfoKit
import Observation

struct SavedServer: Codable, Hashable, Identifiable {
    /// `server.id`, which stays the same when the name or address changes.
    var id: UUID
    var name: String
    var address: URL
    var player: Player
}

/// A tapped notification or widget the screen has yet to act on.
struct LinkRequest: Equatable {
    /// Tapping the same one again asks again.
    let id = UUID()
    let server: UUID
    let target: LinkTarget
}

/// The question before a saved server moves to another host.
struct AddressSwitch: Identifiable, Equatable {
    let id = UUID()
    /// The saved name, not the one the answering server claims.
    let name: String
    let from: String
    let to: String
}

@MainActor @Observable
final class ServerStore {
    private(set) var servers: [SavedServer] = []
    private(set) var model: TimelineModel?
    /// The notifications of the server on screen.
    private(set) var notice: NoticeModel?
    /// The quests of the server on screen.
    private(set) var quests: QuestModel?
    /// The playtime of the server on screen.
    private(set) var ranks: RankModel?
    private(set) var linked: LinkRequest?
    /// Set while the demo is on screen. It is in no list and keeps nothing.
    private(set) var demo: DemoServer?
    @ObservationIgnored private var demoHeads: Heads?
    /// Called when the server on screen is reached again after it could not be.
    @ObservationIgnored var onReconnect: (() -> Void)?
    /// Called when the notifications of a server are none of this phone's any more.
    @ObservationIgnored var onForget: ((UUID) -> Void)?
    /// Called when a widget would show something else.
    @ObservationIgnored var reloadWidgets: (() -> Void)?
    /// Where Apple reaches the widgets. `nil` from it means that the system does not know yet.
    @ObservationIgnored var readWidgetToken: (() async -> Data?)?
    private var active = false
    /// The pairing form asked for by a link or a button.
    var pairing: PairPrefill? {
        // Another link, or closing the form, is a no to the question the form was asking.
        didSet { if pairing?.id != oldValue?.id { answerSwitch(false) } }
    }
    /// Set while `pair` waits for the person.
    private(set) var addressSwitch: AddressSwitch?
    private var switchAnswer: CheckedContinuation<Bool, Never>?
    /// Kept while the app runs.
    private var outboxes: [UUID: Outbox] = [:]
    /// Kept while the app runs, one for each server.
    private var notices: [UUID: NoticeModel] = [:]
    /// The server limits failed pairings for everyone, so the wait is for one address.
    private var pairWait: (address: String, until: Date)?
    private let now: () -> Date
    /// Those the Keychain did not take, for as long as the app runs.
    private var unkept: [Revocation] = []
    private var revoking: Set<UUID> = []
    /// A server that is gone for good must not be asked forever, nor the list grow without end.
    static let revocationLimit = 20
    static let revocationLifetime: TimeInterval = 90 * 24 * 3600

    private let directory: URL
    private let tokens: any TokenStore
    private let keys: any NoticeKeyStore
    /// `nil` where there are no widgets, as in the samples.
    private let shared: (any SharedServersStore)?
    private let language: String
    /// As last read, for a server that is paired later.
    private var widgetToken: String?
    /// The list is there and could not be read, which is not the same as having no server.
    private var unread = false
    /// `nil` in a build that no server can reach through Apple.
    private let registration: PushRegistration?
    private let makeTransport: TransportFactory

    var selected: SavedServer? { model?.server }

    struct Saved: Codable {
        var servers: [SavedServer]
        var selected: UUID?
    }

    init(
        directory: URL, tokens: any TokenStore, keys: any NoticeKeyStore = MemoryNoticeKeys(),
        shared: (any SharedServersStore)? = nil,
        language: String = NoticeModel.language(Bundle.main.preferredLocalizations),
        registration: PushRegistration? = nil, makeTransport: @escaping TransportFactory,
        now: @escaping () -> Date = { Date() }
    ) {
        self.now = now
        self.directory = directory
        self.tokens = tokens
        self.keys = keys
        self.shared = shared
        self.language = language
        self.registration = registration
        self.makeTransport = makeTransport
        var folder = directory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The caches hold private messages, so none of this goes into a backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        load()
        registration?.onToken = { [weak self] token in
            Task { await self?.renewNotices(token: token) }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: list) else {
            // Before the first unlock after a restart it is there and cannot be read.
            unread = FileManager.default.fileExists(atPath: list.path)
            return
        }
        unread = false
        let saved = try? JSONDecoder().decode(Saved.self, from: data)
        // It is only there while there is no server.
        if saved?.servers.isEmpty == false { leaveDemo() }
        servers = saved?.servers ?? []
        if let server = servers.first(where: { $0.id == saved?.selected }) ?? servers.first {
            show(server)
        }
    }

    /// The system may have started the app in the background when nothing could be read. Whoever
    /// needs the servers first has the list read again, or would take it for empty.
    private func loadIfUnread() {
        if unread { load() }
    }

    func setActive(_ active: Bool) {
        let changed = self.active != active
        self.active = active
        if active { loadIfUnread() }
        let shared = active && share()
        if changed || shared { reloadWidgets?() }
        if active, let readWidgetToken {
            Task { if let token = await readWidgetToken() { shareWidgetToken(token) } }
        }
        if active { model?.start() } else { model?.stop() }
        // Notifications may have been allowed or turned off in the settings of the phone.
        if active, let notice { Task { await notice.becameActive() } }
        quests?.setActive(active)
        ranks?.setActive(active)
        if active { retryRevocations() }
        // The system may have given the phone another address since. The answer comes to
        // `renewNotices`.
        if active, servers.contains(where: { keys.key(for: $0.id) != nil }) {
            registration?.register()
        }
    }

    /// Tells the servers that send through Apple where this phone is now. One that is out of reach
    /// is told the next time the app comes to the front.
    func renewNotices(token: Data) async {
        let using = servers.filter { keys.key(for: $0.id) != nil }.compactMap { notice(of: $0) }
        await withTaskGroup(of: Void.self) { group in
            for notice in using { group.addTask { await notice.renew(token) } }
        }
    }

    private func forgetNotices(of server: UUID) {
        notices[server]?.retire()
        notices[server] = nil
        keys.remove(for: server)
        onForget?(server)
    }

    func select(_ id: UUID) {
        guard id != model?.server.id, let server = servers.first(where: { $0.id == id }) else { return }
        model?.stop()
        show(server)
        save()
    }

    /// A link from outside. Any web page can make one, so it only changes what is shown: a pairing
    /// link fills the form, the others show a server that is saved here.
    func follow(_ link: AppLink) {
        switch link {
        case .pair(let base, let code):
            pairing = PairPrefill(address: base.absoluteString, code: code)
        case .chat(let server, let player):
            show(.chat(player), of: server)
        case .feed(let server):
            show(.feed, of: server)
        case .home(let server):
            show(.home, of: server)
        }
    }

    /// What the person is to see of a server that is saved here.
    func show(_ target: LinkTarget, of server: UUID) {
        loadIfUnread()
        // Pairing is not interrupted.
        guard pairing == nil, servers.contains(where: { $0.id == server }) else { return }
        // What the link closes on the way is not saved.
        notice?.leave()
        select(server)
        linked = LinkRequest(server: server, target: target)
    }

    /// What a link asks to see of `server`, once.
    func takeLink(for server: UUID) -> LinkTarget? {
        guard let linked, linked.server == server else { return nil }
        self.linked = nil
        return linked.target
    }

    /// Adds the server, or replaces the token and address of one already here.
    func pair(base: URL, code: String, deviceName: String) async throws {
        let client = APIClient(baseURL: base, token: nil, transport: makeTransport { _ in })
        let asked = pairing?.id
        let result: PairResult
        do {
            result = try await client.pair(code: code, deviceName: deviceName)
        } catch APIError.rateLimited(let seconds?) {
            pairWait = (Self.key(base), now().addingTimeInterval(Double(seconds)))
            throw APIError.rateLimited(retryAfter: seconds)
        }
        loadIfUnread()
        // Another host may be another machine that claims the id of a saved server, and would get
        // everything typed there from then on. Nothing changes before the answer.
        var confirmed = true
        if !Task.isCancelled, pairing?.id == asked,
            let known = servers.first(where: { $0.id == result.server.id }),
            known.address.host?.lowercased() != base.host?.lowercased()
        {
            confirmed = await confirm(
                AddressSwitch(
                    name: known.name, from: known.address.host ?? "", to: base.host ?? ""))
        }
        // The server has already made the token, so one that is not kept is given back.
        if Task.isCancelled || pairing?.id != asked {
            // The screen was closed or another link arrived.
            await revoke(keep(result.token, of: result.server.id, at: base))
            throw CancellationError()
        }
        guard confirmed else {
            pairing = nil
            await revoke(keep(result.token, of: result.server.id, at: base))
            return
        }
        let server = SavedServer(
            id: result.server.id, name: result.server.name, address: base, player: result.player)
        let replaced = servers.first { $0.id == server.id }.flatMap { old in
            tokens.token(for: old.id).map { keep($0, of: old.id, at: old.address) }
        }
        do {
            try tokens.set(result.token, for: server.id)
        } catch {
            // The old one stays in use.
            if let replaced { forget(replaced.id) }
            await revoke(keep(result.token, of: server.id, at: base))
            throw error
        }
        leaveDemo()

        // The old model must not write its events back after the cache is deleted.
        if model?.server.id == server.id {
            model?.discard()
            quests?.discard()
            ranks?.discard()
        } else {
            model?.stop()
        }
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            // Another account must not read the private messages of the previous one.
            if servers[index].player.uuid != server.player.uuid {
                deleteCache(server.id)
                deleteQuests(server.id)
                deleteRanks(server.id)
                outboxes[server.id] = nil
                // Nor what they tapped, if it still waits for a screen.
                linked = nil
            }
            servers[index] = server
        } else {
            deleteCache(server.id)
            deleteQuests(server.id)
            deleteRanks(server.id)
            servers.append(server)
        }
        // Another token, and maybe another account, with settings of its own.
        forgetNotices(of: server.id)
        show(server)
        save()
        pairing = nil
        // Only now that the new one is kept, and not waited for: the old server may be gone.
        // Others of this server may have waited for its new address.
        retryRevocations()
    }

    // MARK: Tokens to be forgotten

    /// Until the server has forgotten a token, it goes on sending notifications for it. So the
    /// token is kept, apart from those in use, and tried again whenever the app comes to the front.
    private func keep(_ token: String, of server: UUID, at address: URL) -> Revocation {
        let new = Revocation(
            id: UUID(), server: server, token: token, address: address, since: now())
        for old in revocations.dropLast(Self.revocationLimit - 1) { forget(old.id) }
        do { try tokens.keep(new) } catch { unkept.append(new) }
        return new
    }

    /// Oldest first.
    private var revocations: [Revocation] {
        (tokens.revocations() + unkept).sorted { $0.since < $1.since }
    }

    private func forget(_ id: UUID) {
        tokens.forget(id)
        unkept.removeAll { $0.id == id }
    }

    private func retryRevocations() {
        let all = revocations
        guard !all.isEmpty else { return }
        // The app may have been stopped after a token was kept and before it was out of use.
        let used = Set(servers.compactMap { tokens.token(for: $0.id) })
        for revocation in all {
            if used.contains(revocation.token)
                || now().timeIntervalSince(revocation.since) > Self.revocationLifetime
            {
                forget(revocation.id)
            } else {
                Task { await revoke(revocation) }
            }
        }
    }

    private func revoke(_ revocation: Revocation) async {
        guard revoking.insert(revocation.id).inserted else { return }
        defer { revoking.remove(revocation.id) }
        let client = APIClient(
            baseURL: revocation.address, token: revocation.token, transport: makeTransport { _ in })
        // A task of its own, because a cancelled one cannot send.
        let forgotten = await Task { () -> Bool in
            let unknown: Bool
            do {
                try await client.unpair()
                return true
            } catch {
                unknown = error as? APIError == .unauthorized
            }
            // The server may have moved, and what answers at the old address be another one. The
            // new address only gets the hash: the token would let it act as this player.
            guard let server = servers.first(where: { $0.id == revocation.server }),
                Self.key(server.address) != Self.key(revocation.address),
                let current = self.client(for: server)
            else { return unknown }
            let hash = SHA256.hash(data: Data(revocation.token.utf8))
            return (try? await current.revoke(
                tokenHash: hash.map { String(format: "%02x", $0) }.joined())) != nil
        }.value
        if forgotten { forget(revocation.id) }
    }

    var isDemo: Bool { demo != nil }

    /// Only while there is no server.
    func enterDemo(language: String = Bundle.main.preferredLocalizations.first ?? "en") {
        guard servers.isEmpty, demo == nil else { return }
        pairing = nil
        // An app that can be pushed shows its own notifications, with nothing of the system.
        let pretend = registration.map { Self.pretendRegistration($0.topic) }
        let demo = DemoServer(language: language, apple: pretend?.topic)
        self.demo = demo
        demoHeads = Heads(pictures: DemoServer.heads)
        let model = TimelineModel(
            server: demo.server, token: DemoServer.token, cache: nil, seed: demo.seed,
            makeTransport: { demo.reporting($0) }, outbox: Outbox(now: now))
        self.model = model
        let phone = pretend.map {
            ApplePhone(server: demo.server.id, keys: MemoryNoticeKeys(), registration: $0)
        }
        notice = client(for: demo.server).map {
            NoticeModel(client: $0, language: language, phone: phone)
        }
        // Nothing of the demo is written, so it has no place to keep quests in.
        quests = client(for: demo.server).map {
            QuestModel(
                client: $0, language: NoticeModel.language([language]), store: nil, placeKey: nil)
        }
        quests?.setActive(active)
        ranks = client(for: demo.server).map { RankModel(client: $0, store: nil, now: now) }
        ranks?.setActive(active)
        if active { model.start() }
    }

    /// Answers at once with a token of nobody, as the demo sends nothing anywhere.
    static func pretendRegistration(
        _ topic: AppleTopic,
        permission: any NoticePermission = FixedNoticePermission(fixed: .allowed)
    ) -> PushRegistration {
        weak var made: PushRegistration?
        let registration = PushRegistration(topic: topic) { made?.received(Data(count: 32)) }
        registration.permission = permission
        made = registration
        return registration
    }

    func leaveDemo() {
        guard demo != nil else { return }
        model?.discard()
        model = nil
        notice = nil
        quests?.discard()
        quests = nil
        ranks?.discard()
        ranks = nil
        demo = nil
        demoHeads = nil
    }

    /// The heads the screens of this moment show. Those of the demo never ask the web.
    func heads(over real: Heads) -> Heads {
        // Asking `demo`, which is observed, so that the screen hears of the change.
        demo == nil ? real : demoHeads ?? real
    }

    /// How to ask a server, without its token leaving here. `nil` when this device has none.
    func client(for server: SavedServer) -> APIClient? {
        if let demo, demo.server.id == server.id {
            return APIClient(baseURL: server.address, token: DemoServer.token, transport: demo)
        }
        // The saved address: the token was given out for it, and the caller may hold an old one.
        guard let saved = servers.first(where: { $0.id == server.id }) else { return nil }
        return tokens.token(for: saved.id).map {
            APIClient(baseURL: saved.address, token: $0, transport: makeTransport { _ in })
        }
    }

    func answerSwitch(_ yes: Bool) {
        addressSwitch = nil
        switchAnswer?.resume(returning: yes)
        switchAnswer = nil
    }

    /// Waits for the person. Cancelling the task that asks is a no.
    private func confirm(_ question: AddressSwitch) async -> Bool {
        answerSwitch(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: false) }
                switchAnswer = continuation
                addressSwitch = question
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                // A later question is not this one's to answer.
                if self?.addressSwitch?.id == question.id { self?.answerSwitch(false) }
            }
        }
    }

    func remove(_ id: UUID) async {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        // Before anything else is gone: the app can be stopped at any time.
        let revocation = tokens.token(for: id).map { keep($0, of: id, at: server.address) }
        if model?.server.id == id {
            model?.discard()
            model = nil
            notice = nil
            quests?.discard()
            quests = nil
            ranks?.discard()
            ranks = nil
        }
        forgetNotices(of: id)
        servers.removeAll { $0.id == id }
        outboxes[id] = nil
        tokens.remove(for: id)
        deleteCache(id)
        deleteQuests(id)
        deleteRanks(id)
        UserDefaults.standard.removeObject(forKey: Self.lastMapKey(id))
        if model == nil, let next = servers.first { show(next) }
        save()
        // The server may be gone, which must not keep it in the list.
        if let revocation { await revoke(revocation) }
    }

    /// Where the map looked at last is remembered.
    static func lastMapKey(_ server: UUID) -> String { "map.last.\(server.uuidString.lowercased())" }

    /// Whole seconds until pairing with `address` can work again.
    func pairSecondsLeft(for address: URL) -> Int {
        guard let pairWait, pairWait.address == Self.key(address) else { return 0 }
        return Outbox.seconds(until: pairWait.until, from: now())
    }

    /// The same server, however its address is written.
    static func key(_ address: URL) -> String {
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: true) ?? URLComponents()
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? address.absoluteString
    }

    /// The servers not on screen that answer now, for the lamps of the server menu. A server that
    /// turns this device away does not count, and nothing here touches the current connection.
    func reachableServers(timeout: Duration = .seconds(5)) async -> Set<UUID> {
        let others = servers.filter { $0.id != model?.server.id }.compactMap { server in
            tokens.token(for: server.id).map { token in
                let client = APIClient(
                    baseURL: server.address, token: token, transport: makeTransport { _ in })
                return (server.id, client)
            }
        }
        return await withTaskGroup(of: UUID?.self) { group in
            for (id, client) in others {
                group.addTask { await Self.answers(client, within: timeout) ? id : nil }
            }
            var found: Set<UUID> = []
            for await id in group {
                if let id { found.insert(id) }
            }
            return found
        }
    }

    private nonisolated static func answers(_ client: APIClient, within timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await client.status()) != nil }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            // Ends the request, or the sleep.
            group.cancelAll()
            return first
        }
    }

    private var list: URL { directory.appending(path: "servers.json") }

    private func cache(_ id: UUID) -> URL {
        directory.appending(path: "timeline-\(id.uuidString.lowercased()).json")
    }

    private func deleteCache(_ id: UUID) {
        try? FileManager.default.removeItem(at: cache(id))
    }

    private func questsFolder(_ id: UUID) -> URL {
        directory.appending(path: "quests-\(id.uuidString.lowercased())")
    }

    /// The model of this server has to be discarded before, or it may write it again.
    private func deleteRanks(_ id: UUID) {
        RankStore(directory: directory, server: id).delete()
    }

    static func questPlaceKey(_ id: UUID) -> String {
        "quests.place.\(id.uuidString.lowercased())"
    }

    /// The model of this server has to be discarded before, or it may write them again.
    private func deleteQuests(_ id: UUID) {
        try? FileManager.default.removeItem(at: questsFolder(id))
        UserDefaults.standard.removeObject(forKey: Self.questPlaceKey(id))
    }

    private func show(_ server: SavedServer) {
        let outbox = outbox(of: server)
        let model = TimelineModel(
            server: server, token: tokens.token(for: server.id), cache: cache(server.id),
            makeTransport: makeTransport, outbox: outbox)
        model.onServerName = { [weak self] name in self?.rename(server.id, to: name) }
        model.onReconnect = { [weak self] in self?.onReconnect?() }
        self.model = model
        // Without a token there is nothing to ask, and the screen asks for pairing.
        notice = notice(of: server)
        quests?.discard()
        quests = client(for: server).map {
            QuestModel(
                client: $0, language: NoticeModel.language(Bundle.main.preferredLocalizations),
                store: QuestStore(folder: questsFolder(server.id)),
                placeKey: Self.questPlaceKey(server.id))
        }
        quests?.setActive(active)
        ranks?.discard()
        ranks = client(for: server).map {
            RankModel(client: $0, store: RankStore(directory: directory, server: server.id), now: now)
        }
        ranks?.setActive(active)
        if active { model.start() }
    }

    /// What is typed for a server and on its way there, also while another one is on screen.
    func outbox(of server: SavedServer) -> Outbox {
        let outbox = outboxes[server.id] ?? Outbox(now: now)
        outboxes[server.id] = outbox
        return outbox
    }

    private func notice(of server: SavedServer) -> NoticeModel? {
        if let known = notices[server.id] { return known }
        let phone = registration.map {
            ApplePhone(server: server.id, keys: keys, registration: $0) { [weak self] in
                self?.onForget?(server.id)
            }
        }
        let new = client(for: server).map { NoticeModel(client: $0, now: now, phone: phone) }
        notices[server.id] = new
        return new
    }

    private func rename(_ id: UUID, to name: String) {
        guard let index = servers.firstIndex(where: { $0.id == id }), servers[index].name != name
        else { return }
        servers[index].name = name
        save()
    }

    private func save() {
        let saved = Saved(servers: servers, selected: model?.server.id)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: list, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        unread = false
        if share() { reloadWidgets?() }
    }

    /// A widget may not be able to read it by itself.
    private func shareWidgetToken(_ token: Data) {
        widgetToken = SharedServers.hex(token)
        if share() { reloadWidgets?() }
    }

    /// Gives the widgets what changed. Says whether anything did.
    private func share() -> Bool {
        // The demo is not saved, so it is not shared either.
        guard let shared, !unread, demo == nil else { return false }
        let old = try? shared.read()
        var new = SharedServers(
            servers: servers.map {
                SharedServers.Server(
                    id: $0.id, name: $0.name, address: $0.address, player: $0.player,
                    token: tokens.token(for: $0.id))
            }, selected: model?.server.id, language: language)
        // Without a server nobody needs it.
        if !servers.isEmpty {
            new.widgetToken = widgetToken ?? old?.widgetToken
            new.topic = registration?.topic
        }
        guard new != old else { return false }
        // An app that was signed without the group cannot, and has no widgets.
        return (try? shared.write(new)) != nil
    }
}
