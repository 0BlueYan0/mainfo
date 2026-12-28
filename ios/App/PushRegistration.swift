import Foundation
import MainfoKit

/// The address the system gives this phone at Apple. It can change at any time and must not be
/// kept, so it is asked for again whenever it is needed.
@MainActor
final class PushRegistration {
    struct NoToken: Error {}

    /// The system may never answer, as on a simulator without the hardware for it.
    static let patience = Duration.seconds(15)

    /// What a server has to send to for this app to get it.
    let topic: AppleTopic
    /// Every token, also one nobody has asked for.
    var onToken: ((Data) -> Void)?
    /// Waits out the time above. Replaced by tests.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private let ask: () -> Void
    private var waiting: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var last = 0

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
        keys.key(for: server).map { AppleAddress(token: token, key: $0) }
    }

    func forget() {
        keys.remove(for: server)
        onForget()
    }

    /// Nothing is kept for this pairing from now on.
    func retire() { retired = true }
}
