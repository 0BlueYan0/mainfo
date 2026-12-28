#if canImport(SwiftUI)
import SwiftUI
import WaypostKit

/// What one quest says: what is missing, what to do, the rewards and the text, in the order of the
/// game. Nothing in it changes the game.
struct QuestSheet: View {
    let model: QuestModel
    let camera: QuestMapCamera
    @Binding var nav: QuestNav

    @Environment(\.palette) private var palette

    private static let title = Font.system(.body, design: .rounded, weight: .bold)
    private static let small = Font.system(.subheadline, design: .rounded, weight: .bold)

    var body: some View {
        Group {
            if let (quest, chapter) = nav.reading.flatMap({ model.quest($0) }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        head(quest)
                        chips(quest, chapter)
                        missing(quest)
                        content(quest, chapter)
                    }
                    .padding(.horizontal, Metrics.edge)
                    .padding(.top, 20)
                    .padding(.bottom, 40)
                }
                // Another quest starts at its top.
                .id(quest.id)
            } else {
                Color.clear
            }
        }
        .foregroundStyle(palette.ink)
        .questSheet()
    }

    private func head(_ quest: Quest) -> some View {
        HStack(alignment: .top, spacing: 12) {
            QuestIcon(quest: quest, model: model, size: 60)
            QuestName(quest.title)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            CircleButton(icon: .close, title: Text("Close"), diameter: 44, iconSize: 20, weight: 2.6) {
                nav.sheet = nil
            }
        }
    }

    // MARK: Labels

    private func chips(_ quest: Quest, _ chapter: QuestChapter) -> some View {
        let mark = model.mark(of: quest.id)
        let look = mark.chip(palette)
        var detail: QuestDetail?
        if case .content(let known) = model.details(of: quest.id) { detail = known }
        return WrapLayout(placement: .leading, spacing: Metrics.small, lineSpacing: Metrics.small) {
            chip(mark.icon, Text(mark.title), fill: look.fill, ink: look.ink)
            if detail?.repeats == true {
                chip(.retry, Text("Repeatable"), fill: palette.chrome, ink: palette.ink)
            }
            if detail?.isOptional == true {
                chip(.maybe, Text("Optional"), fill: palette.chrome, ink: palette.ink)
            }
            Button {
                nav.locate(quest.id, in: chapter.id)
                camera.go(to: quest.id, in: chapter.id)
            } label: {
                chip(.spot, QuestName.text(chapter.title), fill: palette.tabOn, ink: palette.tabInk, leads: true)
                    // Taller to the finger than to the eye.
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .padding(.vertical, -6)
            }
            .buttonStyle(.steady)
            .accessibilityLabel("Show in the chapter")
            .accessibilityValue(QuestName.text(chapter.title))
        }
        .padding(.top, 12)
    }

    private func chip(_ icon: Icon, _ text: Text, fill: Paint, ink: Paint, leads: Bool = false) -> some View {
        HStack(spacing: 6) {
            IconView(icon, size: 18, weight: 2.5)
            text
            if leads { IconView(.next, size: 16, weight: 2.8) }
        }
        .font(Self.small)
        .padding(.leading, 10)
        .padding(.trailing, leads ? 8 : 12)
        .padding(.vertical, Metrics.tight)
        .frame(minHeight: 32)
        .foregroundStyle(ink)
        .background(fill.color, in: RoundedRectangle(cornerRadius: 16, style: .circular))
        .accessibilityElement(children: .combine)
    }

    // MARK: Parts

    private var line: some View {
        Rectangle().fill(palette.line.color).frame(height: 1)
    }

    private func heading(_ text: Text) -> some View {
        text.font(Self.title)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, Metrics.section)
            .padding(.bottom, Metrics.tight)
    }

    @ViewBuilder private func missing(_ quest: Quest) -> some View {
        let missing = model.mark(of: quest.id) == .locked ? model.missing(for: quest.id) : []
        if !missing.isEmpty {
            heading(Text("Still missing"))
            ForEach(missing, id: \.id) { need in
                line
                Button {
                    guard let chapter = model.quest(need.id)?.chapter.id else { return }
                    nav.follow(need.id, in: chapter)
                    if nav.chapter != nil { camera.go(to: need.id, in: chapter) }
                } label: {
                    HStack(spacing: 12) {
                        QuestIcon(quest: need, model: model, size: 44)
                        QuestName(need.title)
                            .font(Self.title)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        IconView(.next, size: 20, weight: 2.6).foregroundStyle(palette.muted)
                    }
                    .padding(.vertical, Metrics.small)
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.steady)
                .accessibilityHint("Open quest")
                .accessibilityIdentifier("quest-need")
            }
        }
    }

    @ViewBuilder private func content(_ quest: Quest, _ chapter: QuestChapter) -> some View {
        switch model.details(of: quest.id) {
        case .loading:
            Spinner(size: 26)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
                .accessibilityElement()
                .accessibilityHidden(false)
                .accessibilityLabel("Loading quests")
        case .offline:
            panel(.offline, Text("Cannot reach the server")) {
                Button {
                    Task { await model.openChapter(chapter.id) }
                } label: {
                    HStack(spacing: Metrics.small) {
                        IconView(.retry, size: 20, weight: 2.4)
                        Text("Retry")
                    }
                    .font(Self.small)
                    .padding(.horizontal, Metrics.edge)
                    .frame(minHeight: Metrics.minTap)
                    .background(palette.pop.color, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.steady)
            }
        case .content(let detail):
            if detail.hidden == .all {
                secret(Text("Shown once the quests before it are done"))
            } else {
                tasks(detail, of: quest)
                rewards(detail, of: quest)
                if detail.hidden == .text {
                    // Also when nothing before it is missing.
                    secret(Text("Shown once this quest is done"))
                } else {
                    text(detail)
                }
            }
        }
    }

    private func secret(_ until: Text) -> some View {
        panel(.eyeOff, until) { EmptyView() }
    }

    private func panel(_ icon: Icon, _ text: Text, @ViewBuilder button: () -> some View) -> some View {
        VStack(spacing: Metrics.edge) {
            IconView(icon, size: 44, weight: 1.9)
            text.font(Self.title).multilineTextAlignment(.center)
            button()
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: Metrics.bubble, style: .circular))
        .padding(.top, Metrics.section)
    }

    // MARK: To do

    @ViewBuilder private func tasks(_ detail: QuestDetail, of quest: Quest) -> some View {
        if !detail.tasks.isEmpty {
            let mark = model.mark(of: quest.id)
            let isDone = mark == .done(unclaimed: true) || mark == .done(unclaimed: false)
            let counts = QuestCount.of(
                detail.tasks, progress: model.progress(of: quest.id)?.tasks, isDone: isDone)
            heading(Text("To do"))
            ForEach(Array(zip(detail.tasks, counts).enumerated()), id: \.offset) { _, pair in
                line
                task(pair.0, pair.1)
            }
        }
    }

    private func task(_ task: QuestTask, _ count: QuestCount) -> some View {
        HStack(spacing: 12) {
            tile(task.icon, else: task.type.icon, ink: task.type == .other ? palette.muted : palette.ink)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Group {
                        if task.type == .check && !QuestName.isNamed(task.title) {
                            Text("Check it off")
                        } else {
                            QuestName(task.title)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: "\(count.have)/\(count.most)")
                        .monospacedDigit()
                        .foregroundStyle(count.isMet ? palette.live : palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        // Smaller only for a number that is too wide, not to save height.
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
                .font(Self.title)
                if count.most > 1 {
                    Capsule()
                        .fill(palette.line.color)
                        .frame(height: 6)
                        .overlay {
                            GeometryReader { space in
                                Capsule()
                                    .fill((count.isMet ? palette.live : palette.ach).color)
                                    .frame(width: space.size.width * count.part)
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, Metrics.small)
        .frame(minHeight: 60)
        .accessibilityElement(children: .combine)
    }

    /// The picture of a thing, or an icon for what has none.
    private func tile(_ name: String?, else icon: Icon, ink: Paint) -> some View {
        Group {
            if let name, let picture = model.icon(name) {
                Image(decorative: picture, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 28, height: 28)
            } else {
                IconView(icon, size: 24, weight: 2.1).foregroundStyle(ink)
            }
        }
        .frame(width: 40, height: 40)
        .background(
            (palette.dark ? palette.switchOff : palette.chrome).color,
            in: RoundedRectangle(cornerRadius: 12, style: .circular)
        )
        .accessibilityHidden(true)
        // They came with the chapter, but the memory only holds so many.
        .task(id: name) {
            if let name { model.needIcons([name]) }
        }
    }

    // MARK: Rewards

    @ViewBuilder private func rewards(_ detail: QuestDetail, of quest: Quest) -> some View {
        if !detail.rewards.isEmpty {
            let mark = model.mark(of: quest.id)
            let isClaimed = mark == .done(unclaimed: false)
            WrapLayout(placement: .lastTrailing, spacing: 12) {
                heading(Text("Rewards"))
                HStack(spacing: 6) {
                    IconView(isClaimed ? .check : .gift, size: 18, weight: 2.5)
                    isClaimed ? Text("Claimed") : Text("Not claimed")
                }
                .font(Self.small)
                .foregroundStyle(
                    isClaimed || mark == .done(unclaimed: true) ? mark.text(palette) : palette.muted)
                .accessibilityElement(children: .combine)
                // On the line of the heading, which has more above it than below.
                .padding(.top, Metrics.section)
                .padding(.bottom, Metrics.tight)
            }
            ForEach(Array(detail.rewards.enumerated()), id: \.offset) { _, reward in
                line
                HStack(spacing: 12) {
                    tile(reward.icon, else: reward.type.icon, ink: palette.ink)
                    name(reward).frame(maxWidth: .infinity, alignment: .leading)
                    if let count = reward.count {
                        Text(verbatim: "\(count)").monospacedDigit().fixedSize()
                    }
                }
                .font(Self.title)
                .padding(.vertical, Metrics.small)
                .frame(minHeight: 56)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func name(_ reward: QuestReward) -> some View {
        if QuestName.isNamed(reward.title) {
            QuestName(reward.title)
        } else {
            switch reward.type {
            case .xp: Text("XP")
            case .levels: Text("Levels")
            case .random: Text("Random reward")
            case .choice: Text("Reward of your choice")
            case .item, .other: QuestName(nil)
            }
        }
    }

    // MARK: Text

    @ViewBuilder private func text(_ detail: QuestDetail) -> some View {
        if !detail.text.isEmpty {
            heading(Text("Description"))
            line
            // As far apart as in the design, where the space between lines is also around them.
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(detail.text.enumerated()), id: \.offset) { _, paragraph in
                    switch paragraph {
                    case .divider: line
                    case .runs(let runs):
                        Text(Self.styled(runs, palette)).lineSpacing(6)
                    }
                }
            }
            .padding(.top, 15)
        }
    }

    static func styled(_ runs: [QuestRun], _ palette: Palette) -> AttributedString {
        var all = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            // What the game colors stands out by its weight too, for those who do not see the color.
            let font = Font.system(
                .body, design: .rounded, weight: run.isBold || run.color != nil ? .bold : .regular)
            part.font = run.isItalic ? font.italic() : font
            part.foregroundColor = (run.color.map(palette.gameText) ?? palette.ink).color
            all += part
        }
        return all
    }
}

extension QuestTask.Kind {
    /// For a task without a picture.
    var icon: Icon {
        switch self {
        case .item: .box
        case .kill: .death
        case .go: .spot
        case .goal: .star
        case .check: .tick
        case .other: .ask
        }
    }
}

extension QuestReward.Kind {
    var icon: Icon {
        switch self {
        case .item: .box
        case .xp, .levels: .star
        case .random, .choice: .gift
        case .other: .ask
        }
    }
}
#endif
