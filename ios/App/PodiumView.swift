#if canImport(SwiftUI)
import MainfoKit
import SwiftUI

/// What stands in the room on the left once a server says who has played the longest.
struct Podium {
    /// The first three of the last 30 days, as many as there are.
    let people: RankRows
    let me: Player
    let open: () -> Void
}

/// The number of a place, in gold, silver or bronze.
struct PlaceDisc: View {
    let place: Int
    let size: CGFloat
    let type: CGFloat

    @Environment(\.palette) private var palette

    var body: some View {
        Text(verbatim: "\(place)")
            .font(.system(size: type, weight: .bold, design: .rounded))
            .foregroundStyle(colors.ink)
            .frame(width: size, height: size)
            .background(colors.metal.color, in: Circle())
    }

    private var colors: (metal: Paint, ink: Paint) {
        switch place {
        case 1: (palette.gold, palette.goldInk)
        case 2: (palette.silver, palette.silverInk)
        default: (palette.bronze, palette.bronzeInk)
        }
    }
}

/// The podium and its calendar, one button of 358 by 340 at 16, 372 of the room.
struct PodiumView: View {
    static let frame = CGRect(x: 16, y: 372, width: 358, height: 340)

    let podium: Podium

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: podium.open) {
            ZStack(alignment: .topLeading) {
                Layers(layers: [
                    fill(rect(35, 564, 104, 104, r: 12), \.cork),
                    fill(rect(143, 528, 104, 140, r: 12), \.wood),
                    fill(rect(251, 592, 104, 76, r: 12), \.cork),
                    fill(rect(22, 652, 346, 52, r: 14), \.wood2),
                    stroke(Path(svg: "M311 366v14"), \.pole, 3),
                ])
                .offset(x: -Self.frame.minX, y: -Self.frame.minY)
                spot(1, x: 195, top: 456)
                spot(2, x: 87, top: 492)
                spot(3, x: 303, top: 520)
                calendar.offset(x: 253, y: 8)
                PillLabel(.podium, Text("Leaderboard"))
                    .frame(width: Self.frame.width, height: 52)
                    .offset(y: 280)
            }
            .frame(width: Self.frame.width, height: Self.frame.height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityLabel("Leaderboard")
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier("podium")
    }

    private var value: String {
        let people = (1...3).compactMap { place in
            podium.people.onStage(place).map { "\(place) \($0.player.name)" }
        }
        let said = people.isEmpty ? [String(localized: "No one yet")] : people
        return ([String(localized: "Last 30 days")] + said).joined(separator: ", ")
    }

    /// A step with its number, and who stands on it. In the coordinates of the room.
    private func spot(_ place: Int, x: CGFloat, top: CGFloat) -> some View {
        VStack(spacing: 9) {
            Group {
                if let player = podium.people.onStage(place)?.player {
                    AvatarView(player, me: podium.me, size: 72)
                } else {
                    Color.clear
                }
            }
            .frame(width: 72, height: 72)
            PlaceDisc(place: place, size: 42, type: 23.5)
        }
        .offset(x: x - 36 - Self.frame.minX, y: top - Self.frame.minY)
    }

    private var calendar: some View {
        VStack(spacing: 0) {
            palette.badge.color.frame(height: 16)
            VStack(spacing: 0) {
                Text(verbatim: "30").font(.system(size: 34, weight: .bold, design: .rounded))
                Text("days")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    // The line of the number has room to spare below it.
                    .padding(.top, -6)
            }
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(palette.pinInk)
        .frame(width: 84, height: 88)
        .background(palette.pinBg.color)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
#endif
