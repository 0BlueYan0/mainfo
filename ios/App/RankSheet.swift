import Foundation
import MainfoKit

/// The people of one range.
struct RankRows: Equatable {
    /// In the order of the server, each of them once.
    let all: [PlayTimes.Entry]
    /// The most seconds anybody was in the game, which make a whole bar.
    let longest: Double

    private let stage: [PlayTimes.Entry?]
    /// Those who are not on the stage.
    let belowStage: [PlayTimes.Entry]

    init(_ entries: [PlayTimes.Entry]) {
        var seen: Set<UUID> = []
        let all = entries.filter { seen.insert($0.player.uuid).inserted }
        let stage = (1...3).map { place in all.first { $0.rank == place } }
        let up = Set(stage.compactMap { $0?.player.uuid })
        self.all = all
        self.stage = stage
        belowStage = all.filter { !up.contains($0.player.uuid) }
        longest = all.map { RankBar.seconds($0).reduce(0, +) }.max() ?? 0
    }

    /// Who is first, second or third.
    func onStage(_ place: Int) -> PlayTimes.Entry? { stage[place - 1] }
}

/// How long the three parts of a bar are, in points.
struct RankBar: Equatable {
    /// A part this short still shows its color.
    static let shortest = 3.0
    static let gap = 2.0

    var played, before, afk: Double

    init(_ entry: PlayTimes.Entry, longest: Double, track: Double) {
        var parts = Self.seconds(entry).map { seconds in
            // The design leaves room for the gaps in the longest.
            seconds > 0 && longest > 0 ? max(Self.shortest, seconds / longest * track * 0.96) : 0
        }
        // Short parts made longer may not fit beside a long one.
        let over = parts.reduce(0, +) + 2 * Self.gap - track
        if over > 0, let most = parts.indices.max(by: { parts[$0] < parts[$1] }), parts[most] > 0 {
            parts[most] = max(Self.shortest, parts[most] - over)
        }
        (played, before, afk) = (parts[0], parts[1], parts[2])
    }

    /// As fractions, which cannot overflow, whatever a server sends.
    static func seconds(_ entry: PlayTimes.Entry) -> [Double] {
        [entry.active, entry.before ?? 0, entry.afk].map { max(0, Double($0)) }
    }
}

/// The first three stand on a stage, without bars. Scrolled down they are rows like the others, so
/// that every bar in sight has the same scale.
enum RankStage {
    /// How far the list is scrolled when the three have become rows. The rows start this far down,
    /// so the first is right at the top then.
    static let travel: CGFloat = 40

    static func isListed(at offset: CGFloat, now listed: Bool) -> Bool {
        offset > (listed ? 16 : 24)
    }

    /// Where a scroll that would end at `offset` ends instead, never halfway.
    static func rest(at offset: CGFloat) -> CGFloat {
        guard offset > 0, offset < travel else { return offset }
        return offset < travel / 2 ? 0 : travel
    }
}

/// Where the row of the one who looks is, to hold it at that edge while it is out of sight.
enum OwnRow: Equatable {
    case above, inSight, below

    static func place(top: CGFloat, bottom: CGFloat, from start: CGFloat, to end: CGFloat) -> OwnRow {
        switch (top < start, bottom > end) {
        case (true, false): .above
        case (false, true): .below
        default: .inSight
        }
    }
}

extension PlayTimes {
    func list(_ range: RankRange) -> [Entry] {
        switch range {
        case .today: today
        case .week: week
        case .month: month
        case .all: all
        }
    }
}

