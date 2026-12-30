import SwiftUI
import WidgetKit

// Only in the widget, which is what the system wakes. A server with a key for Apple asks for that
// when somebody comes or goes, from iOS 26 on. Everything else about it is in `WidgetSource`.

extension WidgetConfiguration {
    func wokenByTheServer() -> some WidgetConfiguration {
        if #available(iOS 26.0, *) {
            return pushHandler(WidgetPush.self)
        }
        return self
    }
}

@available(iOS 26.0, *)
struct WidgetPush: WidgetPushHandler {
    /// The system does not wait for this and may stop it half way.
    func pushTokenDidChange(_ info: WidgetPushInfo, widgets: [WidgetInfo]) {
        // An empty list does not mean that there are none: the system has been seen to send one
        // right after it was started.
        let choices = Set(widgets.map { $0.widgetConfigurationIntent(of: ChooseServer.self)?.choice ?? .app })
        let token = info.token
        Task { await WidgetProvider.source.register(token, for: choices) }
    }
}
