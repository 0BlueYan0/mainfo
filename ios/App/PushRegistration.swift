import Foundation
import MainfoKit
import Observation

#if canImport(UserNotifications)
import UserNotifications
#endif

/// Whether the phone lets the app show notifications.
enum NoticeAllowed: Sendable {
    case unasked, allowed, denied
}

/// The permission of the system, which tests, the demo and the screenshots replace.
protocol NoticePermission: Sendable {
    func state() async -> NoticeAllowed
    /// Shows the question of the system, which it does once. `state` has the answer.
    func ask() async
}

/// One that answers by itself, for where the system is never to be asked.
struct FixedNoticePermission: NoticePermission {
    let fixed: NoticeAllowed
    /// The question stays open, for the picture of an app that waits for it.
    var neverAnswers = false

    func state() async -> NoticeAllowed { fixed }

    func ask() async {
        if neverAnswers { try? await Task.sleep(for: .seconds(3600)) }
    }
}

struct SystemNoticePermission: NoticePermission {
    func state() async -> NoticeAllowed {
        #if canImport(UserNotifications)
        // With the callbacks, as the settings themselves cannot leave the thread they came on.
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                switch settings.authorizationStatus {
                case .notDetermined: continuation.resume(returning: .unasked)
                case .denied: continuation.resume(returning: .denied)
                // Also provisional and ephemeral, which show notifications.
                default: continuation.resume(returning: .allowed)
                }
            }
        }
        #else
        .unasked
        #endif
    }

    func ask() async {
        #if canImport(UserNotifications)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                continuation.resume()
            }
        }
        #endif
    }
}

/// The address the system gives this phone at Apple. It can change at any time and must not be
/// kept, so it is asked for again whenever it is needed.
@MainActor @Observable
final class PushRegistration {
    struct NoToken: Error {}

    /// The system may never answer, as on a simulator without the hardware for it.
    static let patience = Duration.seconds(15)

    /// What a server has to send to for this app to get it.
    let topic: AppleTopic
    /// Every token, also one nobody has asked for.
    @ObservationIgnored var onToken: ((Data) -> Void)?
    /// Waits out the time above. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    /// Replaced by tests, the demo and the screenshots.
    @ObservationIgnored var permission: any NoticePermission = SystemNoticePermission()
    /// As last read, one for all servers. In memory only, as it changes outside the app.
    private(set) var allowed: NoticeAllowed?
    @ObservationIgnored private let ask: () -> Void
    @ObservationIgnored private var waiting: [Int: CheckedContinuation<Data, any Error>] = [:]
    @ObservationIgnored private var last = 0

    init(topic: AppleTopic, register: @escaping () -> Void) {
        self.topic = topic
        ask = register
    }

    /// `nil` for a build that no server can reach through Apple. What it was built for is in its
    /// Info.plist: nothing tells an app how it was signed.
    nonisolated static func topic(bundle: String?, environment: String?) -> AppleTopic? {
        guard let bundle, let environment, ["production", "sandbox"].contains(environment) else {
            return nil
        }
        return AppleTopic(topic: bundle, environment: environment)
    }

    /// The answer comes to `onToken`.
    func register() { ask() }

    @discardableResult
    func readAllowed() async -> NoticeAllowed {
        let read = await permission.state()
        if read != allowed { allowed = read }
        return read
    }

    func token() async throws -> Data {
        last += 1
        let id = last
        let limit = Task {
            guard (try? await pause(Self.patience)) != nil else { return }
            waiting.removeValue(forKey: id)?.resume(throwing: NoToken())
        }
        defer { limit.cancel() }
        return try await withCheckedThrowingContinuation {
            waiting[id] = $0
            ask()
        }
    }

    func received(_ token: Data) {
        for waiter in takeWaiting() { waiter.resume(returning: token) }
        onToken?(token)
    }

    func failed() {
        for waiter in takeWaiting() { waiter.resume(throwing: NoToken()) }
    }

    private func takeWaiting() -> [CheckedContinuation<Data, any Error>] {
        defer { waiting = [:] }
        return Array(waiting.values)
    }
}

/// What the notifications of one server need to come through Apple.
@MainActor
final class ApplePhone {
    private let server: UUID
    private let keys: any NoticeKeyStore
    private let registration: PushRegistration
    private let onForget: () -> Void
    private var retired = false

    init(
        server: UUID, keys: any NoticeKeyStore, registration: PushRegistration,
        onForget: @escaping () -> Void = {}
    ) {
        self.server = server
        self.keys = keys
        self.registration = registration
        self.onForget = onForget
    }

    var topic: AppleTopic { registration.topic }
    var allowed: NoticeAllowed? { registration.allowed }

    @discardableResult
    func readAllowed() async -> NoticeAllowed { await registration.readAllowed() }

    /// Shows the question of the system if it was never answered.
    func ask() async -> NoticeAllowed {
        if await registration.readAllowed() == .unasked { await registration.permission.ask() }
        return await registration.readAllowed()
    }

    /// To turn notifications on. The key is kept before the server gets it, so that the extension
    /// can open the first notification already, and stays the same until it is forgotten.
    func address() async throws -> AppleAddress {
        let token = try await registration.token()
        // The server may have been removed or paired again meanwhile, and its key must not return.
        guard !retired else { throw CancellationError() }
        if let known = address(token: token) { return known }
        let key = NoticeKey.make()
        try keys.set(key, for: server)
        return AppleAddress(token: token, key: key)
    }

    /// `nil` if there is no key, as the server then does not send here.
    func address(token: Data) -> AppleAddress? {
        guard !retired else { return nil }
        return keys.key(for: server).map { AppleAddress(token: token, key: $0) }
    }

    func forget() {
        guard !retired else { return }
        keys.remove(for: server)
        onForget()
    }

    /// The server was removed or paired again. An answer from before can still come, and a key that
    /// is kept by then belongs to the next pairing.
    func retire() { retired = true }
}
