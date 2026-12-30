import CoreText
import MainfoKit
import SwiftUI
import UIKit
import WidgetKit

// Compiled into the app too, for the tests. What a widget is told by the system comes in from
// outside, as a test cannot set most of it.

/// What the system leaves of a widget.
enum WidgetLook: Sendable {
    /// All of it.
    case full
    /// Everything but the background: a phone that charges on its side by day.
    case bare
    /// No background, and of every color only how opaque it is: the tinted and the clear Home
    /// Screen, and a phone that charges at night.
    case mono

    init(_ mode: WidgetRenderingMode, background: Bool) {
        self = mode != .fullColor ? .mono : background ? .full : .bare
    }
}

/// The whole widget but its background. It is drawn 158 high, as in the design, and scaled to what
/// the phone gives it.
struct WidgetView: View {
    static let height: CGFloat = 158

    let picture: WidgetPicture
    let faces: [UUID: HeadImage]
    /// The medium one, which has the events beside the room.
    let wide: Bool
    let look: WidgetLook

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        let words = WidgetWords(language: picture.language)
        let hidden = redaction.contains(.privacy)
        GeometryReader { space in
            let scale = max(space.size.height, 1) / Self.height
            // SwiftUI may ask with no room at all, and nothing below can be less than 0 wide.
            let width = max(space.size.width / scale, wide ? 226 : 1)
            let style = WidgetStyle(
                look: look, dark: scheme == .dark, lightsOut: picture.lightsOut, typeSize: typeSize,
                scale: scale, words: words, hidden: hidden || redaction.contains(.placeholder))
            Group {
                switch picture.scene {
                case .door(let door): WidgetGate(door: door, wide: wide, width: width, style: style)
                case .room(let room):
                    WidgetRoom(room: room, faces: faces, wide: wide, width: width, style: style)
                }
            }
            .frame(width: width, height: Self.height, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: words.spoken(picture, wide: wide, hidden: hidden)))
    }
}

/// The wall and the floor. The system wants them apart from the rest, to take them away.
struct WidgetBackdrop: View {
    let picture: WidgetPicture
    let wide: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette.current(scheme, lightsOut: picture.lightsOut)
        GeometryReader { space in
            let scale = space.size.height / WidgetView.height
            ZStack(alignment: .bottomLeading) {
                // Behind the events, where the lights stay on.
                Palette.current(scheme, lightsOut: false).ground.color
                ZStack(alignment: .bottom) {
                    palette.wall.color
                    palette.wall2.color.frame(height: 37 * scale)
                    palette.floor.color.frame(height: 32 * scale)
                }
                .frame(width: wide && picture.isRoom ? space.size.height : nil)
            }
        }
        .accessibilityHidden(true)
    }
}

extension WidgetPicture {
    fileprivate var isRoom: Bool {
        if case .room = scene { true } else { false }
    }

    fileprivate var lightsOut: Bool {
        if case .room(let room) = scene { room.offline } else { false }
    }
}

// MARK: - Colors and letters

private struct WidgetStyle {
    let look: WidgetLook
    let words: WidgetWords
    /// Names are not to be seen now.
    let hidden: Bool
    let lightsOut: Bool
    /// Of the room.
    let palette: Palette
    /// Of what is beside it, where the lights stay on.
    let outside: Palette
    /// How much larger than in the design the text is. There is room for a fifth.
    let type: CGFloat
    /// No letter is smaller than 11 points on the phone.
    let least: CGFloat

    init(
        look: WidgetLook, dark: Bool, lightsOut: Bool, typeSize: DynamicTypeSize, scale: CGFloat,
        words: WidgetWords, hidden: Bool
    ) {
        self.look = look
        self.words = words
        self.hidden = hidden
        self.lightsOut = lightsOut
        // Without the wall it is on black, or on glass that is made for white.
        palette = .value(dark: dark || look != .full, lightsOut: lightsOut)
        outside = .value(dark: dark || look != .full, lightsOut: false)
        type = typeSize >= .xxLarge ? 1.2 : typeSize == .xLarge ? 1.1 : 1
        least = 11 / scale
    }

    var ink: Color { look == .full ? palette.ink.color : .white }
    var outsideInk: Color { look == .full ? outside.ink.color : .white }