extension PlayTimeWords {
    /// Over two lines for a narrow place, never between a number and its unit.
    static func folded(_ text: String) -> String {
        let parts = text.split(separator: " ")
        // The space after a number does not break.
        return stride(from: 0, to: parts.count, by: 2)
            .map { parts[$0..<min($0 + 2, parts.count)].joined(separator: "\u{00A0}") }
            .joined(separator: "\n")
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Who has played the longest, on a sheet from the bottom.
struct RankSheet: View {
    let ranks: RankModel
    let me: Player
    let offline: Bool
    /// Only pictures of a certain language need others.
    var words = PlayTimeWords.app
    @State var range = RankRange.week
    @State var picked: UUID?

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            tabs
            RankList(
                rows: RankRows(ranks.times?.list(range) ?? []), me: me, range: range, words: words,
                picked: $picked)
            // Another range starts from its top.
            .id(range)
        }
        .foregroundStyle(palette.ink)
        .fontDesign(.rounded)
        .background(palette.pop.color)
        .onAppear { ranks.setVisible(true) }
        .onDisappear { ranks.setVisible(false) }
        .presentationDetents([.fraction(0.76), .large])
        .presentationDragIndicator(.visible)
        // Pulling the list scrolls it, also while the sheet is low. The top of the sheet moves it.
        .presentationContentInteraction(.scrolls)
        .presentationBackground(palette.pop.color)
        .presentationCornerRadius(Metrics.sheet)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Metrics.small) {
            WrapLayout(placement: .leading, spacing: 10, lineSpacing: Metrics.tight) {
                Text("Leaderboard")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                if offline {
                    PillLabel(.offline, Text("Offline"), style: .headerOnChrome)
                    if let updated = ranks.updated { updatedLabel(updated) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.minTap, alignment: .leading)
            CircleButton(
                icon: .close, title: Text("Close"), diameter: Metrics.minTap, iconSize: 20, weight: 2.6,
                action: { dismiss() })
        }
        .padding(.top, 21)
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, 6)
    }

    private func updatedLabel(_ time: Date) -> some View {
        let text = WidgetClock.text(time, at: Date(), timeZone: .current)
        return HStack(spacing: Metrics.tight) {
            IconView(.retry, size: 16, weight: 2.8)
            Text(verbatim: text)
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(palette.muted)
        .fixedSize()
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last updated \(text)")
    }

    private var tabs: some View {
        SharedRow(spacing: 2) {
            ForEach(RankRange.allCases, id: \.self) { one in
                let selected = one == range
                Button {
                    picked = nil
                    range = one
                } label: {
                    Text(one.title)
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, Metrics.tight)
                        .frame(maxWidth: .infinity, minHeight: Metrics.minTap)
                        .foregroundStyle(selected ? palette.tabInk : palette.muted)
                        .background(selected ? palette.tabOn.color : .clear, in: RoundedRectangle(cornerRadius: 24))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.steady)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("rank-\(one)")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(Metrics.tight)
        .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, Metrics.edge)
        .padding(.top, Metrics.tight)
    }
}

extension RankRange {
    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .week: "Week"
        case .month: "Month"
        case .all: "All"
        }
    }
}

