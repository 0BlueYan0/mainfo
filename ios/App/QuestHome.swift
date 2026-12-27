#if canImport(SwiftUI)
import SwiftUI
import WaypostKit

/// What can be done now: what is half done, the rewards to claim and what can be started.
struct QuestHome: View {
    let timeline: TimelineModel
    let model: QuestModel
    @Binding var nav: QuestNav
    let offline: Bool
    let retry: () -> Void
    let openMenu: () -> Void

    @Environment(\.palette) private var palette
    @State private var position: ScrollPosition
    @State private var scrolled: Scrolled

    /// Not something to draw again for, so SwiftUI does not watch it.
    private final class Scrolled {
        var top: Double
        init(_ top: Double) { self.top = top }
    }

    init(
        timeline: TimelineModel, model: QuestModel, nav: Binding<QuestNav>, offline: Bool,
        retry: @escaping () -> Void, openMenu: @escaping () -> Void
    ) {
        self.timeline = timeline
        self.model = model
        _nav = nav
        self.offline = offline
        self.retry = retry
        self.openMenu = openMenu
        // From the start: scrolling there once the list has appeared ended somewhere else.
        _position = State(initialValue: ScrollPosition(y: nav.wrappedValue.listTop))
        _scrolled = State(initialValue: Scrolled(nav.wrappedValue.listTop))
    }

