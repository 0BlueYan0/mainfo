import CryptoKit
import Foundation
import MainfoKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the person has a widget show.
enum WidgetChoice: Hashable, Sendable {
    /// Whatever the app shows.
    case app
    case server(UUID)

    /// A server that is gone counts as not chosen.
    func server(of all: some Collection<UUID>, selected: UUID?) -> UUID? {
        if case .server(let id) = self, all.contains(id) { return id }
        if let selected, all.contains(selected) { return selected }
        return all.first
    }
}

/// Asks the servers for the widgets and remembers what they said. All widgets share one, as they
/// run in the same process.
actor WidgetSource {
    /// The system does not say how long it waits.
    struct Limits: Sendable {
        /// For the status and the events, which are asked for together.
        var answer = Duration.seconds(6)
        /// For the faces after them, and for registering meanwhile.
        var faces = Duration.seconds(3)
    }

    /// What is written down.
    private struct Memory: Codable, Equatable {
        /// For the time in which the list of servers cannot be read.
        var all: [UUID] = []
        var selected: UUID?
        var language: String?
        var servers: [UUID: WidgetSnapshot] = [:]
        var registrations: [UUID: Registration] = [:]
        /// The hash of the token the app has read, once the system has said another.
        var replaced: String?
    }

    /// What a server was told of where Apple reaches the widgets. With hashes only, as whoever has
    /// the token and the key of an owner can wake the phone.
    private struct Registration: Codable, Equatable {
        let pairing: String
        let token: String
        let date: Date
        /// It has no key for Apple, or is from before there were widgets.
        let refused: Bool
    }

    /// Answers may only be shared between widgets that would ask the same.
    private struct Pairing: Hashable {
        let server: UUID
        let address: URL
        /// A hash, so that this is no place to find the token.
        let token: String
    }

    private struct Outcome: Sendable {
        let snapshot: WidgetSnapshot
        let faces: [UUID: HeadImage]
        let next: Date
    }

    private let shared: any SharedServersStore
    private let folder: URL
    /// That of the system, before the app has said which it uses.
    private let language: String
    private let limits: Limits
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let words: @Sendable (String) -> WidgetWords
    private let transport: any HTTPTransport
    private let head: HeadFetch
    private let heads: HeadStore
    /// `nil` from it means that the system does not know yet.
    private let pushToken: @Sendable () async -> Data?
    private var running: [Pairing: Task<Outcome?, Never>] = [:]

    /// The system may empty `folder` at any time.
    init(
        shared: any SharedServersStore, folder: URL, language: String, limits: Limits = Limits(),
        timeZone: TimeZone = .autoupdatingCurrent, now: @escaping @Sendable () -> Date = { Date() },
        words: @escaping @Sendable (String) -> WidgetWords = { WidgetWords(language: $0) },
        transport: any HTTPTransport, head: @escaping HeadFetch,
        pushToken: @escaping @Sendable () async -> Data? = { nil }
    ) {
        self.shared = shared
        self.folder = folder
        self.language = language
        self.limits = limits
        self.timeZone = timeZone
        self.now = now
        self.words = words
        self.transport = transport
        self.head = head
        self.pushToken = pushToken
        heads = HeadStore(folder: folder.appending(path: "heads"))
    }

    /// Asks the server and says what to show from now on.
    func timeline(for choice: WidgetChoice) async -> WidgetTimeline {
        // The app may pair, remove or show another server while its widget is asking. What comes
        // back is of no use then, and it is asked once more.
        for _ in 0..<2 {
            guard let list = try? read() else { break }
            guard let server = server(for: choice, in: list), let token = server.token else { break }
            guard let outcome = await ask(server, token), let list = try? read(),
                self.server(for: choice, in: list)?.id == server.id
            else { continue }
            return timeline(
                outcome.snapshot, server.id, list.language, outcome.faces, reload: outcome.next)
        }
        return await picture(for: choice)
    }

    /// What is known already, without asking anyone.
    func picture(for choice: WidgetChoice) async -> WidgetTimeline {
        let retry = now() + WidgetSchedule.retry
        guard let list = try? read() else {
            // As before the first unlock after a restart. That is not the same as having no server.
            let memory = remembered()
            let language = memory.language ?? language
            let id = choice.server(of: memory.all, selected: memory.selected)
            guard let id, let snapshot = memory.servers[id] else {
                return still(.room(.init()), id, language, reload: retry)
            }
            return timeline(snapshot, id, language, await kept(snapshot), reload: retry)
        }
        guard let server = server(for: choice, in: list) else {
            return still(.door(.join), nil, list.language, reload: nil)
        }
        guard server.token != nil else {
            return still(.door(.pairAgain), server.id, list.language, reload: now() + WidgetSchedule.refused)
        }
        let snapshot = remembered().servers[server.id] ?? Self.unknown(server)
        return timeline(snapshot, server.id, list.language, await kept(snapshot), reload: retry)
    }

    private func timeline(
        _ snapshot: WidgetSnapshot, _ server: UUID, _ language: String, _ faces: [UUID: HeadImage],
        reload: Date
    ) -> WidgetTimeline {
        WidgetTimeline(
            entries: WidgetSchedule.entries(
                of: snapshot, server: server, from: now(), words: words(language), timeZone: timeZone),
            faces: faces, reload: reload)
    }

    /// A picture that nothing happens to.
    private func still(
        _ scene: WidgetPicture.Scene, _ server: UUID?, _ language: String, reload: Date?
    ) -> WidgetTimeline {
        let picture = WidgetPicture(scene: scene, server: server, language: language)
        return WidgetTimeline(entries: [.init(date: now(), picture: picture)], reload: reload)
    }

    // MARK: The servers of the app

    /// Forgets what is of no server any more, or of an earlier pairing. Throws while the list cannot
    /// be read, and nothing is forgotten for that.
    private func read() throws -> SharedServers {
        // Nothing at all until this version of the app was opened once.
        let list = try shared.read() ?? SharedServers(language: language)
        let old = remembered()
        var memory = old
        memory.all = list.servers.map(\.id)
        memory.selected = list.selected
        memory.language = list.language
        func isCurrent(_ id: UUID, _ pairing: String) -> Bool {
            list.servers.contains { $0.id == id && Self.hash($0.token) == pairing }
        }
        memory.servers = old.servers.filter { isCurrent($0, $1.pairing) }
        memory.registrations = old.registrations.filter { isCurrent($0, $1.pairing) }
        if memory != old { remember(memory) }
        return list
    }

    private func server(for choice: WidgetChoice, in list: SharedServers) -> SharedServers.Server? {
        choice.server(of: list.servers.map(\.id), selected: list.selected).flatMap { id in
            list.servers.first { $0.id == id }
        }
    }

    /// Whether it is still the same pairing at the same address.
    private static func has(_ server: SharedServers.Server, in list: SharedServers) -> Bool {
        list.servers.contains {
            $0.id == server.id && $0.token == server.token && $0.address == server.address
        }
    }

    private func knows(_ server: SharedServers.Server) -> Bool {
        (try? read()).map { Self.has(server, in: $0) } ?? false
    }

    private static func unknown(_ server: SharedServers.Server) -> WidgetSnapshot {
        WidgetSnapshot(pairing: hash(server.token) ?? "", me: server.player, name: server.name)
    }

    private static func hash(_ token: String?) -> String? {
        token.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: Asking

    /// `nil` if the pairing is not the one of the app any more.
    private func ask(_ server: SharedServers.Server, _ token: String) async -> Outcome? {
        let pairing = Pairing(
            server: server.id, address: server.address, token: Self.hash(token) ?? "")
        if let task = running[pairing] { return await task.value }
        let task = Task {
            let outcome = await answer(server, token)
            running[pairing] = nil
            return outcome
        }
        running[pairing] = task
        return await task.value
    }

    private func answer(_ server: SharedServers.Server, _ token: String) async -> Outcome? {
        let client = APIClient(baseURL: server.address, token: token, transport: transport)
        async let status = Self.within(limits.answer) { try await client.status() }
        async let events = Self.within(limits.answer) {
            try await client.events(before: nil, limit: 200)
        }
        let answer = await WidgetAnswer(status, events)
        var known = remembered().servers[server.id] ?? Self.unknown(server)
        let next = known.take(answer, at: now())
        let faces: [UUID: HeadImage]
        if case .fresh = answer {
            async let registered: Void = register(server, token, client)
            faces = await bring(&known, client)
            await registered
        } else {
            faces = await kept(known)
        }

        // Only now, as all of this took its time.
        guard knows(server) else { return nil }
        var memory = remembered()
        memory.servers[server.id] = known
        remember(memory)
        return Outcome(snapshot: known, faces: faces, next: next)
    }

    /// What `work` comes to, or an error when the time is up. Work that goes on although it was
    /// cancelled is not waited for.
    private static func within<Value: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> Value
    ) async -> Result<Value, any Error> {
        let (results, first) = AsyncStream<Result<Value, any Error>>.makeStream()
        let working = Task {
            do { first.yield(.success(try await work())) } catch { first.yield(.failure(error)) }
        }
        let waiting = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            first.yield(.failure(URLError(.timedOut)))
        }
        defer {
            working.cancel()
            waiting.cancel()
        }
        for await result in results { return result }
        return .failure(CancellationError())
    }

    // MARK: Being woken

    /// Tells the servers of these widgets what the system has just said. Whatever does not get
    /// there is made up for when the widgets ask the next time.
    func register(_ push: Data, for choices: Set<WidgetChoice>) async {
        guard let list = try? read() else { return }
        // Also if none of the servers is told now, that of the app is not to be used any more.
        _ = current(SharedServers.hex(push), or: list.widgetToken)
        // Two of them can show the same one.
        let shown = Set(choices.compactMap { server(for: $0, in: list)?.id })
        await withTaskGroup(of: Void.self) { group in
            for server in list.servers where shown.contains(server.id) {
                guard let token = server.token else { continue }
                let client = APIClient(baseURL: server.address, token: token, transport: transport)
                group.addTask { await self.register(server, token, client, push: push) }
            }
        }
    }

    /// Does nothing if the server knows already. It forgets after a day without being told.
    private func register(
        _ server: SharedServers.Server, _ token: String, _ client: APIClient, push: Data? = nil
    ) async {
        guard let pairing = Self.hash(token), let list = try? read(), let topic = list.topic,
            Self.has(server, in: list)
        else { return }
        let last = remembered().registrations[server.id].flatMap {
            WidgetSchedule.isOver(WidgetSchedule.registered, since: $0.date, at: now()) ? nil : $0
        }
        if last?.refused == true { return }
        let pushToken = pushToken
        let sent = await Self.within(limits.faces) { () -> (token: String, refused: Bool)? in
            var known = push
            if known == nil { known = await pushToken() }
            // The app may have left the server meanwhile.
            guard await self.knows(server),
                let push = await self.current(known.map(SharedServers.hex), or: list.widgetToken)
            else { return nil }
            let hash = Self.hash(push) ?? ""
            if last?.token == hash { return nil }
            do {
                try await client.setWidgetPush(topic, token: push)
                return (hash, false)
            } catch APIError.badRequest, APIError.notSupported {
                return (hash, true)
            }
        }
        // Any other failure is tried again the next time.
        guard case .success(let (hash, refused)?) = sent else { return }
        var memory = remembered()
        memory.registrations[server.id] = Registration(
            pairing: pairing, token: hash, date: now(), refused: refused)
        remember(memory)
    }

    /// The token to register: what the system says, or else what the app has read. That can be from
    /// before the system changed it, and is not used any more then.
    private func current(_ said: String?, or read: String?) -> String? {
        var memory = remembered()
        guard let said else { return Self.hash(read) == memory.replaced ? nil : read }
        if let read {
            memory.replaced = read == said ? nil : Self.hash(read)
            if memory != remembered() { remember(memory) }
        }
        return said
    }

    // MARK: Faces

    /// Those on the phone.
    private func kept(_ snapshot: WidgetSnapshot) async -> [UUID: HeadImage] {
        let time = now()
        return await faces(of: snapshot) { [heads] in await heads.read($0, now: time)?.image }
    }

    /// Asks for the skins if somebody is new or it was long ago, and downloads what is missing.
    private func bring(_ snapshot: inout WidgetSnapshot, _ client: APIClient) async -> [UUID: HeadImage] {
        let end = ContinuousClock.now + limits.faces
        let time = now()
        let people = snapshot.seats.map(\.uuid)
        var skins = snapshot.skins
        let asked = snapshot.skinsAsked.map { !WidgetSchedule.isOver(3600, since: $0, at: time) } ?? false
        if !people.isEmpty, !asked || people.contains(where: { skins[$0] == nil }),
            // An older mod has none. Any other failure leaves what is known too.
            case .success(let list?) = await Self.within(limits.faces, { try await client.skins(etag: nil) })
        {
            skins = list.skins
            snapshot.skinsAsked = time
        }
        snapshot.skins = skins.filter { people.contains($0.key) }
        let (heads, head) = (heads, head)
        return await faces(of: snapshot) { code in
            let known = await heads.read(code, now: time)
            if let known, time.timeIntervalSince(known.fetched) < HeadStore.lifetime { return known.image }
            let left = end - ContinuousClock.now
            guard left > .zero, case .success(let data) = await Self.within(left, { try await head(code) })
            else { return known?.image }
            return await heads.keep(data, for: code, now: time) ?? known?.image
        }
    }

    /// One for each skin, all at the same time.
    private func faces(
        of snapshot: WidgetSnapshot, _ face: @escaping @Sendable (String) async -> HeadImage?
    ) async -> [UUID: HeadImage] {
        let codes = Set(snapshot.seats.compactMap { snapshot.skins[$0.uuid] })
        let images = await withTaskGroup(of: (String, HeadImage?).self) { group in
            for code in codes { group.addTask { (code, await face(code)) } }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        return snapshot.skins.compactMapValues { images[$0] }
    }

    // MARK: Memory

    private var file: URL { folder.appending(path: "widgets.json") }

    /// Read every time: while the phone was locked there was nothing to be read.
    private func remembered() -> Memory {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Memory.self, from: $0) } ?? Memory()
    }

    private func remember(_ memory: Memory) {
        guard let data = try? JSONEncoder().encode(memory) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

#if canImport(Darwin)
/// Sends the few requests of a widget. The extension has little memory, and one server must not use
/// up all of it with an answer that does not end.
final class WidgetTransport: HTTPTransport {
    static let limit = 1024 * 1024

    private let session: URLSession

    init(timeout: Duration = WidgetSource.Limits().answer) {
        // Without cookies, a cache or anything on the disk.
        let configuration = HeadDownload.configuration
        configuration.timeoutIntervalForRequest = timeout / .seconds(1)
        configuration.timeoutIntervalForResource = timeout / .seconds(1)
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        let (bytes, response) = try await session.bytes(for: request)
        // Ends the transfer when it is given up half way.
        defer { bytes.task.cancel() }
        let http = response as? HTTPURLResponse
        return HTTPReply(
            body: try await HeadPicture.collect(bytes, upTo: Self.limit), status: http?.statusCode ?? 0,
            retryAfter: HTTPReply.seconds(retryAfter: http?.value(forHTTPHeaderField: "Retry-After")),
            etag: http?.value(forHTTPHeaderField: "ETag"))
    }

    /// A widget does not stay to listen.
    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        throw URLError(.unsupportedURL)
    }
}
#endif
