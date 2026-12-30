import SwiftUI
import WidgetKit

/// Who is online and what happened, on the Home Screen.
@main
struct MainfoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "app.ccysoft.mainfo.room", intent: ChooseServer.self, provider: WidgetProvider()
        ) { entry in
            WidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Players online")
        .supportedFamilies([.systemSmall, .systemMedium])
        // The sofa is closer to the edge than the system leaves.
        .contentMarginsDisabled()
        .notForTheCar()
        .wokenByTheServer()
    }
}

extension WidgetConfiguration {
    /// Nobody can keep a widget out of there. It goes to the end of the list.
    fileprivate func notForTheCar() -> some WidgetConfiguration {
        if #available(iOS 26.0, *) {
            return disfavoredLocations([.carPlay], for: [.systemSmall])
        }
        return self
    }
}

struct WidgetEntry: TimelineEntry {
    let date: Date
    let picture: WidgetPicture
    var faces: [UUID: HeadImage] = [:]
}

struct WidgetProvider: AppIntentTimelineProvider {
    /// That of the phone, for as long as the app has not said which it is in.
    private static let language =
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh-Hant" : "en"

    /// One for all widgets, as two of the same server ask only once.
    static let source = WidgetSource(
        shared: KeychainSharedServers(), folder: URL.cachesDirectory.appending(path: "Widget"),
        language: language, transport: WidgetTransport(), head: HeadDownload(timeout: 3).head,
        pushToken: {
            if #available(iOS 26.0, *) { return await WidgetCenter.shared.currentPushInfo?.token }
            return nil
        })

    /// The empty room.
    func placeholder(in context: Context) -> WidgetEntry {
        WidgetEntry(
            date: .now, picture: WidgetPicture(scene: .room(.init()), server: nil, language: Self.language))
    }

    func snapshot(for intent: ChooseServer, in context: Context) async -> WidgetEntry {
        // In the list of widgets to add nobody is asked, and nothing of the server is shown.
        guard !context.isPreview else {
            let shared = try? KeychainSharedServers().read()
            return WidgetEntry(
                date: .now,
                picture: .sample(WidgetWords(language: shared?.language ?? Self.language)))
        }
        return Self.entries(await Self.source.picture(for: intent.choice))[0]
    }

    func timeline(for intent: ChooseServer, in context: Context) async -> Timeline<WidgetEntry> {
        let timeline = await Self.source.timeline(for: intent.choice)
        return Timeline(
            entries: Self.entries(timeline), policy: timeline.reload.map(TimelineReloadPolicy.after) ?? .never)
    }

    private static func entries(_ timeline: WidgetTimeline) -> [WidgetEntry] {
        timeline.entries.map { WidgetEntry(date: $0.date, picture: $0.picture, faces: timeline.faces) }
    }
}

/// Hands on what the system says about where the widget is.
struct WidgetEntryView: View {
    let entry: WidgetEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var background

    var body: some View {
        let wide = family == .systemMedium
        WidgetView(
            picture: entry.picture, faces: entry.faces, wide: wide,
            look: WidgetLook(mode, background: background)
        )
        .containerBackground(for: .widget) { WidgetBackdrop(picture: entry.picture, wide: wide) }
        .widgetURL(entry.picture.link)
    }
}