    private static let title = Font.system(.body, design: .rounded, weight: .bold)

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.page == .ready {
                GeometryReader { space in list(space.size.height) }
            } else {
                HStack(spacing: 12) {
                    Spinner(size: 26)
                    Text("Loading quests").font(Self.title)
                }
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.bubblePadding) {
            Text("Quests")
                .font(.system(.title, design: .rounded, weight: .bold))
                .fixedSize()
                .frame(minHeight: Metrics.field)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if offline {
                PillLabel(.offline, Text("Offline"), style: .headerOnChrome)
            } else {
                ServerButton(name: timeline.server.name, action: openMenu)
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    // MARK: The list

    private func list(_ height: CGFloat) -> some View {
        let half = QuestLists.ranked(model.half)
        let isEmpty = half.isEmpty && model.open.count == 0
        return ScrollView {
            Group {
                if isEmpty {
                    // The board takes the middle of what is left.
                    VStack(alignment: .leading, spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            top
                            unclaimed
                        }
                        wall
                    }
                    .frame(minHeight: max(0, height - 28), alignment: .top)
                } else {
                    // Lazy, as a chapter that is opened can have hundreds of rows.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        top
                        halfDone(half)
                        unclaimed
                        canStart
                    }
                }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.top, Metrics.tight)
            .padding(.bottom, Metrics.section)
        }
        .refreshable { await model.refresh() }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Double.self) {
            $0.contentOffset.y + $0.contentInsets.top
        } action: { [scrolled] _, top in
            scrolled.top = top
        }
        .onDisappear { nav.listTop = max(0, scrolled.top) }
    }

    @ViewBuilder private var top: some View {
        if offline { lastSaid.padding(.bottom, 12) }
        let rows = model.chapters.flatMap(\.chapters)
        let done = rows.reduce(0) { $0 + $1.done }
        let total = rows.reduce(0) { $0 + $1.total }
        Button {
            nav.sheet = .chapters
        } label: {
            HStack(spacing: 12) {
                IconView(.quests, size: 26, weight: 2.1)
                Text("Chapters").frame(maxWidth: .infinity, alignment: .leading)
                number(Text(verbatim: "\(done)/\(total)"))
                IconView(.next, size: 20, weight: 2.6).foregroundStyle(palette.muted)
            }
            .modifier(QuestRowShape(isFirst: true, isLast: true))
        }
        .buttonStyle(.steady)
        .accessibilityIdentifier("quest-chapters")
    }

    /// When what is shown was true, and a way to ask again.
    private var lastSaid: some View {
        WrapLayout(placement: .lastTrailing, spacing: 12, lineSpacing: Metrics.small) {
            HStack(spacing: 12) {
                IconView(.activity, size: 24, weight: 2.1)
                if let date = model.asOf {
                    if Calendar.current.isDateInToday(date) {
                        Text(verbatim: ClockTime.text(Int64(date.timeIntervalSince1970 * 1000)))
                    } else {
                        Text(date, format: .dateTime.month().day().hour().minute())
                    }
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            Button(action: retry) {
                HStack(spacing: Metrics.small) {
                    IconView(.retry, size: 20, weight: 2.4)
                    Text("Retry")
                }
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .padding(.horizontal, Metrics.edge)
                .frame(minHeight: Metrics.minTap)
                .background(palette.ground.color, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.steady)
        }
        .font(Self.title)
        .padding(.leading, Metrics.edge)
        .padding(.trailing, Metrics.small)
        .padding(.vertical, Metrics.small)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: Metrics.bubble, style: .circular))
    }

    @ViewBuilder private func halfDone(_ half: [QuestHalfEntry]) -> some View {
        if !half.isEmpty {
            heading(Text("Halfway"), half.count)
            let hasMore = half.count > QuestLists.short
            let shown = nav.showsAllHalf ? half : Array(half.prefix(QuestLists.short))
            ForEach(shown) { entry in
                quest(
                    entry.quest, percent: entry.percent, isFirst: entry.id == shown.first?.id,
                    isLast: !hasMore && entry.id == shown.last?.id)
            }
            if hasMore {
                Button {
                    nav.showsAllHalf.toggle()
                } label: {
                    HStack(spacing: 12) {
                        (nav.showsAllHalf ? Text("Show less") : Text("All \(half.count)"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        IconView(.chevron, size: 20, weight: 2.6)
                            .rotationEffect(.degrees(nav.showsAllHalf ? 180 : 0))
                    }
                    .foregroundStyle(palette.accentText)
                    .modifier(QuestRowShape(isFirst: false, isLast: true, height: 56))
                }
                .buttonStyle(.steady)
            }
        }
    }

    @ViewBuilder private var unclaimed: some View {
        let list = model.unclaimed
        if list.count > 0 {
            let isOpen = nav.showsUnclaimed
            fold(isOpen: isOpen, count: list.count, isFirst: true, isLast: !isOpen, height: 60) {
                nav.showsUnclaimed.toggle()
            } label: {
                IconView(.gift, size: 21, weight: 2.2)
                    .foregroundStyle(palette.markInk)
                    .frame(width: 36, height: 36)
                    .background(palette.badge.color, in: Circle())
                Text("Rewards to claim")
            }
            .padding(.top, Metrics.section)
            if isOpen {
                if QuestLists.foldsByChapter(list) {
                    sections(list.sections, prefix: "unclaimed-", startsCard: false)
                } else {
                    let quests = list.sections.flatMap(\.quests)
                    ForEach(quests, id: \.id) { one in
                        quest(one, isFirst: false, isLast: one.id == quests.last?.id)
                    }
                }
            }
        }
    }

    @ViewBuilder private var canStart: some View {
        let list = model.open
        if list.count > 0 {
            heading(Text("Can start"), list.count)
            let sections = Dictionary(list.sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let groups = model.chapters.filter { $0.chapters.contains { sections[$0.id] != nil } }
            ForEach(groups) { group in
                if let named = group.group {
                    QuestName(named.title, ink: palette.muted)
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .padding(.horizontal, Metrics.tight)
                        .padding(.top, group.id == groups.first?.id ? Metrics.small : 20)
                        .padding(.bottom, 12)
                        .accessibilityAddTraits(.isHeader)
                }
                self.sections(group.chapters.compactMap { sections[$0.id] }, prefix: "open-", startsCard: true)
            }
        }
    }

    /// Chapters that open to their quests, as the rows of one card.
    private func sections(_ sections: [QuestSection], prefix: String, startsCard: Bool) -> some View {
        ForEach(sections) { section in
            let isOpen = nav.isOpen(prefix + section.id)
            let isLast = section.id == sections.last?.id
            fold(
                isOpen: isOpen, count: section.quests.count, isFirst: startsCard && section.id == sections.first?.id,
                isLast: isLast && !isOpen, height: 56
            ) {
                nav.toggle(prefix + section.id)
            } label: {
                QuestName(section.chapter.title)
            }
            if isOpen {
                ForEach(section.quests, id: \.id) { one in
                    quest(one, isFirst: false, isLast: isLast && one.id == section.quests.last?.id)
                }
            }
        }
    }

    // MARK: Rows

    private func number(_ text: Text) -> some View {
        text.monospacedDigit().foregroundStyle(palette.muted).fixedSize()
    }

    private func heading(_ text: Text, _ count: Int) -> some View {
        HStack(spacing: Metrics.small) {
            text
            number(Text(verbatim: "\(count)"))
        }
        .font(.system(.title3, design: .rounded, weight: .bold))
        .padding(.horizontal, Metrics.tight)
        .padding(.top, Metrics.section)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func fold(
        isOpen: Bool, count: Int, isFirst: Bool, isLast: Bool, height: CGFloat, action: @escaping () -> Void,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HStack(spacing: 12) { label() }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                number(Text(verbatim: "\(count)"))
                IconView(.next, size: 20, weight: 2.6)
                    .foregroundStyle(palette.muted)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .modifier(QuestRowShape(isFirst: isFirst, isLast: isLast, height: height))
        }
        .buttonStyle(.steady)
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
    }

    private func quest(_ quest: Quest, percent: Int? = nil, isFirst: Bool, isLast: Bool) -> some View {
        Button {
            nav.read(quest.id)
        } label: {
            HStack(spacing: 12) {
                QuestIcon(quest: quest, model: model, size: 44)
                QuestName(quest.title)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let percent {
                    number(Text(verbatim: "\(percent)%"))
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                }
            }
            .modifier(QuestRowShape(isFirst: isFirst, isLast: isLast))
        }
        .buttonStyle(.steady)
    }

    // MARK: Nothing to do

    private var wall: some View {
        let rows = model.chapters.flatMap(\.chapters)
        let isDone = !rows.isEmpty && rows.allSatisfy { $0.done == $0.total }
        return VStack(spacing: Metrics.section) {
            PinnedQuests(isDone: isDone)
            (isDone ? Text("All quests done") : Text("Nothing to do right now"))
                .font(.system(.title3, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
        }
        .padding(.top, Metrics.section)
        .padding(.bottom, Metrics.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One row of a card. The rows are apart, for a long card to be drawn row by row.
struct QuestRowShape: ViewModifier {
    let isFirst, isLast: Bool
    var height: CGFloat = 60

    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let top = isFirst ? Metrics.bubble : 0
        let bottom = isLast ? Metrics.bubble : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
            topTrailingRadius: top, style: .circular)
        content
            .font(.system(.body, design: .rounded, weight: .bold))
            .padding(.horizontal, Metrics.edge)
            .padding(.vertical, Metrics.small)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(palette.chrome.color, in: shape)
            .overlay(alignment: .top) {
                if !isFirst { Rectangle().fill(palette.line.color).frame(height: 1) }
            }
            .contentShape(shape)
    }
}
#endif
