import MainfoKit
import SwiftUI
import WidgetKit
import XCTest

@testable import Mainfo

/// Draws the widgets into the screenshots of a test run, each picture laid out and called as in the
/// design. The system adds the glass and the tint, which only a phone shows.
@MainActor
final class WidgetPictureTests: XCTestCase {
    private typealias Room = WidgetPicture.Room

    private let small = CGSize(width: 158, height: 158)
    private let medium = CGSize(width: 338, height: 158)

    // MARK: What is shown

    private let people = ["Alex", "Sam", "Kai"].enumerated().map { index, name in
        // The last digit chooses the color.
        Player(uuid: UUID(uuidString: "00000000-0000-4000-8000-00000000000\(index)")!, name: name)
    }

    private func line(_ type: EventType, _ short: String, _ long: String, _ when: String) -> WidgetLine {
        WidgetLine(type: type, short: short, long: long, when: when)
    }

    private func events(_ language: String = "zh-Hant", when: String? = nil) -> [WidgetLine] {
        language == "en"
            ? [
                line(.quest, "First machine", "Alex completed First machine", when ?? "21:20"),
                line(.death, "Creeper", "Sam was blown up by Creeper", when ?? "21:12"),
            ]
            : [
                line(.quest, "第一台機器", "Alex 完成第一台機器", when ?? "21:20"),
                line(.death, "苦力怕", "Sam 被苦力怕炸死了", when ?? "21:12"),
            ]
    }

    private func room(_ change: (inout Room) -> Void = { _ in }, language: String = "zh-Hant") -> WidgetPicture {
        var room = Room()
        room.name = "All the Mons"
        room.seats = people
        room.online = 3
        room.events = events(language)
        change(&room)
        return WidgetPicture(scene: .room(room), server: nil, language: language)
    }

    /// Five are online.
    private func crowd(_ room: inout Room) {
        (room.seats, room.more, room.online) = (Array(people.prefix(2)), 3, 5)
    }

    private func dark(_ room: inout Room, _ updated: String?) {
        (room.offline, room.online, room.updated) = (true, nil, updated)
    }

    private func door(_ door: WidgetDoor, language: String = "zh-Hant") -> WidgetPicture {
        WidgetPicture(scene: .door(door), server: nil, language: language)
    }

    // MARK: Drawing

