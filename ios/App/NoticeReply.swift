import Foundation
import MainfoKit

/// A reply that did not get through, as its own notification carries it. The text is in there
/// because the system may stop the app before anyone taps it.
struct MissedReply: Equatable, Sendable {
    /// Also the identifier of its notification.
    var id = UUID()
    /// `nil` when nobody knows: the notification answered could not be opened.
    let server: UUID?
    /// Who typed it. Another player paired in their place must not get to read it.
    let author: UUID?
    /// `nil` for the public chat.
    let player: Player?
    let text: String

    var title: MissedTitle {
        if let player { .privateReply(player.name) } else { server == nil ? .unreadable : .publicReply }
    }

    /// Stacked like the notifications it answers, so that the same things clear it.
    var thread: String {
        guard let server else { return "" }
        return player.map { DeliveredNotices.thread(server, $0.uuid) } ?? DeliveredNotices.group(server)
    }

    private static let key = "missed"

    var userInfo: [AnyHashable: Any] {
        var fields = ["id": id.uuidString]
        fields["text"] = text.isEmpty ? nil : text
        fields["server"] = server?.uuidString
        fields["author"] = author?.uuidString
        fields["player"] = player?.uuid.uuidString
        fields["name"] = player?.name
        return [Self.key: fields]
    }

    init(id: UUID = UUID(), server: UUID?, author: UUID?, player: Player?, text: String) {
        self.id = id
        self.server = server
        self.author = author
        self.player = player
        self.text = text
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let fields = userInfo[Self.key] as? [String: String],
            let id = fields["id"].flatMap(UUID.init(uuidString:))
        else { return nil }
        let player = fields["player"].flatMap(UUID.init(uuidString:)).flatMap { uuid in
            fields["name"].map { Player.of(uuid, named: $0) }
        }
        self.init(
            id: id, server: fields["server"].flatMap(UUID.init(uuidString:)),
            author: fields["author"].flatMap(UUID.init(uuidString:)), player: player,
            text: fields["text"] ?? "")
    }
}

/// The titles of a missed reply, put into words where the system is told.
enum MissedTitle: Equatable {
    case privateReply(String)
    case publicReply
    case unreadable
}

/// What the app believes of a notification it is handed.
enum ArrivedNotice: Equatable, Sendable {
    /// Sealed by a server this phone gave a key to.
    case opened(NoticeContent)
    /// Made by this app.
    case missed(MissedReply)
    case unreadable

    /// Whoever runs a server can have Apple deliver any user info, so ours is only believed in a
    /// notification that was not pushed. Sealed content proves itself either way.
    init(
        userInfo: [AnyHashable: Any], pushed: Bool,
        find: (String) -> (server: UUID, key: NoticeKey)?
    ) {
        if !pushed, let missed = MissedReply(userInfo: userInfo) {
            self = .missed(missed)
        } else {
            self = SealedNotice.open(userInfo, find: find).map(ArrivedNotice.opened) ?? .unreadable
        }
    }
}

extension Player {
    /// The kit only makes players from what a server sends.
    static func of(_ uuid: UUID, named name: String) -> Player {
        let fields = ["uuid": uuid.uuidString, "name": name]
        return try! JSONDecoder().decode(Player.self, from: JSONEncoder().encode(fields))
    }
}

