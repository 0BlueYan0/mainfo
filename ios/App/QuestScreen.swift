#if canImport(SwiftUI)
import SwiftUI
import WaypostKit

/// The quests tab: what can be done now, or the map of a chapter.
struct QuestScreen: View {
    let timeline: TimelineModel
    /// `nil` without a way to ask the server.
    let quests: QuestModel?
    @Binding var nav: QuestNav
    let openMenu: () -> Void

    var body: some View {
        if let quests {
            QuestContent(timeline: timeline, model: quests, nav: $nav, openMenu: openMenu)
                .id(ObjectIdentifier(quests))
        } else {
            QuestWall(timeline: timeline, offline: true, retry: {}, openMenu: openMenu)
        }
    }
}

private struct QuestContent: View {
    let timeline: TimelineModel
    let model: QuestModel
    @Binding var nav: QuestNav
    let openMenu: () -> Void

    @State private var camera = QuestMapCamera()

    private var offline: Bool { timeline.link == .offline || model.isStale }

    /// What the server is asked about: the chapter of the quest being read, else the one on the map.
    private var wanted: String? {
        if nav.sheet == .quest, let quest = nav.reading { return model.quest(quest)?.chapter.id }
        return nav.chapter
    }

    var body: some View {
        // A fixed container, so that another page does not count as leaving the tab.
        ZStack {
            switch model.page {
            case .none:
                QuestWall(timeline: timeline, offline: false, retry: retry, openMenu: openMenu)
            case .offline:
                QuestWall(timeline: timeline, offline: true, retry: retry, openMenu: openMenu)
            case .loading, .ready:
                // One or the other. With the list kept under it, the map did not leave the screen
                // on the way back (Xcode 27.1, iOS 27), with any UIKit view in its place too.
                if model.page == .ready, let chapter = nav.chapter.flatMap({ model.chapter($0) }) {
                    QuestMapPage(model: model, chapter: chapter, camera: camera, nav: $nav, offline: offline)
                } else {
                    QuestHome(
                        timeline: timeline, model: model, nav: $nav, offline: offline, retry: retry,
                        openMenu: openMenu)
                }
            }
        }
        .onAppear { model.setVisible(true) }
        .onDisappear {
            model.setVisible(false)
            nav.sheet = nil
        }
        .task(id: wanted) {
            if let wanted { await model.openChapter(wanted) }
        }
        .onChange(of: nav.chapter, initial: true) {
            if camera.place == nil { camera.place = model.place }
        }
        .onChange(of: camera.place) { _, place in
            if let place, place != model.place { model.place = place }
        }
        // Also at first: the book can have changed while another tab was open.
        .onChange(of: model.book, initial: true) { leaveWhatIsGone() }
        .onChange(of: model.page) { leaveWhatIsGone() }
        .sheet(item: $nav.sheet) { sheet in
            Group {
                switch sheet {
                case .chapters: QuestChapters(model: model, nav: $nav)
                case .quest: QuestSheet(model: model, camera: camera, nav: $nav)
                }
            }
            .schemePalette()
        }
    }

    private func leaveWhatIsGone() {
        switch model.page {
        case .ready: nav.keep(chapter: { model.chapter($0) != nil }, quest: { model.quest($0) != nil })
        case .none: nav.sheet = nil
        // Nothing is known yet, or no longer.
        case .loading, .offline: break
        }
    }

    private func retry() {
        if timeline.link == .offline {
            timeline.stop()
            timeline.start()
        }
        Task { await model.refresh() }
    }
}

/// The room with a board, when there are no quests to show.
private struct QuestWall: View {
    let timeline: TimelineModel
    /// Out of reach. Else the server has none.
    let offline: Bool
    let retry: () -> Void
    let openMenu: () -> Void

    var body: some View {
        BoardWall(
            timeline: timeline, text: offline ? Text("Cannot reach the server") : Text("This server has no quests"),
            retry: offline ? retry : nil, openMenu: openMenu
        ) {
            if offline { QuestBoard() } else { PinBoard() }
        }
        .schemePalette(lightsOut: offline)
    }
}

// MARK: - The map