    var time: Color {
        switch look {
        case .full: outside.muted.color
        case .bare: Paint(0xC6CADB).color
        case .mono: .white.opacity(0.8)
        }
    }

    /// Of when the server last answered, in the room.
    var updated: Color {
        switch look {
        case .full: lightsOut ? Paint(0xD9DCEE).color : palette.muted.color
        case .bare: Paint(0xC6CADB).color
        case .mono: .white
        }
    }

    /// Of the name of the server and of the seat with a number.
    var label: Color {
        switch look {
        case .full: palette.pinBg.color
        case .bare: Paint(lightsOut ? 0xAEAEB4 : 0xF1F2FA).color
        case .mono: .clear
        }
    }

    var labelInk: Color { look == .mono ? .white : palette.pinInk.color }

    /// What is left of the light on people, in color. `nil` for all of it.
    var light: (Double, Double, Double)? {
        guard lightsOut else { return nil }
        return switch look {
        case .full: palette.light
        case .bare: (0.72, 0.72, 0.72)
        case .mono: nil
        }
    }

    func size(_ size: CGFloat) -> CGFloat { max(size * type, least) }

    func font(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: self.size(size), weight: weight, design: .rounded)
    }

    /// Down to the smallest letters.
    func shrink(_ size: CGFloat) -> CGFloat { least / self.size(size) }

    func words(of line: WidgetLine, small: Bool, width: CGFloat) -> (text: String, lines: Int) {
        line.fitted(small: small, width: width, least: shrink(15)) { Lettering.width($0, size(15)) }
    }
}

/// What `Text` does not tell or do, in the font it has here.
enum Lettering {
    static func font(_ size: CGFloat) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: .bold)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
    }

    static func width(_ text: String, _ size: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font(size)]).width
    }

    /// The outlines around their middle, to cut them out of something. Empty if there are none, as
    /// for an emoji.
    static func outline(_ text: String, _ size: CGFloat) -> Path {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font(size)]))
        let all = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            // Another font than asked for if that has no such letter.
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &places)
            for (glyph, place) in zip(glyphs, places) {
                guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                all.addPath(path, transform: CGAffineTransform(translationX: place.x, y: place.y))
            }
        }
        guard !all.isEmpty else { return Path() }
        let box = all.boundingBoxOfPath
        // Core Text counts upwards.
        return Path(all).applying(
            CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: -box.midX, y: -box.midY))
    }
}

/// White that lets `opacity` of itself through, for where only that is left of a color.
private func white(_ path: Path, _ opacity: Double = 1) -> Layer {
    Layer(path: path, fill: .fixed(Paint(0xFFFFFF, alpha: opacity)))
}

private func paint(_ path: Path, _ rgb: UInt32) -> Layer {
    Layer(path: path, fill: .fixed(Paint(rgb)))
}

// MARK: - The door

/// What a widget shows without a server to ask.
private struct WidgetGate: View {
    let door: WidgetDoor
    let wide: Bool
    let width: CGFloat
    let style: WidgetStyle

    var body: some View {
        if wide {
            ZStack(alignment: .topLeading) {
                art(100).offset(x: 40, y: 46)
                title(22, lines: 2)
                    .frame(width: width - 150, height: 121, alignment: .leading)
                    .offset(x: 136)
            }
        } else {
            // In one line, or smaller in two.
            ViewThatFits(in: .horizontal) {
                small(title(17, lines: 1), top: 14, door: 100)
                small(title(15, lines: 2), top: 8, door: style.type > 1 ? 90 : 100)
            }
            .frame(width: width, height: WidgetView.height)
        }
    }

    private func small(_ title: some View, top: CGFloat, door: CGFloat) -> some View {
        VStack(spacing: 0) {
            title.multilineTextAlignment(.center)
            Spacer(minLength: 0)
            art(door)
        }
        .padding(EdgeInsets(top: top, leading: 12, bottom: 12, trailing: 12))
    }

    private func title(_ size: CGFloat, lines: Int) -> some View {
        Text(verbatim: lines == 1 ? style.words[door.words] : style.words.lines(of: door))
            .font(style.font(size))
            .foregroundStyle(style.ink)
            .lineLimit(lines)
            .minimumScaleFactor(lines == 1 ? 1 : style.shrink(size))
    }