    /// The widget with what the system puts behind and around it.
    private func widget(
        _ picture: WidgetPicture, _ size: CGSize, look: WidgetLook = .full, faces: [UUID: HeadImage] = [:],
        glass: some View = Color.clear
    ) -> some View {
        let wide = size.width > size.height
        return WidgetView(picture: picture, faces: faces, wide: wide, look: look)
            .frame(width: size.width, height: size.height)
            .background {
                if look == .full { WidgetBackdrop(picture: picture, wide: wide) } else { glass }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .circular))
    }

    private struct Place {
        let x, y: CGFloat
        let view: AnyView
        init(_ x: CGFloat, _ y: CGFloat, _ view: some View) { (self.x, self.y, self.view) = (x, y, AnyView(view)) }
    }

    private func canvas(_ width: CGFloat, _ height: CGFloat, on wall: some View, _ places: [Place]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(places.indices, id: \.self) { places[$0].view.offset(x: places[$0].x, y: places[$0].y) }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(wall)
    }

    /// The wallpaper of the design.
    private func wallpaper(_ scheme: ColorScheme) -> Color {
        Paint(scheme == .dark ? 0x2B3050 : 0xC9D3EE).color
    }

    /// Both sizes in the three looks the design has of everything.
    private func shoot(
        _ picture: WidgetPicture, _ name: String, faces: [UUID: HeadImage] = [:]
    ) throws {
        for (look, scheme, type) in [
            ("", ColorScheme.light, DynamicTypeSize.large), ("Dark", .dark, .large), ("Large", .light, .xxLarge),
        ] {
            try save(
                canvas(
                    390, 430, on: wallpaper(scheme),
                    [
                        Place(26, 32, widget(picture, small, faces: faces)),
                        Place(26, 222, widget(picture, medium, faces: faces)),
                    ]
                )
                .environment(\.dynamicTypeSize, type).environment(\.colorScheme, scheme),
                name + look)
        }
    }

    private func save(_ view: some View, _ name: String) throws {
        let picture = XCTAttachment(image: UIImage(cgImage: try draw(view)))
        picture.name = "shot-\(name)"
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// On a slow machine the simulator gives up on a picture and leaves it empty.
    private func draw(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage)
    }

    // MARK: As in the design

    func testTheDesign() throws {
        try shoot(room(), "Widget")
        try shoot(room { ($0.seats, $0.online) = ([], 0) }, "WidgetEmpty")
        try shoot(room { self.dark(&$0, nil) }, "WidgetOffline")
        try shoot(door(.join), "WidgetJoin")
        try shoot(door(.pairAgain), "WidRepair")
        try shoot(door(.blocked), "WidBlocked")
        try shoot(room(crowd), "WidMany")
        try shoot(room { $0.events = [] }, "WidNoFeed")
        try shoot(room { self.dark(&$0, "21:20") }, "WidOffTime")
        try shoot(
            room {
                self.dark(&$0, "12/28")
                $0.events = self.events(when: "12/28")
            }, "WidOffDate")
        try shoot(room { $0.updated = "21:20" }, "WidOldTime")
        try shoot(
            room {
                $0.updated = "12/28"
                $0.events = self.events(when: "12/28")
            }, "WidOldDate")
        try shoot(room { $0.name = "All the Mons 週末生存服（新手歡迎）" }, "WidLongName")
    }

    func testTheEventsOfTheDesign() throws {
        let all: [WidgetLine] = [
            line(.death, "從高處摔下來", "Sam 從高處摔下來", "21:20"),
            line(.death, "被 Alex 殺死了", "Sam 被 Alex 殺死了", "21:20"),
            line(.advancement, "熱騰騰的一桶", "Alex 達成熱騰騰的一桶", "21:20"),
            line(.serverStart, "伺服器啟動", "伺服器啟動", "21:20"),
            line(.serverStop, "伺服器關閉", "伺服器關閉", "21:20"),
            line(.death, "被掉下來的鐘乳石刺死了", "Sam 被掉下來的鐘乳石刺死了", "21:20"),
            line(
                .death, "被 Alex 用會發光又會著火的下界合金劍殺死了", "Sam 被 Alex 用會發光又會著火的下界合金劍殺死了",
                "21:20"),
            line(.quest, "第一台機器", "Alex 完成第一台機器", "12/28"),
        ]
        for (look, scheme, type) in [
            ("", ColorScheme.light, DynamicTypeSize.large), ("Dark", .dark, .large), ("Large", .light, .xxLarge),
        ] {
            let places = all.enumerated().flatMap { index, event in
                let picture = room {
                    $0.events = [event, self.events(when: index == 7 ? "12/28" : nil)[1]]
                    if event.type == .serverStart || event.type == .serverStop { ($0.seats, $0.online) = ([], 0) }
                }
                let y = 26 + 184 * CGFloat(index)
                return [Place(26, y, widget(picture, small)), Place(210, y, widget(picture, medium))]
            }
            try save(
                canvas(590, 1498, on: wallpaper(scheme), places)
                    .environment(\.dynamicTypeSize, type).environment(\.colorScheme, scheme),
                "WidEvents" + look)
        }
    }

    /// The smallest and the largest iPhone, and the one of the design.
    func testTheSizesOfTheDesign() throws {
        let picture = room {
            self.crowd(&$0)
            $0.events = [
                self.line(.death, "第一台機器", "Sam 被掉下來的鐘乳石刺死了", "21:20"),
                self.events()[1],
            ]
        }
        let first = room(crowd)
        var places: [Place] = []
        for (y, height, width) in [(26.0, 141.0, 292.0), (193, 158, 338), (377, 170, 364)] {
            for (x, type) in [(0.0, DynamicTypeSize.large), (612, .xxLarge)] {
                places.append(
                    Place(
                        x + 26, y,
                        widget(first, CGSize(width: height, height: height)).environment(\.dynamicTypeSize, type)))
                places.append(
                    Place(
                        x + 222, y,
                        widget(picture, CGSize(width: width, height: height))
                            .environment(\.dynamicTypeSize, type)))
            }
        }
        try save(
            canvas(1224, 573, on: wallpaper(.light), places).environment(\.colorScheme, .light), "WidSizes")
    }

    /// Only the shapes are ours. The glass is painted here as the design did.
    func testTheTintedAndTheClearOne() throws {
        let face = try XCTUnwrap(HeadPicture.decode(HeadFixtures.real))
        let faces = [people[1].uuid: face]
        let looks: [(String, wall: UInt32, spots: (UInt32, UInt32), glass: (Paint, Paint))] = [
            ("WidTintLight", 0xD3DDF6, (0xFBE3CF, 0xBFE3D6), (Paint(0x6C7FC4), Paint(0x5266B0))),
            ("WidTintDark", 0x12162B, (0x3A2F63, 0x123B45), (Paint(0x2B3568), Paint(0x1D2549))),
            (
                "WidClearLight", 0xD3DDF6, (0xFBE3CF, 0xBFE3D6),
                (Paint(0x262C4E, alpha: 0.40), Paint(0x262C4E, alpha: 0.52))
            ),
            (
                "WidClearDark", 0x12162B, (0x3A2F63, 0x123B45),
                (Paint(0xFFFFFF, alpha: 0.14), Paint(0xFFFFFF, alpha: 0.07))
            ),
        ]
        let pictures = [room(crowd), room { self.dark(&$0, "21:20") }, door(.pairAgain)]
        let more = [door(.blocked), door(.join), room { $0.events = [] }]
        for (name, wall, spots, glass) in looks {
            let background = ZStack {
                Paint(wall).color
                RadialGradient(
                    colors: [Paint(spots.0).color, Paint(spots.0, alpha: 0).color],
                    center: UnitPoint(x: 0.2, y: 0.15), startRadius: 0, endRadius: 330)
                RadialGradient(
                    colors: [Paint(spots.1).color, Paint(spots.1, alpha: 0).color],
                    center: UnitPoint(x: 0.85, y: 0.8), startRadius: 0, endRadius: 330)
            }
            let pane = LinearGradient(
                colors: [glass.0.color, glass.1.color], startPoint: UnitPoint(x: 0.33, y: 0),
                endPoint: UnitPoint(x: 0.67, y: 1))
            for (suffix, shown) in [("", pictures), ("More", more)] {
                let places = shown.enumerated().flatMap { index, picture in
                    let y = 26 + 184 * CGFloat(index)
                    return [
                        Place(26, y, widget(picture, small, look: .mono, faces: faces, glass: pane)),
                        Place(210, y, widget(picture, medium, look: .mono, faces: faces, glass: pane)),
                    ]
                }
                try save(canvas(590, 578, on: background, places), name + suffix)
            }
        }
    }

    /// A phone that charges on its side, by day and by night.
    func testTheOneOnTheNightstand() throws {
        let red = Paint(0xFF3B30).color
        for (name, picture) in [
            ("WidStand", room(crowd)), ("WidStandOff", room { self.dark(&$0, "21:20") }),
            ("WidStandEmpty", room { ($0.seats, $0.online, $0.events) = ([], 0, []) }),
            ("WidStandDoor", door(.pairAgain)), ("WidStandBlocked", door(.blocked)),
        ] {
            let size = CGSize(width: 324, height: 324)
            try save(
                canvas(844, 390, on: Color.black, [Place(52, 33, widget(picture, size, look: .bare))]), name)
            // Night takes the colors and leaves a red light.
            try save(
                canvas(
                    844, 390, on: Color.black,
                    [Place(52, 33, widget(picture, size, look: .mono).colorMultiply(red))]), name + "Red")
        }
    }

    // MARK: What the design does not have

    func testWhatTheDesignLeavesOut() throws {
        try shoot(WidgetPicture(scene: .room(.init()), server: nil, language: "zh-Hant"), "WidgetLoading")
        try shoot(
            room {
                self.dark(&$0, nil)
                ($0.seats, $0.events) = ([], nil)
            }, "WidgetNever")
        let face = try XCTUnwrap(HeadPicture.decode(HeadFixtures.real))
        let faces = [people[1].uuid: face, people[2].uuid: face]
        // The first one has none yet and is the one who looks.
        try shoot(room { $0.me = self.people[0] }, "WidgetFaces", faces: faces)
        try shoot(
            room {
                $0.me = self.people[0]
                self.dark(&$0, "21:20")
            }, "WidgetFacesOffline", faces: faces)
        try shoot(room { ($0.more, $0.online, $0.seats) = (118, 120, Array(self.people.prefix(2))) }, "WidgetFull")
    }

    func testEnglish() throws {
        try shoot(room(crowd, language: "en"), "EnMany")
        try shoot(room({ self.dark(&$0, "12/28") }, language: "en"), "EnOffline")
        try shoot(room({ $0.updated = "21:20" }, language: "en"), "EnOld")
        try shoot(room({ $0.events = [] }, language: "en"), "EnNoFeed")
        for (door, name) in [(WidgetDoor.join, "EnJoin"), (.pairAgain, "EnRepair"), (.blocked, "EnBlocked")] {
            try shoot(self.door(door, language: "en"), name)
        }
        try shoot(
            room(
                {
                    $0.name = "The Friday Night Building Club of the Old Town"
                    $0.events = [
                        self.line(
                            .death, "Was slain by Alex using Excalibur of the Burning Lake",
                            "Sam was slain by Alex using Excalibur of the Burning Lake", "21:20"),
                        self.line(
                            .advancement, "Supercalifragilisticexpialidocious",
                            "PumpkinFarmer_07 reached Supercalifragilisticexpialidocious", "21:12"),
                    ]
                }, language: "en"), "EnLong")
    }

    /// What the phone keeps to itself while it is locked.
    func testWhatIsHidden() throws {
        for (name, look) in [("WidgetHidden", WidgetLook.full), ("WidgetHiddenMono", .mono)] {
            try save(
                canvas(
                    390, 430, on: Paint(0x5266B0).color,
                    [
                        Place(26, 32, widget(room(), small, look: look)),
                        Place(26, 222, widget(room(), medium, look: look)),
                    ]
                )
                .environment(\.redactionReasons, .privacy), name)
        }
    }

    // MARK: What can be measured

    /// The least room there is for a word that must not end in "…". It stands between its mark and
    /// the time, which is as small as it gets by then, however large the letters are. The numbers are
    /// those of `WidgetRoom.state` and have to change with it. `EnOfflineLarge` shows what is drawn.
    func testOfflineIsNotCutOff() {
        for height in [141, 158, 170] as [CGFloat] {
            // In the measures of the design, where the phone has 11 points.
            let least = 11 * WidgetView.height / height
            for language in ["en", "zh-Hant"] {
                let word = Lettering.width(WidgetWords(language: language)[.offline], least)
                for time in ["00:00", "00/00"] {
                    let updated = 12 + 3 + Lettering.width(time, max(12, least))
                    XCTAssertLessThanOrEqual(22 + 7 + word + 4 + updated, 132, "\(language) \(height) \(time)")
                }
            }
        }
    }

    /// The words must stay out of the edges, off the heads and beside the marks, whatever they are.
    /// This does not see that one of them ends in "…". For that the screenshots have to be looked at.
    func testNothingTouches() throws {
        let long = "被 Alex 用會發光又會著火的下界合金劍殺死了"
        let words = [
            ("第一台機器", "Alex 完成第一台機器"), (long, "Sam " + long), ("國國國國國國國國國國國國國國國國國國", "國國國國國國國國國國國國國國國國國國國國"),
            ("Supercalifragilisticexpialidocious", "Supercalifragilisticexpialidocious"),
            ("Creeper", "Sam was blown up by Creeper"),
        ]
        let names = ["All the Mons", "週末生存服週末生存服週末生存服", "The Friday Night Building Club", "a"]
        var looked = 0
        for size in [CGSize(width: 141, height: 141), small, CGSize(width: 170, height: 170)] {
            for (index, word) in words.enumerated() {
                for updated in [nil, "12/28"] {
                    for type in [DynamicTypeSize.xSmall, .large, .xLarge, .xxLarge, .accessibility5] {
                        let line = line(.death, word.0, word.1, "12/28")
                        let picture = room {
                            $0.name = names[index % names.count]
                            $0.updated = updated
                            $0.events = [line, line]
                        }
                        let what = "\(word.0) \(size.height) \(type) \(updated ?? "")"
                        let one = try Pixels(draw(widget(picture, size).environment(\.dynamicTypeSize, type)))
                        // Between the words and the heads, whose edge is in the row of 55.5 if it is small.
                        one.expect(Palette.value(dark: false, lightsOut: false).wall, x: 14...146, y: 54.5...55, what)
                        // To the right of the words.
                        one.expect(Palette.value(dark: false, lightsOut: false).wall, x: 148...154, y: 20...50, what)
                        // Beside the name, on the arms of the sofa.
                        one.expect(Palette.value(dark: false, lightsOut: false).sofa2, x: 7...14, y: 118...136, what)
                        one.expect(Palette.value(dark: false, lightsOut: false).sofa2, x: 144...151, y: 118...136, what)

                        let width = (size.height * 338 / 158).rounded()
                        let two = try Pixels(
                            draw(
                                widget(picture, CGSize(width: width, height: size.height))
                                    .environment(\.dynamicTypeSize, type)))
                        let ground = Palette.value(dark: false, lightsOut: false).ground
                        let right = width / size.height * 158
                        two.expect(ground, x: 162...(right - 26), y: 2...4, what)
                        two.expect(ground, x: 162...(right - 26), y: 154...156, what)
                        two.expect(ground, x: 162...171, y: 26...132, what)
                        two.expect(ground, x: (right - 11)...(right - 2), y: 26...132, what)
                        looked += 2
                    }
                }
            }
        }
        XCTAssertEqual(looked, 300)
    }

    /// With the letters of the phone, so that the lines end where the design has them end.
    func testTheLinesEndAsInTheDesign() {
        // In the small one, there with large letters, and in the medium one.
        let events: [(EventType, String, String, String)] = [
            (.quest, "第一台機器", "第一台機器", "Alex 完成\n第一台機器"),
            (.death, "苦力怕", "苦力怕", "Sam 被苦力怕\n炸死了"),
            (.death, "從高處摔下來", "從高處\n摔下來", "Sam 從高處\n摔下來"),
            (.death, "被 Alex 殺死了", "被 Alex\n殺死了", "Sam 被 Alex\n殺死了"),
            (.death, "被掉下來的\n鐘乳石刺死了", "被掉下來的\n鐘乳石刺死了", "Sam 被掉下來的\n鐘乳石刺死了"),
            (.advancement, "熱騰騰的一桶", "熱騰騰\n的一桶", "Alex 達成\n熱騰騰的一桶"),
        ]
        for (type, small, enlarged, large) in events {
            let line = line(
                type, small.replacing("\n", with: ""),
                large.replacing("成\n", with: "成").replacing("Alex\n", with: "Alex ").replacing("\n", with: ""), "")
            func fits(_ width: CGFloat) -> (String) -> Bool { { Lettering.width($0, 15) * 0.93 <= width } }
            XCTAssertEqual(line.lines(small: true, fits: fits(95)), small)
            XCTAssertEqual(line.lines(small: false, fits: fits(112)), large)
            let (text, _) = line.fitted(small: true, width: 95, least: 11 / 18) { Lettering.width($0, 18) }
            XCTAssertEqual(text, enlarged)
        }
    }

    func testALetterHasAnOutline() {
        for letter in ["A", "你", "Me", "é"] {
            let box = Lettering.outline(letter, 21).boundingRect
            XCTAssertGreaterThan(box.width, 5, letter)
            XCTAssertLessThan(box.width, 36, letter)
            XCTAssertEqual(box.midX, 0, accuracy: 0.1, letter)
            XCTAssertEqual(box.midY, 0, accuracy: 0.1, letter)
        }
        XCTAssertTrue(Lettering.outline("", 21).isEmpty)
        XCTAssertTrue(Lettering.outline("😀", 21).isEmpty)
    }

    func testWhatTheSystemLeaves() {
        XCTAssertEqual(WidgetLook(.fullColor, background: true), .full)
        XCTAssertEqual(WidgetLook(.fullColor, background: false), .bare)
        XCTAssertEqual(WidgetLook(.accented, background: false), .mono)
        XCTAssertEqual(WidgetLook(.accented, background: true), .mono)
        XCTAssertEqual(WidgetLook(.vibrant, background: false), .mono)
    }
}