/// The map of a chapter with the buttons of the app over it.
private struct QuestMapPage: View {
    let model: QuestModel
    let chapter: QuestChapter
    let camera: QuestMapCamera
    @Binding var nav: QuestNav
    let offline: Bool

    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { space in
            ZStack {
                QuestMap(
                    chapter: chapter, quest: { model.quest($0)?.quest }, mark: { model.mark(of: $0) },
                    icon: { model.icon($0) },
                    // With the title above and the button below, which the design keeps free.
                    insets: EdgeInsets(
                        top: space.safeAreaInsets.top + 65, leading: 0, bottom: space.safeAreaInsets.bottom + 94,
                        trailing: 0),
                    selected: $nav.selected, camera: camera
                )
                .ignoresSafeArea()
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    bottom
                }
            }
        }
        .foregroundStyle(palette.ink)
        .accessibilityAction(.escape) { nav.back() }
        // The chapter brings its own pictures, but not those of the quests it links to.
        .task(id: chapter) {
            model.needIcons(chapter.links.compactMap { model.quest($0.quest)?.quest.icon })
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Metrics.small) {
            Button {
                nav.back()
            } label: {
                IconView(.back, size: 26, weight: 2.6)
                    .foregroundStyle(palette.accentText)
                    .frame(width: Metrics.field, height: Metrics.field)
                    .modifier(MapCard(radius: 24))
            }
            .buttonStyle(.steady)
            .accessibilityLabel("Back")
            Button {
                nav.sheet = .chapters
            } label: {
                let row = model.row(of: chapter.id)
                HStack(spacing: Metrics.small) {
                    QuestName(chapter.title).multilineTextAlignment(.leading)
                    Text(verbatim: "\(row?.done ?? 0)/\(row?.total ?? 0)")
                        .monospacedDigit()
                        .foregroundStyle(palette.muted)
                        .fixedSize()
                    IconView(.chevron, size: 18, weight: 2.8)
                }
                .padding(.leading, Metrics.edge)
                .padding(.trailing, 12)
                .padding(.vertical, 6)
                .frame(minHeight: Metrics.field)
                .modifier(MapCard(radius: 24))
            }
            .buttonStyle(.steady)
            .accessibilityLabel("Change chapter")
            .accessibilityValue(QuestName.text(chapter.title))
            Spacer(minLength: 0)
            if offline {
                HStack(spacing: Metrics.small) {
                    IconView(.offline, size: 20, weight: 2.3)
                    Text("Offline").font(.system(.subheadline, design: .rounded, weight: .bold))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: Metrics.field)
                .modifier(MapCard(radius: 24))
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(.body, design: .rounded, weight: .bold))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, Metrics.edge)
    }

    private var bottom: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Button {
                if camera.isFitted { camera.zoomIn() } else { camera.showAll() }
            } label: {
                IconView(camera.isFitted ? .zoomIn : .fit, size: 25, weight: 2.3)
                    .foregroundStyle(palette.accentText)
                    .frame(width: 52, height: 52)
                    .modifier(MapCard(radius: 26))
            }
            .buttonStyle(.steady)
            .accessibilityLabel(camera.isFitted ? Text("Zoom in") : Text("Show all"))
            if let quest = nav.selected.flatMap({ model.quest($0)?.quest }) { card(quest) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, 12)
    }

    private func card(_ quest: Quest) -> some View {
        let mark = model.mark(of: quest.id)
        return Button {
            nav.read(quest.id)
        } label: {
            HStack(spacing: 12) {
                QuestIcon(quest: quest, model: model, size: 52)
                VStack(alignment: .leading, spacing: Metrics.tight) {
                    QuestName(quest.title).font(.system(.body, design: .rounded, weight: .bold))
                    HStack(spacing: 6) {
                        IconView(mark.icon, size: 18, weight: 2.5)
                        Text(mark.title)
                        if case .half(let percent) = mark { Text(verbatim: "\(percent)%").monospacedDigit() }
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(mark.text(palette))
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                IconView(.up, size: 20, weight: 2.6).foregroundStyle(palette.muted)
            }
            .padding(.leading, 12)
            .padding(.trailing, Metrics.edge)
            .padding(.vertical, 12)
            .frame(minHeight: 76)
            .modifier(MapCard(radius: 28))
        }
        .buttonStyle(.steady)
        .accessibilityHint("Open quest")
        .accessibilityIdentifier("quest-card")
    }
}

// MARK: - Pieces

extension QuestMark {
    var icon: Icon {
        switch self {
        case .done(let unclaimed): unclaimed ? .gift : .check
        case .half: .half
        case .open: .quest
        case .locked: .message
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .done(let unclaimed): unclaimed ? "Rewards to claim" : "Done"
        case .half: "Halfway"
        case .open: "Can start"
        case .locked: "Not ready"
        }
    }

    /// The label of the state, filled.
    func chip(_ palette: Palette) -> (fill: Paint, ink: Paint) {
        switch self {
        case .done(let unclaimed): unclaimed ? (palette.badge, palette.markInk) : (palette.quest, palette.questInk)
        case .half, .open: (palette.ach, palette.achInk)
        case .locked: (palette.leave, palette.leaveInk)
        }
    }

    /// The same as plain text.
    func text(_ palette: Palette) -> Paint {
        switch self {
        case .done(let unclaimed): unclaimed ? palette.gameText(.red) : palette.live
        case .half, .open: palette.ink
        case .locked: palette.muted
        }
    }
}

/// The name of a quest or a chapter, some of which have none.
struct QuestName: View {
    private let title: String?
    private let ink: Paint?

    @Environment(\.palette) private var palette

    init(_ title: String?, ink: Paint? = nil) {
        self.title = title
        self.ink = ink
    }

    var body: some View {
        Self.text(title).foregroundStyle(ink ?? (Self.isNamed(title) ? palette.ink : palette.muted))
    }

    static func isNamed(_ title: String?) -> Bool { !(title ?? "").isEmpty }

    static func text(_ title: String?) -> Text {
        isNamed(title) ? Text(verbatim: title ?? "") : Text("No name")
    }
}

/// The small picture of a quest, which asks for its icon itself.
struct QuestIcon: View {
    let quest: Quest
    let model: QuestModel
    let size: CGFloat

    var body: some View {
        QuestPicture(
            quest: quest, mark: model.mark(of: quest.id), icon: quest.icon.flatMap { model.icon($0) }, size: size
        )
        .task(id: quest.icon) {
            if let icon = quest.icon { model.needIcons([icon]) }
        }
    }
}
#endif
