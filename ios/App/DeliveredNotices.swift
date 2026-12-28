import Foundation

/// A notification in the notification center.
struct DeliveredNotice: Sendable {
    let id: String
    let thread: String
    let notice: ArrivedNotice
}

/// What the app asks of the notification center, so that tests need no system.
protocol NoticeCenter: Sendable {
    func delivered() async -> [DeliveredNotice]
    func remove(_ ids: [String])
    /// The system has the notification when this returns. `done` runs once it has taken it.
    func add(_ missed: MissedReply, done: @escaping @Sendable () -> Void)
}

/// Keeps the notification center to what has not been seen, and no missed text is lost over that.
@MainActor
final class DeliveredNotices {
    /// For the screens, which the delegate does not make. Set before there are any.
    static var current: DeliveredNotices?

    private let store: ServerStore
    private let center: any NoticeCenter

    init(store: ServerStore, center: any NoticeCenter) {
        self.store = store
        self.center = center
    }

    // The threads of the extension, which is not built where the tests of this run.

    nonisolated static func group(_ server: UUID) -> String { server.uuidString.lowercased() }

    nonisolated static func thread(_ server: UUID, _ player: UUID) -> String {
        "\(group(server))/\(player.uuidString.lowercased())"
    }

    /// Says that a reply was not sent, with its text in the field if nothing else is there.
    func post(_ missed: MissedReply, done: @escaping @Sendable () -> Void) {
        var missed = missed
        // Someone else is paired there since it was typed. That it was not sent is all they are told.
        if let server = store.servers.first(where: { $0.id == missed.server }),
            server.player.uuid != missed.author
        {
            missed = MissedReply(id: missed.id, server: nil, author: nil, player: nil, text: "")
        }
        if let (outbox, key) = field(of: missed), outbox.draft(for: key).isEmpty { putBack(missed) }
        center.add(missed, done: done)
    }

    /// Puts the text of a missed reply into its field, behind whatever is there. Only once: it may
    /// have been sent from there or changed since.
    func putBack(_ missed: MissedReply) {
        guard let (outbox, key) = field(of: missed), !outbox.restored.contains(missed.id) else {
            return
        }
        outbox.keep(unsent: missed.text, for: key)
        outbox.restored.insert(missed.id)
    }

    /// `nil` when the server is gone, or paired with another player than the one who typed it.
    private func field(of missed: MissedReply) -> (Outbox, DraftKey)? {
        guard let server = store.servers.first(where: { $0.id == missed.server }),
            server.player.uuid == missed.author
        else { return nil }
        return (store.outbox(of: server), missed.player.map { .chat($0.uuid) } ?? .feed)
    }

    /// The conversation is on screen.
    func sawChat(with player: UUID, of server: UUID) async {
        let thread = Self.thread(server, player)
        await clear { $0 == thread }
    }

    /// The feed is on screen, which does not show private messages as read.
    func sawFeed(of server: UUID) async {
        let group = Self.group(server)
        await clear { $0 == group }
    }

    /// The notifications of a server are none of this phone's any more. Their texts still go back
    /// if the one who typed them is the one paired there now.
    func forget(_ server: UUID) async {
        let group = Self.group(server)
        await clear { $0 == group || $0.hasPrefix(group + "/") }
    }

    private func clear(_ matches: (String) -> Bool) async {
        let found = await center.delivered().filter { matches($0.thread) }
        for case .missed(let missed) in found.map(\.notice) { putBack(missed) }
        if !found.isEmpty { center.remove(found.map(\.id)) }
    }
}

#if canImport(UIKit)
import UserNotifications

/// The notification center of the system.
struct SystemNotices: NoticeCenter {
    let keys: any NoticeKeyStore

    func delivered() async -> [DeliveredNotice] {
        let keys = keys
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { shown in
                continuation.resume(
                    returning: shown.map {
                        DeliveredNotice(
                            id: $0.request.identifier,
                            thread: $0.request.content.threadIdentifier,
                            notice: ArrivedNotice($0.request, keys: keys))
                    })
            }
        }
    }

    func remove(_ ids: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func add(_ missed: MissedReply, done: @escaping @Sendable () -> Void) {
        let content = UNMutableNotificationContent()
        content.title =
            switch missed.title {
            case .privateReply(let name): String(localized: "The reply to \(name) was not sent")
            case .publicReply: String(localized: "The reply in the public chat was not sent")
            case .unreadable: String(localized: "The reply was not sent")
            }
        content.body = missed.text
        content.threadIdentifier = missed.thread
        content.userInfo = missed.userInfo
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: missed.id.uuidString, content: content, trigger: nil)
        ) { _ in done() }
    }
}
#endif
