#if canImport(SwiftUI)
import SwiftUI
import WaypostKit

/// Every chapter in the groups and the order of the game.
struct QuestChapters: View {
    let model: QuestModel
    @Binding var nav: QuestNav

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chapters")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Metrics.small)
                CircleButton(icon: .close, title: Text("Close"), diameter: 44, iconSize: 20, weight: 2.6) {
                    nav.sheet = nil
                }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.top, Metrics.section)
            .padding(.bottom, Metrics.small)
            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy, so that the chapter to begin at is where it is said to be.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.chapters) { group in
                            if let named = group.group {
                                QuestName(named.title, ink: palette.muted)
                                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                                    .padding(.horizontal, Metrics.small)
                                    .padding(.top, Metrics.edge)
                                    .padding(.bottom, Metrics.tight)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.chapters) { row($0) }
                        }
                    }
                    .padding(.horizontal, Metrics.small)
                    .padding(.bottom, 40)
                }
                .onAppear {
                    // The one on the map, or else the one looked at last.
                    if let begin = nav.chapter ?? model.place?.chapter { proxy.scrollTo(begin, anchor: .center) }
                }
            }
        }
        .foregroundStyle(palette.ink)
        .questSheet()
    }

    private func row(_ row: QuestChapterRow) -> some View {
        let isCurrent = row.id == nav.chapter
        return Button {
            nav.show(row.id)
        } label: {
            HStack(spacing: 12) {
                QuestRing(done: row.done, total: row.total)
                QuestName(row.chapter.title, ink: isCurrent ? palette.tabInk : nil)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: "\(row.done)/\(row.total)")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(palette.muted)
                    .fixedSize()
            }
            .font(.system(.body, design: .rounded, weight: .bold))
            .padding(Metrics.small)
            .frame(minHeight: 56)
            .background(
                isCurrent ? palette.tabOn.color : .clear,
                in: RoundedRectangle(cornerRadius: Metrics.menuRow, style: .circular))
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("chapter-\(row.id)")
        .id(row.id)
    }
}

/// How much of a chapter is done.
struct QuestRing: View {
    let done, total: Int

    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if total > 0 && done >= total {
                Circle().fill(palette.quest.color).padding(1.5)
                IconView(.check, size: 20, weight: 3.4).foregroundStyle(palette.questInk)
            } else {
                Circle().stroke(palette.switchOff.color, lineWidth: 5).padding(4)
                if done > 0 {
                    Circle()
                        .trim(from: 0, to: Double(done) / Double(max(1, total)))
                        .stroke((palette.dark ? palette.live : palette.quest).color, lineWidth: 5)
                        .rotationEffect(.degrees(-90))
                        .padding(4)
                }
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The sheets over the quests, which leave the title behind them in sight.
    func questSheet() -> some View {
        modifier(QuestSheetLook())
    }
}

private struct QuestSheetLook: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .presentationDetents([.fraction(0.94)])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.pop.color)
            .presentationCornerRadius(Metrics.sheet)
            .fontDesign(.rounded)
    }
}
#endif