/// Gives each its own width and shares out what is left, or what is missing.
private struct SharedRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let own = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width ?? own.map(\.width).reduce(0, +) + spacing * CGFloat(subviews.count - 1)
        return CGSize(width: width, height: own.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let own = subviews.map { $0.sizeThatFits(.unspecified).width }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let share = (bounds.width - gaps - own.reduce(0, +)) / CGFloat(max(subviews.count, 1))
        var x = bounds.minX
        for (subview, width) in zip(subviews, own) {
            let width = max(0, width + share)
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

// MARK: - The list

private struct RankList: View {
    let rows: RankRows
    let me: Player
    let range: RankRange
    let words: PlayTimeWords
    @Binding var picked: UUID?

    /// Scrolled down, the first three are rows.
    @State private var listed = false
    @State private var own = OwnRow.inSight
    @State private var legendHeight: CGFloat = 38
    @Namespace private var faces

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type

    /// How far above the bottom of the screen the list ends, as the tab bar does.
    private static let bottom: CGFloat = 22

    private var shown: [PlayTimes.Entry] { listed ? rows.all : rows.belowStage }

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    if rows.all.isEmpty {
                        stage
                        Text("No one yet")
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .foregroundStyle(palette.muted)
                            .padding(.top, 20)
                            .padding(.bottom, 40)
                    } else if listed {
                        // The legend stays above, over this.
                        Color.clear.frame(height: RankStage.travel + legendHeight)
                    } else {
                        stage
                        if let entry = rows.all.first(where: { $0.player.uuid == picked }), isOnStage(entry) {
                            card(entry)
                        }
                        // It explains the bars, of which the stage has none.
                        if !rows.belowStage.isEmpty { legend }
                    }
                    ForEach(shown, id: \.player.uuid) { entry in
                        row(entry)
                    }
                }
                .padding(.horizontal, Metrics.small)
                .padding(.bottom, Self.bottom)
                // Also a short list can be scrolled down, to see all in one scale.
                .frame(
                    minHeight: rows.all.isEmpty ? nil : space.size.height + RankStage.travel, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(WholeSteps())
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                guard !rows.all.isEmpty else { return }
                let now = RankStage.isListed(at: offset, now: listed)
                guard now != listed else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { listed = now }
            }
            .overlay(alignment: .top) {
                if listed {
                    VStack(spacing: 0) {
                        legend.background(palette.pop.color)
                        if own == .above { heldRow }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if own == .below {
                    heldRow
                        .padding(.bottom, Self.bottom)
                        .background(alignment: .bottom) { palette.pop.color.frame(height: Self.bottom + 20) }
                }
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .onChange(of: shown.contains { $0.player.uuid == me.uuid }) { _, there in
            if !there { own = .inSight }
        }
        // As of today, when the day of the server is over.
        .onChange(of: rows.all.isEmpty) { _, empty in
            if empty { listed = false }
        }
    }

    private func isOnStage(_ entry: PlayTimes.Entry) -> Bool {
        (1...3).contains { rows.onStage($0) == entry }
    }

    private func pick(_ entry: PlayTimes.Entry) {
        let id = entry.player.uuid
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { picked = picked == id ? nil : id }
    }

    // MARK: The stage

    private var stage: some View {
        HStack(alignment: .top, spacing: Metrics.tight) {
            ForEach([2, 1, 3], id: \.self) { place in
                column(place)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // From left to right they stand as the second, the first and the third.
                    .accessibilitySortPriority(Double(-place))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Metrics.tight)
        .padding(.top, Metrics.tight)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func column(_ place: Int) -> some View {
        if let entry = rows.onStage(place) {
            let isMe = entry.player.uuid == me.uuid
            let open = picked == entry.player.uuid
            Button {
                pick(entry)
            } label: {
                VStack(spacing: 0) {
                    step(place, entry.player)
                    name(entry.player)
                        .padding(.top, Metrics.small)
                    let time = words.text(entry.counted), folded = PlayTimeWords.folded(time)
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: time).lineLimit(1)
                        Text(verbatim: folded)
                        // Smaller, as Chinese would break inside a word for one more line.
                        Text(verbatim: folded)
                            .lineLimit(folded.contains("\n") ? 2 : 1)
                            .minimumScaleFactor(0.5)
                    }
                    .font(.system(.subheadline, design: .rounded))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                }
                .padding(.top, Metrics.small)
                .padding(.horizontal, 5)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    open ? palette.chrome.color : isMe ? palette.tabOn.color : .clear,
                    in: RoundedRectangle(cornerRadius: 20))
                .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .modifier(Spoken(entry: entry, isMe: isMe, words: words))
        } else {
            step(place, nil)
                .padding(.top, Metrics.small)
                .padding(.horizontal, 5)
                .padding(.bottom, 12)
                .accessibilityHidden(true)
        }
    }

    private func step(_ place: Int, _ player: Player?) -> some View {
        VStack(spacing: 0) {
            if let player {
                AvatarView(player, me: me, size: 56)
                    .matchedGeometryEffect(id: player.uuid, in: faces, properties: .position)
            }
            PlaceDisc(place: place, size: 28, type: 17)
                .frame(maxWidth: .infinity)
                .frame(height: [68, 46, 32][place - 1])
                .background(
                    (place == 1 ? palette.wood : palette.cork).color,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: 10, bottomLeadingRadius: 4, bottomTrailingRadius: 4,
                        topTrailingRadius: 10))
        }
        .frame(height: 128, alignment: .bottom)
    }

    /// The times of one on the stage, under it.
    private func card(_ entry: PlayTimes.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: entry.player.name)
                .font(.system(.body, design: .rounded, weight: .bold))
            parts(of: entry)
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, Metrics.small)
        .padding(.top, 6)
        // Whoever is on the stage already says them.
        .accessibilityHidden(true)
    }

    // MARK: Rows

    private func row(_ entry: PlayTimes.Entry) -> some View {
        let isMe = entry.player.uuid == me.uuid
        let start = listed ? legendHeight : 0, bottom = Self.bottom
        return rowContent(entry)
            .overlay(alignment: .top) {
                if hasLine(entry) { palette.line.color.frame(height: 1) }
            }
            .background {
                if isMe {
                    Color.clear.onGeometryChange(for: OwnRow.self) { proxy in
                        let frame = proxy.frame(in: .scrollView)
                        // Asked for here, as the sheet can be pulled higher.
                        let height = proxy.bounds(of: .scrollView)?.height ?? .infinity
                        return OwnRow.place(
                            top: frame.minY, bottom: frame.maxY, from: start, to: height - bottom)
                    } action: {
                        own = $0
                    }
                }
            }
    }

    /// Between two rows, but not beside the colored one.
    private func hasLine(_ entry: PlayTimes.Entry) -> Bool {
        guard let index = shown.firstIndex(of: entry), index > 0 else { return false }
        return entry.player.uuid != me.uuid && shown[index - 1].player.uuid != me.uuid
    }

    /// A second copy of the own row, at the edge of the list.
    @ViewBuilder private var heldRow: some View {
        if let entry = shown.first(where: { $0.player.uuid == me.uuid }) {
            rowContent(entry, held: true)
                .padding(Metrics.tight)
                .background(palette.pop.color, in: RoundedRectangle(cornerRadius: 24))
                .padding(.horizontal, Metrics.small - Metrics.tight)
                .padding(.vertical, -Metrics.tight)
                .accessibilityHidden(true)
        }
    }

    private func rowContent(_ entry: PlayTimes.Entry, held: Bool = false) -> some View {
        let isMe = entry.player.uuid == me.uuid
        let open = picked == entry.player.uuid
        let large = type.isAccessibilitySize
        return VStack(spacing: 0) {
            Button {
                pick(entry)
            } label: {
                HStack(spacing: 10) {
                    Text(verbatim: "\(entry.rank)")
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(isMe ? palette.tabInk : palette.muted)
                        .fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .frame(minWidth: 26)
                    face(entry.player, held: held)
                    VStack(alignment: .leading, spacing: 5) {
                        if large {
                            VStack(alignment: .leading, spacing: 2) {
                                name(entry.player)
                                time(entry)
                            }
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: Metrics.small) {
                                name(entry.player).frame(maxWidth: .infinity, alignment: .leading)
                                time(entry).fixedSize()
                            }
                        }
                        bar(entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    IconView(.chevron, size: 18, weight: 2.6)
                        .foregroundStyle(palette.muted)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.vertical, 9)
                .padding(.horizontal, Metrics.small)
                .frame(minHeight: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .modifier(Spoken(entry: entry, isMe: isMe, words: words))
            if open {
                parts(of: entry)
                    .padding(.leading, large ? 36 : 94)
                    .padding(.trailing, 36)
                    .padding(.bottom, 12)
                    // The row already says them.
                    .accessibilityHidden(true)
            }
        }
        .background(isMe ? palette.tabOn.color : .clear, in: RoundedRectangle(cornerRadius: 20))
    }

    /// Those from the stage come down to their rows, except to the copy of one.
    @ViewBuilder private func face(_ player: Player, held: Bool) -> some View {
        if held {
            AvatarView(player, me: me, size: 40)
        } else {
            AvatarView(player, me: me, size: 40)
                .matchedGeometryEffect(id: player.uuid, in: faces, properties: .position)
        }
    }

    private func name(_ player: Player) -> some View {
        HStack(spacing: Metrics.tight) {
            Text(verbatim: player.name)
                .font(.system(.body, design: .rounded, weight: .bold))
                .lineLimit(1)
                .truncationMode(.tail)
            if player.uuid == me.uuid {
                Text("You")
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .foregroundStyle(palette.accentInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.accent.color, in: RoundedRectangle(cornerRadius: 10))
                    .fixedSize()
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
        }
    }

    private func time(_ entry: PlayTimes.Entry) -> some View {
        Text(verbatim: words.text(entry.counted))
            .font(.system(.subheadline, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private func bar(_ entry: PlayTimes.Entry) -> some View {
        GeometryReader { track in
            let bar = RankBar(entry, longest: rows.longest, track: track.size.width)
            HStack(spacing: RankBar.gap) {
                if bar.played > 0 { PartMark(.played).frame(width: bar.played) }
                if bar.before > 0 { PartMark(.before).frame(width: bar.before) }
                if bar.afk > 0 { PartMark(.afk).frame(width: bar.afk) }
            }
        }
        .frame(height: 12)
    }

    // MARK: What the colors are

    private var legend: some View {
        WrapLayout(placement: .centered, spacing: 18, lineSpacing: Metrics.tight) {
            ForEach(RankPart.of(range), id: \.self) { part in
                HStack(spacing: 7) {
                    PartMark(part).frame(width: 20)
                    Text(part.title)
                }
            }
        }
        .font(.system(.subheadline, design: .rounded))
        .padding(.top, 12)
        .padding(.bottom, Metrics.small)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { legendHeight = $0 }
        .accessibilityHidden(true)
    }

    private func parts(of entry: PlayTimes.Entry) -> some View {
        VStack(spacing: 2) {
            ForEach(RankPart.of(range), id: \.self) { part in
                HStack(spacing: 10) {
                    PartMark(part).frame(width: 20)
                    Text(part.title).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: words.text(part.seconds(of: entry)))
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .layoutPriority(1)
                }
                .font(.system(.subheadline, design: .rounded))
                .frame(minHeight: 28)
            }
        }
    }
}

/// Never rests between the stage and the rows.
private struct WholeSteps: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.y = RankStage.rest(at: target.rect.minY)
    }
}

/// What VoiceOver says of one player, the times of the colors too.
private struct Spoken: ViewModifier {
    let entry: PlayTimes.Entry
    let isMe: Bool
    let words: PlayTimeWords

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(Text(verbatim: entry.player.name))
            .accessibilityValue(Text(verbatim: value))
    }

    private var value: String {
        var said = [String(localized: "Place \(entry.rank)")]
        if isMe { said.append(String(localized: "You")) }
        // Without a time from before, the whole is the time of playing.
        if entry.before != nil { said.append(words.text(entry.counted)) }
        said.append(String(localized: "Playing") + " " + words.text(entry.active))
        if let before = entry.before { said.append(String(localized: "Earlier") + " " + words.text(before)) }
        said.append(String(localized: "AFK") + " " + words.text(entry.afk))
        return said.joined(separator: ", ")
    }
}

// MARK: - Parts of a time

private enum RankPart {
    case played, before, afk

    /// Only the range from the start has a time from before the server counted.
    static func of(_ range: RankRange) -> [RankPart] {
        range == .all ? [.played, .before, .afk] : [.played, .afk]
    }

    var title: LocalizedStringKey {
        switch self {
        case .played: "Playing"
        case .before: "Earlier"
        case .afk: "AFK"
        }
    }

    func seconds(of entry: PlayTimes.Entry) -> Int {
        switch self {
        case .played: entry.active
        case .before: entry.before ?? 0
        case .afk: entry.afk
        }
    }
}

/// A piece of a bar, as wide as it is told. The three differ in shape too, not only in color.
private struct PartMark: View {
    let part: RankPart

    @Environment(\.palette) private var palette

    init(_ part: RankPart) { self.part = part }

    var body: some View {
        switch part {
        case .played:
            RoundedRectangle(cornerRadius: 4).fill(palette.played.color).frame(height: 12)
        case .before:
            Stripes().fill(palette.before.color)
                .background(palette.before2.color)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .frame(height: 12)
        case .afk:
            RoundedRectangle(cornerRadius: 3).fill(palette.away.color).frame(height: 5)
        }
    }
}

/// Stripes at 45 degrees, 3 wide and 3 apart.
private struct Stripes: Shape {
    func path(in rect: CGRect) -> Path {
        let wide = 3 * CGFloat(2).squareRoot()
        var path = Path()
        for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: wide * 2) {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            path.addLine(to: CGPoint(x: x + rect.height + wide, y: rect.minY))
            path.addLine(to: CGPoint(x: x + wide, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
#endif
