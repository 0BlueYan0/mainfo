#if DEBUG
import CryptoKit
import MainfoKit
import UIKit
import UserNotifications

/// `-notice message`, `-notice mention` and `-notice event` show a notification once the app is left,
/// made by the code of the extension, which the system does not run on a simulator. `-reply-draft`
/// opens the chat with a reply that was not sent.
@MainActor
enum SampleNotice {
    /// What the example is sealed with, for the app to open it when it is answered or tapped.
    static let keys = MemoryNoticeKeys()

    /// Alex of the design, who is not the player of any sample.
    private static let alex = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!

    static func draft(arguments: [String], server: SavedServer?, replies: NoticeReply) {
        guard arguments.contains("-reply-draft"), let server else { return }
        replies.tap(
            .missed(
                MissedReply(
                    server: server.id, author: server.player.uuid,
                    player: .of(alex, named: "Alex"), text: "等我十分鐘")))
    }

    static func show(arguments: [String], server: UUID?) {
        guard let at = arguments.firstIndex(of: "-notice"), at + 1 < arguments.count,
            let (sealed, notice) =
                arguments[at + 1] == "event"
                ? event : message(arguments[at + 1] == "mention" ? "mention" : "msg", of: server)
        else { return }
        let head = HeadPicture.decode(SampleData.samHead).flatMap(HeadPicture.enlarged)
        NoticeMaker.finish(NoticeMaker.text(notice, over: sealed), notice, head: head) { made in
            nonisolated(unsafe) let content = made
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                Task { @MainActor in
                    // The app shows no banners of its own.
                    while UIApplication.shared.applicationState != .background {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
                    try? await UNUserNotificationCenter.current().add(
                        UNNotificationRequest(identifier: "sample", content: content, trigger: trigger))
                }
            }
        }
    }

    /// The example of the protocol, sealed as the mod seals it, but from the server of the sample,
    /// so that answering and tapping it lead somewhere.
    private static func message(_ type: String, of server: UUID?)
        -> (UNNotificationContent, NoticeContent)?
    {
        guard let url = Bundle.main.url(forResource: "samples/apns-notification", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var payload = file["payload"] as? [String: Any],
            var plain = file["content"] as? [String: Any],
            let server,
            let bytes = (file["key"] as? String).flatMap({ Data(base64Encoded: $0) }),
            let key = NoticeKey(bytes: bytes)
        else { return nil }
        plain["type"] = type
        plain["server"] = server.uuidString
        plain["player"] = alex.uuidString
        guard let json = try? JSONSerialization.data(withJSONObject: plain),
            let box = try? AES.GCM.seal(
                json, using: SymmetricKey(data: key.bytes), authenticating: Data(key.id.utf8))
        else { return nil }
        payload["k"] = key.id
        payload["c"] = box.combined?.base64EncodedString()
        keys.set(key, for: server)
        let content = UNMutableNotificationContent()
        content.userInfo = payload
        return SealedNotice.open(payload, find: keys.find).map { (content, $0) }
    }

    private static var event: (UNNotificationContent, NoticeContent)? {
        let json =
            #"{"type":"join","title":"Sam","body":"上線了","server":"\#(UUID())","player":"\#(UUID())"}"#
        return (try? JSONDecoder().decode(NoticeContent.self, from: Data(json.utf8)))
            .map { (UNMutableNotificationContent(), $0) }
    }
}
#endif