/// Asks the system for time in the background. `expired` runs when the system says it is over,
/// which may be before our own limit. The returned closure gives the time back.
typealias BackgroundTime =
    @MainActor (_ expired: @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void

/// What a person does with a notification.
@MainActor
final class NoticeReply {
    /// The system gives about 30 seconds, and the notice of a failure has to fit in too.
    static let limit = Duration.seconds(20)

    /// Replaced by tests, so that they do not wait for real.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private let store: ServerStore
    private let delivered: DeliveredNotices
    private let background: BackgroundTime

    init(store: ServerStore, delivered: DeliveredNotices, background: @escaping BackgroundTime) {
        self.store = store
        self.delivered = delivered
        self.background = background
    }

    /// Sends what was typed on a notification to the server it came from. Returns once it was
    /// taken, or once the system has the notice that says it was not. Never sends twice: the server
    /// may have taken it although no answer came.
    func reply(_ typed: String, to notice: ArrivedNotice) async {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Before anything is sent: someone else may be paired while it is on its way.
        func author(on server: UUID) -> UUID? {
            store.servers.first { $0.id == server }?.player.uuid
        }
        let missed: MissedReply
        var request: (@Sendable (APIClient) async throws -> Void)?
        switch notice {
        case .opened(let content):
            if content.kind == .msg, let player = content.player {
                // The text goes as it is: whatever is in it, only this player gets it.
                let name = content.title
                missed = MissedReply(
                    server: content.server, author: author(on: content.server),
                    player: .of(player, named: name), text: text)
                request = { try await $0.sendMsg(to: name, text) }
            } else if content.kind == .mention {
                missed = MissedReply(
                    server: content.server, author: author(on: content.server), player: nil,
                    text: text)
                // As in the field of the feed, which has the text if it is not sent: a command, and
                // what may have become one, is not for everybody to read.
                switch OutgoingMessage.parse(text) {
                case .chat(let text): request = { try await $0.sendChat(text) }
                case .msg(let to, let text): request = { try await $0.sendMsg(to: to, text) }
                case .unsupportedCommand, nil: break
                }
            } else {
                return
            }
        case .unreadable:
            missed = MissedReply(server: nil, author: nil, player: nil, text: text)
        case .missed:
            return
        }
        // The server of the notification, whichever is on screen.
        let client = store.servers.first { $0.id == missed.server }.flatMap(store.client(for:))
        await withCheckedContinuation { (over: CheckedContinuation<Void, Never>) in
            let attempt = Attempt()
            attempt.outcome = { [delivered] sent in
                for task in attempt.tasks { task.cancel() }
                if sent {
                    attempt.giveBack()
                    over.resume()
                } else {
                    // The app may be stopped once this returns, so the system has to have it.
                    delivered.post(missed) {
                        Task { @MainActor in
                            attempt.giveBack()
                            over.resume()
                        }
                    }
                }
            }
            attempt.time = background {
                attempt.finish(sent: false)
                // Now, not when the system has answered: it ends the app if the time is kept.
                attempt.giveBack()
            }
            guard let client, let request else { return attempt.finish(sent: false) }
            attempt.tasks = [
                Task {
                    do { try await request(client) } catch { return attempt.finish(sent: false) }
                    attempt.finish(sent: true)
                },
                Task { [pause] in
                    do { try await pause(Self.limit) } catch { return }
                    attempt.finish(sent: false)
                },
            ]
        }
    }

    /// The notification was tapped.
    func tap(_ notice: ArrivedNotice) {
        switch notice {
        case .opened(let content):
            if content.kind == .test { return }
            if content.kind == .msg, let player = content.player {
                store.show(.player(.of(player, named: content.title)), of: content.server)
            } else {
                store.show(.feed, of: content.server)
            }
        case .missed(let missed):
            guard let server = missed.server else { return }
            // Someone else is paired there now, who is not shown what was typed, nor to whom.
            let now = store.servers.first { $0.id == server }?.player.uuid
            if let now, now != missed.author { return }
            delivered.putBack(missed)
            store.show(missed.player.map(LinkTarget.player) ?? .feed, of: server)
        case .unreadable:
            break
        }
    }

    /// Whether a notification that comes while the app is open is shown.
    func shows(_ notice: ArrivedNotice) -> Bool {
        guard case .opened(let content) = notice, content.kind == .msg, let player = content.player,
            let model = store.model, model.server.id == content.server
        else { return true }
        return model.screen != .chat(player)
    }
}

/// One answer on its way, which ends once: sent, failed, or out of time.
@MainActor
private final class Attempt {
    var outcome: ((_ sent: Bool) -> Void)?
    var tasks: [Task<Void, Never>] = []
    var time: (@MainActor () -> Void)?

    func finish(sent: Bool) {
        let tell = outcome
        outcome = nil
        tell?(sent)
    }

    func giveBack() {
        let end = time
        time = nil
        end?()
    }
}

#if canImport(UIKit)
import UIKit
import UserNotifications

extension ArrivedNotice {
    init(_ request: UNNotificationRequest, keys: any NoticeKeyStore) {
        self.init(
            userInfo: request.content.userInfo,
            pushed: request.trigger is UNPushNotificationTrigger, find: keys.find)
    }
}

extension NoticeReply {
    static let action = "reply"

    /// The typing actions. Whoever holds a locked phone must not speak in its owner's name.
    static var categories: Set<UNNotificationCategory> {
        let titles = [
            NoticeMaker.messageCategory: String(localized: "Reply"),
            NoticeMaker.mentionCategory: String(localized: "Reply in the public chat"),
        ]
        return Set(
            titles.map { category, title in
                // iOS opens the field of a lone typing action at once and never shows its title, so
                // the empty field has to say that the answer is public.
                let hint = category == NoticeMaker.mentionCategory ? title : ""
                let typed = UNTextInputNotificationAction(
                    identifier: action, title: title, options: [.authenticationRequired],
                    textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: hint)
                return UNNotificationCategory(
                    identifier: category, actions: [typed], intentIdentifiers: [])
            })
    }

    static let systemTime: BackgroundTime = { expired in
        let task = UIApplication.shared.beginBackgroundTask(withName: "reply") {
            MainActor.assumeIsolated { expired() }
        }
        return { UIApplication.shared.endBackgroundTask(task) }
    }
}
#endif