    private func art(_ height: CGFloat) -> some View {
        Group {
            if style.look == .mono {
                Art(box: CGSize(width: 210, height: 330), layers: cutOut)
            } else {
                DoorArt(sign: sign).environment(\.palette, style.palette)
            }
        }
        .frame(width: height * 210 / 330, height: height)
    }

    private var sign: DoorArt.Sign { door == .blocked ? .blocked : .key }

    /// The door in one color, with gaps where the colors would meet.
    private var cutOut: [Layer] {
        let frame = Path(
            svg: "M12 330V28a22 22 0 0 1 22-22h142a22 22 0 0 1 22 22v302h-14V32a12 12 0 0 0-12-12H38a12 12 0 0 0-12 12v298z")
        let panel = rect(34, 28, 142, 302, r: 6)
            .subtracting(rect(42, 64, 126, 100, r: 22))
            .subtracting(rect(46, 196, 118, 108, r: 10))
            .subtracting(circle(164, 178, 16))
        var plate = rect(50, 72, 110, 84, r: 16)
        switch sign {
        case .key:
            let place = CGAffineTransform(translationX: 72, y: 81).scaledBy(x: 2.75, y: 2.75)
            plate = plate.subtracting(
                Path(svg: Icon.key.path).applying(place)
                    .strokedPath(StrokeStyle(lineWidth: 2.9 * 2.75, lineCap: .round, lineJoin: .round)))
        case .blocked:
            plate = plate.subtracting(circle(105, 114, 28))
            plate.addPath(
                Path(svg: "M91 114h28").strokedPath(StrokeStyle(lineWidth: 9, lineCap: .round)))
        }
        return [white(frame, 0.7), white(panel, 0.34), white(circle(164, 178, 10)), white(plate)]
    }
}

// MARK: - The room

