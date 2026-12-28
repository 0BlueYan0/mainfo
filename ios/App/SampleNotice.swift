#if DEBUG
import MainfoKit
import UIKit
import UserNotifications

/// `-notice message` and `-notice event` show a notification once the app is left, made by the code of
/// the extension, which the system does not run on a simulator.
@MainActor
enum SampleNotice {
    static func show(arguments: [String]) {
        guard let at = arguments.firstIndex(of: "-notice"), at + 1 < arguments.count,
            let (sealed, notice) = arguments[at + 1] == "event" ? event : message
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

    /// The example of the protocol, sealed as the mod seals it.
    private static var message: (UNNotificationContent, NoticeContent)? {
        guard let url = Bundle.main.url(forResource: "samples/apns-notification", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let payload = file["payload"] as? [String: Any],
            let text = (file["content"] as? [String: Any])?["server"] as? String,
            let server = UUID(uuidString: text),
            let bytes = (file["key"] as? String).flatMap({ Data(base64Encoded: $0) }),
            let key = NoticeKey(bytes: bytes)
        else { return nil }
        let keys = MemoryNoticeKeys()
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
