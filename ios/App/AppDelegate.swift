import Intents
import MainfoKit
import UIKit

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
            tokens: KeychainTokenStore(), keys: KeychainNoticeKeys(), registration: registration,
            makeTransport: { URLSessionTransport(onConnection: $0) })
        // The messages of its notifications, which the system was told for their heads.
        store.onForget = { INInteraction.delete(with: NoticeMaker.group($0)) }
        return store
    }()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if DEBUG
        SampleNotice.show(arguments: ProcessInfo.processInfo.arguments)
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