/// A picture that can be looked at, in the points of the design: 158 from top to bottom.
@MainActor
private struct Pixels {
    private let width: Int
    private let height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        let (columns, rows) = (image.width, image.height)
        var drawn = [UInt8](repeating: 0, count: columns * rows * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try drawn.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
                    bytesPerRow: columns * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }
        (width, height, bytes) = (columns, rows, drawn)
    }

    /// Nothing but this color there.
    func expect(
        _ paint: Paint, x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let scale = CGFloat(height) / WidgetView.height
        let wanted = [paint.rgb >> 16 & 0xFF, paint.rgb >> 8 & 0xFF, paint.rgb & 0xFF].map(Int.init)
        for row in Int((y.lowerBound * scale).rounded(.up))...Int((y.upperBound * scale).rounded(.down)) {
            for column in Int((x.lowerBound * scale).rounded(.up))...Int((x.upperBound * scale).rounded(.down)) {
                let at = (row * width + column) * 4
                let found = bytes[at..<at + 3].map(Int.init)
                if zip(found, wanted).contains(where: { abs($0 - $1) > 3 }) {
                    XCTFail(
                        "\(found) at \(CGFloat(column) / scale), \(CGFloat(row) / scale): \(what)", file: file, line: line)
                    return
                }
            }
        }
    }
}