/// The sofa with whoever is online, and what happened: above it, or beside it if there is room.
private struct WidgetRoom: View {
    let room: WidgetPicture.Room
    let faces: [UUID: HeadImage]
    let wide: Bool
    let width: CGFloat
    let style: WidgetStyle

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if wide {
                    state.frame(width: 132, height: 32).offset(x: 14, y: 12)
                    news.frame(width: width - 188, height: WidgetView.height, alignment: .leading)
                        .offset(x: 174)
                } else {
                    latest.frame(width: 132, height: 52, alignment: .leading).offset(x: 14, y: 4)
                }
            }
            HStack(spacing: 5) {
                // By their place, as two of them could have the same name.
                ForEach(room.seats, id: \.uuid) { player in
                    WidgetSeat(
                        player: player, isMe: player.uuid == room.me?.uuid, face: faces[player.uuid],
                        style: style)
                }
                if room.more > 0 { more }
            }
            .offset(x: 14, y: 56)
            WidgetSofa(name: room.name, style: style)
        }
    }

    // MARK: Above the sofa

    /// How many are online, or that nobody can tell.
    private var state: some View {
        // Large letters leave hardly any room beside "Offline", so the time gives way first.
        ViewThatFits(in: .horizontal) {
            state(time: style.type)
            state(time: min(style.type, 1.1))
            state(time: 1)
        }
        .foregroundStyle(style.ink)
    }

    private func state(time type: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                if room.offline {
                    IconView(.offline, size: 22, weight: 2.4)
                    stateText(style.words[.offline])
                } else if let online = room.online {
                    IconView(.people, size: 23, weight: 2.2)
                    stateText(String(online))
                }
            }
            Spacer(minLength: 4)
            if let updated = room.updated { UpdatedLabel(time: updated, type: type, style: style) }
        }
    }

    private func stateText(_ text: String) -> some View {
        Text(verbatim: text).font(style.font(17)).lineLimit(1).minimumScaleFactor(style.shrink(17))
    }

    @ViewBuilder private var latest: some View {
        HStack(spacing: 7) {
            if room.offline {
                IconView(.offline, size: 26, weight: 2.4)
                latestText(style.words[.offline])
            } else if let event = room.events?.first {
                WidgetDisc(icon: event.type.icon, colors: style.outside.eventColors(event.type), look: style.look)
                let (text, lines) = style.words(of: event, small: true, width: 95)
                // With the time of the last answer there is room for one.
                (room.updated == nil ? latestText(text, lines: lines) : latestText(event.short))
                    .privacySensitive()
            } else if room.events != nil {
                nothing
                latestText(style.words[.nothing], lines: room.updated == nil ? 2 : 1)
            } else if let updated = room.updated {
                UpdatedLabel(time: updated, type: style.type, style: style)
            }
        }
        .foregroundStyle(style.ink)
    }

    private func latestText(_ text: String, lines: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: text)
                .font(style.font(15))
                .lineLimit(lines)
                .minimumScaleFactor(style.shrink(15))
            if let updated = room.updated { UpdatedLabel(time: updated, type: style.type, style: style) }
        }
    }

    // MARK: Beside the sofa

    @ViewBuilder private var news: some View {
        Group {
            if let events = room.events {
                if let latest = events.first {
                    // The latest is the last one, as on the feed.
                    ViewThatFits(in: .vertical) {
                        if style.type < 1.2 {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(Array(events.enumerated().reversed()), id: \.offset) { row($1) }
                            }
                        }
                        row(latest)
                    }
                    .padding(.vertical, 6)
                } else {
                    HStack(spacing: 8) {
                        nothing
                        Text(verbatim: style.words[.nothing])
                            .font(style.font(15)).lineLimit(2).minimumScaleFactor(style.shrink(15))
                    }
                }
            }
        }
        .foregroundStyle(style.outsideInk)
        .opacity(room.offline && style.look != .mono ? 0.8 : 1)
    }

    private func row(_ event: WidgetLine) -> some View {
        let (text, lines) = style.words(of: event, small: false, width: width - 226)
        return HStack(spacing: 8) {
            WidgetDisc(icon: event.type.icon, colors: style.outside.eventColors(event.type), look: style.look)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: event.when)
                    .font(style.font(13, weight: .regular).monospacedDigit())
                    .foregroundStyle(style.time)
                Text(verbatim: text)
                    .font(style.font(15))
                    .lineLimit(lines)
                    .minimumScaleFactor(style.shrink(15))
                    .privacySensitive()
            }
        }
    }

    private var nothing: some View {
        WidgetDisc(
            icon: .activity, colors: (style.outside.leave, style.outside.leaveInk), look: style.look)
    }

    // MARK: On the sofa

    /// How many have no seat.
    private var more: some View {
        Text(verbatim: "+\(room.more)")
            .font(style.font(17))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 5)
            .foregroundStyle(style.labelInk)
            .frame(width: 40, height: 40)
            .background {
                if style.look == .mono {
                    Layers(layers: [
                        white(
                            rect(1.25, 1.25, 37.5, 37.5, r: 14.75).strokedPath(StrokeStyle(lineWidth: 2.5))
                                .intersection(rect(0, 0, 40, SeatShape.visible)))
                    ])
                } else {
                    SeatShape(cut: style.look != .full).fill(style.label)
                }
            }
    }
}

/// When the server last answered.
private struct UpdatedLabel: View {
    let time: String
    let type: CGFloat
    let style: WidgetStyle

