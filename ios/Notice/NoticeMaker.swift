import Foundation
import Intents
import MainfoKit
import UserNotifications

// Compiled into the app too, for its tests and because it has to know the names given here.

/// Turns the content of a notification into what the system shows.
enum NoticeMaker {
    /// Which actions a notification has. A quest or a death has none.
    static let messageCategory = "msg"
    static let mentionCategory = "mention"

    /// Everything of one server.
    static func group(_ server: UUID) -> String { server.uuidString.lowercased() }

    /// Private messages are stacked by the other player, the rest by server.
    static func thread(_ notice: NoticeContent) -> String {
        guard notice.kind == .msg, let player = notice.player else { return group(notice.server) }
        return "\(group(notice.server))/\(player.uuidString.lowercased())"
    }

    /// The words alone, which need nothing from anywhere. The sealed content stays in it.
    static func text(
        _ notice: NoticeContent, over original: UNNotificationContent
    ) -> UNMutableNotificationContent {
        let content =
            original.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.threadIdentifier = thread(notice)
        if notice.player != nil {
            switch notice.kind {
            case .msg: content.categoryIdentifier = messageCategory
            case .mention: content.categoryIdentifier = mentionCategory
            default: break
            }
        }
        return content
    }

    /// Adds the head, a PNG large enough for the system. Somebody speaking gets the look of a
    /// conversation, also without a head. `done` runs once, on any thread.
    static func finish(
        _ content: UNMutableNotificationContent, _ notice: NoticeContent, head: Data?,
        done: @escaping @Sendable (UNNotificationContent) -> Void
    ) {
        guard notice.kind == .msg || notice.kind == .mention, let player = notice.player else {
            return done(attaching(head, to: content))
        }
        let id = player.uuidString.lowercased()
        let sender = INPerson(
            personHandle: INPersonHandle(value: id, type: .unknown), nameComponents: nil,
            displayName: notice.title, image: head.map { INImage(imageData: $0) },
            contactIdentifier: nil, customIdentifier: id)
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: notice.body,
            speakableGroupName: nil, conversationIdentifier: content.threadIdentifier,
            serviceName: nil, sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.groupIdentifier = group(notice.server)
        // Only used here from now on.
        nonisolated(unsafe) let (content, intent2) = (content, intent)
        interaction.donate { _ in
            // Refused to an app without the right for it, whose message still has to be shown.
            done((try? content.updating(from: intent2)) ?? attaching(head, to: content))
        }
    }

    private static func attaching(
        _ head: Data?, to content: UNMutableNotificationContent
    ) -> UNNotificationContent {
        guard let head else { return content }
        // The system moves the file away once the notification is shown.
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        if (try? head.write(to: file)) != nil,
            let picture = try? UNNotificationAttachment(identifier: "head", url: file)
        {
            content.attachments = [picture]
        }
        return content
    }
}

/// Hands a notification to the system once: whole, or its words when the time is up.
final class NoticeDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: (text: UNNotificationContent, show: (UNNotificationContent) -> Void)?

    func begin(_ text: UNNotificationContent, show: @escaping (UNNotificationContent) -> Void) {
        lock.withLock { waiting = (text, show) }
    }

    func deliver(_ content: UNNotificationContent) { take()?.show(content) }

    func expire() {
        guard let waiting = take() else { return }
        waiting.show(waiting.text)
    }

    private func take() -> (text: UNNotificationContent, show: (UNNotificationContent) -> Void)? {
        lock.withLock {
            defer { waiting = nil }
            return waiting
        }
    }
}
