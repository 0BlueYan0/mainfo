import Intents
import MainfoKit
import UIKit
import UserNotifications
import WidgetKit

/// Holds what has to be there without a screen: the system starts the app for the answer to a
/// notification, and hands the address for notifications to the delegate only.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// `nil` in a build that no server can reach through Apple.
    let registration: PushRegistration? = PushRegistration.topic(
        bundle: Bundle.main.bundleIdentifier,
        environment: Bundle.main.object(forInfoDictionaryKey: "MainfoPushEnvironment") as? String
    ).map { topic in
        PushRegistration(topic: topic) { UIApplication.shared.registerForRemoteNotifications() }
    }

    private(set) lazy var store: ServerStore = {
        #if DEBUG
        if let sample = SampleData.store(arguments: ProcessInfo.processInfo.arguments) { return sample }
        #endif
        let store = ServerStore(
            directory: URL.applicationSupportDirectory.appending(path: "Mainfo"),
            tokens: KeychainTokenStore(), keys: KeychainNoticeKeys(),
            shared: KeychainSharedServers(), registration: registration,
            makeTransport: { URLSessionTransport(onConnection: $0) })
        // The messages of its notifications, which the system was told for their heads.
        store.onForget = { [weak self] server in
            INInteraction.delete(with: NoticeMaker.group(server))
            Task { await self?.delivered.forget(server) }
        }
        store.reloadWidgets = { WidgetCenter.shared.reloadAllTimelines() }
        if registration != nil, #available(iOS 26.0, *) {
            store.readWidgetToken = { await WidgetCenter.shared.currentPushInfo?.token }
        }
        return store
    }()

    /// What opens a notification that came through Apple.
    private lazy var keys: any NoticeKeyStore = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-notice") { return SampleNotice.keys }
        #endif
        return KeychainNoticeKeys()
    }()

    // The types are written out, as the store refers to one of these and they to the store.
    private lazy var delivered: DeliveredNotices = DeliveredNotices(
        store: self.store, center: SystemNotices(keys: self.keys))
    private lazy var replies: NoticeReply = NoticeReply(
        store: self.store, delivered: self.delivered, background: NoticeReply.systemTime)

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Before this returns: the answer that started the app is handed over right after.
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(NoticeReply.categories)
        DeliveredNotices.current = delivered
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        SampleNotice.show(arguments: arguments, server: store.selected?.id)
        SampleNotice.draft(arguments: arguments, server: store.selected, replies: replies)
        #endif
        return true
    }

    func application(
        _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
    ) {
        registration?.received(token)
    }

    func application(
        _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        registration?.failed()
    }
}

// The system does not say which thread it calls on. These run on the main one, and so do the
// completion handlers behind them.
extension AppDelegate: @preconcurrency UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        replies.shows(ArrivedNotice(notification.request, keys: keys)) ? [.banner, .list, .sound] : []
    }

    /// Swiping a notification away is not reported.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let notice = ArrivedNotice(response.notification.request, keys: keys)
        if response.actionIdentifier == NoticeReply.action,
            let typed = response as? UNTextInputNotificationResponse
        {
            await replies.reply(typed.userText, to: notice)
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            replies.tap(notice)
        }
    }
}