    var body: some View {
        HStack(spacing: 3) {
            IconView(.retry, size: 12 * type, weight: 2.8)
            Text(verbatim: time)
                .font(.system(size: max(12 * type, style.least), weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(style.updated)
        .fixedSize()
    }
}

/// The round mark of an event.
private struct WidgetDisc: View {
    let icon: Icon
    let colors: (fill: Paint, ink: Paint)
    let look: WidgetLook

    var body: some View {
        Group {
            if look == .mono {
                Layers(layers: [
                    white(
                        circle(15, 15, 15).subtracting(
                            Path(svg: icon.path)
                                .applying(CGAffineTransform(translationX: 6, y: 6).scaledBy(x: 0.75, y: 0.75))
                                .strokedPath(
                                    StrokeStyle(lineWidth: 2.7 * 0.75, lineCap: .round, lineJoin: .round))))
                ])
            } else {
                IconView(icon, size: 18, weight: 2.3)
                    .foregroundStyle(colors.ink)
                    .frame(width: 30, height: 30)
                    .background(colors.fill.color, in: Circle())
            }
        }
        .frame(width: 30, height: 30)
    }
}

/// A seat of 40 by 40, whose lower part is behind the sofa.
private struct SeatShape: Shape {
    /// Leaves a gap above the sofa.
    static let visible: CGFloat = 33.5

    let cut: Bool

    func path(in frame: CGRect) -> Path {
        let whole = Path(roundedRect: frame, cornerRadius: 16, style: .circular)
        guard cut else { return whole }
        return whole.intersection(
            Path(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.visible)))
    }
}

/// Somebody who is online: their face, or a letter while there is none.
private struct WidgetSeat: View {
    let player: Player
    let isMe: Bool
    let face: HeadImage?
    let style: WidgetStyle

    var body: some View {
        let shape = SeatShape(cut: style.look != .full)
        Group {
            if style.hidden {
                shape.fill(style.look == .mono ? Color.white : style.outside.leave.color)
            } else if let face {
                // As in the app: eight pixels across, and nothing colored under the corners.
                let picture = Image(decorative: face.cgImage, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    // It would be a white square where only the opacity counts. This way the darker
                    // a pixel is, the more goes through it.
                    .widgetAccentedRenderingMode(.desaturated)
                    .clipShape(shape)
                if style.look == .mono {
                    // So that a dark face is not a hole.
                    picture.background { shape.fill(.white.opacity(0.2)) }
                } else if let (red, green, blue) = style.light {
                    picture.colorMultiply(Color(.sRGB, red: red, green: green, blue: blue))
                } else {
                    picture
                }
            } else if style.look == .mono {
                Layers(layers: [
                    white(
                        shape.path(in: CGRect(x: 0, y: 0, width: 40, height: 40)).subtracting(
                            Lettering.outline(letter, 21)
                                .applying(CGAffineTransform(translationX: 20, y: SeatShape.visible / 2))))
                ])
            } else {
                shape.fill(fill.color).overlay {
                    Text(verbatim: letter)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: 40, height: 40)
        .opacity(style.look == .mono && style.lightsOut ? 0.6 : 1)
    }

    private var letter: String { isMe ? style.words[.me] : String(player.name.prefix(1)) }

    private var fill: Paint {
        let paint = style.outside.avatar(for: player, isMe: isMe).fill
        return style.light.map(paint.scaled) ?? paint
    }
}

private struct WidgetSofa: View {
    let name: String
    let style: WidgetStyle

    var body: some View {
        ZStack(alignment: .topLeading) {
            Layers(layers: layers).environment(\.palette, style.palette)
            if !name.isEmpty {
                Text(verbatim: name)
                    .font(style.font(13))
                    .lineLimit(1)
                    .foregroundStyle(style.labelInk)
                    .privacySensitive()
                    .padding(.horizontal, 9)
                    .frame(height: height)
                    .background(style.label, in: RoundedRectangle(cornerRadius: 13, style: .circular))
                    .frame(maxWidth: widest)
                    .frame(width: 158)
                    .offset(y: 137 - height)
            }
        }
        .frame(width: 158, height: 158, alignment: .topLeading)
    }

    /// Of the name, whatever font the letters come from.
    private var height: CGFloat { style.size(13) * 1.25 + 6 }

    /// Over the arms with large letters, but not beyond.
    private var widest: CGFloat { style.type > 1 ? 127 : 106 }

    private var layers: [Layer] {
        let body = rect(15, 92, 128, 52, r: 16)
        let arms = [rect(5, 106, 21, 42, r: 10.5), rect(132, 106, 21, 42, r: 10.5)]
        if style.look == .full {
            return [stroke(Path(svg: "M26 142v8M132 142v8"), \.wood2, 7), fill(body, \.sofa)]
                + arms.map { fill($0, \.sofa2) }
        }
        var apart = body
        for x in [2.5, 129.5] { apart = apart.subtracting(rect(x, 103.5, 26, 47, r: 13)) }
        if style.look == .bare {
            return [paint(apart, style.lightsOut ? 0x79371D : 0xA84C28)]
                + arms.map { paint($0, style.lightsOut ? 0x79371D : 0xC4552E) }
        }
        if !name.isEmpty {
            let width = min(Lettering.width(name, style.size(13)) + 18, widest)
            apart = apart.subtracting(rect(79 - width / 2, 137 - height, width, height, r: height / 2))
        }
        return [white(apart, 0.34)] + arms.map { white($0, 0.62) }
    }
}
