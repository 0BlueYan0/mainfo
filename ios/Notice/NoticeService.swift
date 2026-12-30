import MainfoKit
import UserNotifications
import WidgetKit

/// The system runs this for every notification from Apple before it shows it.
final class NoticeService: UNNotificationServiceExtension {
    /// One for as long as the process lives, which can be several notifications.
    private static let download = HeadDownload(timeout: 5)
    private let delivery = NoticeDelivery()

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler show: @escaping (UNNotificationContent) -> Void
    ) {
        // What cannot be opened is shown as Apple got it, which says only that there is something.
        guard
            let notice = SealedNotice.open(
                request.content.userInfo, find: KeychainNoticeKeys().find)
        else { return show(request.content) }
        delivery.begin(NoticeMaker.text(notice, over: request.content), show: show)
        // Before it is shown, as the system may stop this right after, but with the text at hand if
        // this takes too long. No widget has what was said.
        if ![.msg, .mention, .test].contains(notice.kind) { WidgetCenter.shared.reloadAllTimelines() }
        nonisolated(unsafe) let text = NoticeMaker.text(notice, over: request.content)
        Task { [delivery] in
            let head = await Self.head(of: notice)
            NoticeMaker.finish(text, notice, head: head) { delivery.deliver($0) }
        }
    }

    override func serviceExtensionTimeWillExpire() { delivery.expire() }

    private static func head(of notice: NoticeContent) async -> Data? {
        guard let code = notice.skin, let data = try? await download.head(code) else { return nil }
        return HeadPicture.decode(data).flatMap(HeadPicture.enlarged)
    }
}
