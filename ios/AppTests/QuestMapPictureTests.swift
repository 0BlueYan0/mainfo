import SwiftUI
import WaypostKit
import XCTest

@testable import Waypost

/// Draws the map into the screenshots of a test run, with the cameras of the design's states.
/// The scroll view around it cannot be drawn this way, so the drawing is called directly.
@MainActor
final class QuestMapPictureTests: XCTestCase {
    private typealias F = QuestFixtures

    private let size = CGSize(width: 390, height: 844)

    /// Made-up pixel art: a diamond of two colors with a dark rim.
    private static func picture(_ color: UIColor) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image { context in
            for y in 0..<16 {
                for x in 0..<16 {
                    let far = abs(x * 2 - 15) + abs(y * 2 - 15)
                    guard far <= 18 else { continue }
                    (far > 14 ? UIColor.black : (x + y) % 5 == 0 ? UIColor.white : color).setFill()
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }.cgImage!
    }

    /// Lazy, to be made on the main actor like `picture` itself.
    private lazy var pictures = [UIColor.systemTeal, .systemRed, .systemPurple, .systemGreen].map {
        QuestMapPictureTests.picture($0)
    }

    /// The states of `q-shape`: done, with a reward, half, can start, locked, and the pictures of
    /// its columns, where the fourth has none.
    private func shapeLooks(_ chapter: QuestChapter) -> [String: QuestMapLook] {
        let marks: [QuestMark] = [
            .done(unclaimed: false), .done(unclaimed: true), .half(percent: 50), .open, .locked,
        ]
        var looks: [String: QuestMapLook] = [:]
        for (index, quest) in chapter.quests.enumerated() {
            let column = index % 5
            looks[quest.id] = QuestMapLook(
                mark: marks[column], title: quest.title, icon: column == 3 ? nil : pictures[index % 4])
        }
        return looks
    }

    /// Every state spread over a chapter, the start done.
    private func mixedLooks(_ chapter: QuestChapter) -> [String: QuestMapLook] {
        var looks: [String: QuestMapLook] = [:]
        for (index, quest) in chapter.quests.enumerated() {
            let mark: QuestMark =
                index % 11 == 3
                ? .open
                : index % 23 == 5
                    ? .half(percent: 40)
                    : index * 2 > chapter.quests.count ? .locked : .done(unclaimed: index % 19 == 7)
            looks[quest.id] = QuestMapLook(
                mark: mark, title: index % 29 == 4 ? nil : quest.title, icon: index % 3 == 1 ? nil : pictures[index % 4])
        }
        return looks
    }

    private func viewport(_ scene: QuestMapScene) -> QuestViewport {
        QuestViewport(width: size.width, height: size.height, top: 124, bottom: 176, bounds: scene.bounds)
    }

    private func render(
        _ scene: QuestMapScene, _ looks: [String: QuestMapLook], _ place: QuestPlace, selected: String? = nil,
        dark: Bool = false, bigText: Bool = false, scale: CGFloat = 2
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let viewport = viewport(scene)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            QuestMapDrawing.draw(
                scene: scene, looks: looks, place: place, viewport: viewport, selected: selected,
                palette: .value(dark: dark, lightsOut: false), bigText: bigText,
                in: CGRect(origin: .zero, size: size))
        }
    }

    private func keep(_ image: UIImage, _ name: String) {
        let picture = XCTAttachment(image: image)
        picture.name = "shot-quest-\(name)"
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testTheStatesOfTheDesign() {
        let shapes = F.shapes()
        let chapter = F.small()
        for (name, dark, bigText) in [("light", false, false), ("dark", true, false), ("large", false, true)] {
            func shoot(
                _ state: String, _ chapter: QuestChapter, _ looks: [String: QuestMapLook], selected: String? = nil,
                camera: (QuestViewport, QuestMapScene) -> QuestPlace
            ) {
                let scene = QuestMapScene(chapter: chapter, linked: [:])
                keep(
                    render(
                        scene, looks, camera(viewport(scene), scene), selected: selected, dark: dark,
                        bigText: bigText),
                    "\(state)-\(name)")
            }
            func at(_ x: Double, _ y: Double, _ unit: Double) -> (QuestViewport, QuestMapScene) -> QuestPlace {
                { viewport, _ in viewport.clamped(QuestPlace(chapter: "", x: x, y: y, unit: unit)) }
            }
            let all: (QuestViewport, QuestMapScene) -> QuestPlace = { viewport, _ in viewport.fit }
            let looks = mixedLooks(chapter)
            shoot("shape", shapes, shapeLooks(shapes), camera: all)
            shoot("map", chapter, looks, camera: at(0, 0, 47))
            shoot("names", chapter, looks, camera: at(0, 0, 118))
            shoot("small", chapter, looks, camera: all)
            shoot("wide", F.wide(), mixedLooks(F.wide()), camera: all)
            shoot("big", F.big(), mixedLooks(F.big()), camera: all)
            let tapped = chapter.quests[3]
            shoot("tap", chapter, looks, selected: tapped.id, camera: at(tapped.x, tapped.y, 47))
        }
    }

    /// The small pictures of the lists, the name below the map and the details.
    func testTheSmallPictures() throws {
        let quests = F.shapes().quests
        let marks: [QuestMark] = [
            .done(unclaimed: false), .done(unclaimed: true), .half(percent: 50), .open, .locked,
        ]
        for scheme in [ColorScheme.light, .dark] {
            let view = VStack(spacing: 8) {
                ForEach(0..<10, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(0..<5, id: \.self) { column in
                            QuestPicture(
                                quest: quests[row * 5 + column], mark: marks[column],
                                icon: column == 3 ? nil : self.pictures[row % 4],
                                size: [44, 52, 60][row % 3])
                        }
                    }
                }
            }
            .padding()
            .background(Palette.value(dark: scheme == .dark, lightsOut: false).chrome.color)
            .schemePalette()
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            keep(try XCTUnwrap(renderer.uiImage), "pictures-\(scheme == .dark ? "dark" : "light")")
        }
    }

    /// The map as the app shows it, in a window: the scroll view opens where the camera says and
    /// follows it.
    func testTheMapInAWindowFollowsItsCamera() async throws {
        let chapter = F.wide()
        let looks = mixedLooks(chapter)
        let camera = QuestMapCamera()
        let map = QuestMap(
            chapter: chapter, quest: { _ in nil }, mark: { looks[$0]?.mark ?? .locked },
            icon: { _ in nil }, insets: EdgeInsets(top: 124, leading: 0, bottom: 176, trailing: 0),
            selected: .constant(nil), camera: camera
        ).schemePalette()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: map.ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }
        await waitFor("opened") { camera.place != nil }
        XCTAssertEqual(camera.place?.chapter, chapter.id)
        XCTAssertEqual(camera.place?.unit ?? 0, 47, accuracy: 0.5)
        XCTAssertFalse(camera.isFitted)
        camera.showAll()
        await waitFor("all") { camera.isFitted }
        camera.go(to: chapter.quests[20].id, in: chapter.id)
        await waitFor("there") {
            abs((camera.place?.x ?? .infinity) - chapter.quests[20].x) < 0.1 && camera.place?.unit ?? 0 > 46
        }
        camera.showAll()
        await waitFor("all again") { camera.isFitted }
        camera.zoomIn()
        await waitFor("close") { !camera.isFitted }
    }

    /// What the map in a window reads and what a tap would change.
    @Observable
    final class Model {
        var selected: String?
        var icons: [String: CGImage] = [:]
        /// States that changed since the map opened.
        var marks: [String: QuestMark] = [:]
        var dark = false
        var bigText = false
    }

    private struct Host: View {
        let chapter: QuestChapter
        let looks: [String: QuestMapLook]
        @Bindable var model: Model
        let camera: QuestMapCamera

        var body: some View {
            QuestMap(
                chapter: chapter, quest: { _ in nil },
                mark: { model.marks[$0] ?? looks[$0]?.mark ?? .locked },
                // By the name of the icon, which only some test quests have.
                icon: { model.icons[$0] },
                insets: EdgeInsets(top: 124, leading: 0, bottom: 176, trailing: 0), selected: $model.selected,
                camera: camera
            )
            .ignoresSafeArea()
            .environment(\.palette, Palette.value(dark: model.dark, lightsOut: false))
            .environment(\.dynamicTypeSize, model.bigText ? .xxLarge : .large)
        }
    }

    private struct Shown {
        let window: UIWindow
        let map: QuestMapUIView
        let scroll: UIScrollView
        let camera: QuestMapCamera
        let model: Model
    }

    private func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let found = view as? T { return found }
        for child in view.subviews {
            if let found = find(type, in: child) { return found }
        }
        return nil
    }

    private func show(_ chapter: QuestChapter, _ looks: [String: QuestMapLook]) async throws -> Shown {
        let camera = QuestMapCamera()
        let model = Model()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(
            rootView: Host(chapter: chapter, looks: looks, model: model, camera: camera))
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        await waitFor("opened") { camera.place != nil }
        let map = try XCTUnwrap(find(QuestMapUIView.self, in: window))
        let scroll = try XCTUnwrap(find(UIScrollView.self, in: map))
        await waitFor("drawn") { map.isSettled }
        return Shown(window: window, map: map, scroll: scroll, camera: camera, model: model)
    }

    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let picture = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: picture.width * picture.height * 4)
        try bytes.withUnsafeMutableBytes { memory in
            let context = try XCTUnwrap(
                CGContext(
                    data: memory.baseAddress, width: picture.width, height: picture.height, bitsPerComponent: 8,
                    bytesPerRow: picture.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
        return bytes
    }

    /// The tiles as they are on the screen against one drawing of the same camera: a seam, a tile
    /// out of place or one that was not drawn again shows as different pixels.
    private func compare(
        _ shown: Shown, _ chapter: QuestChapter, _ name: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let drawing = try XCTUnwrap(shown.map.drawing)
        let format = UIGraphicsImageRendererFormat()
        format.scale = shown.map.traitCollection.displayScale
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: shown.map.bounds.size, format: format)
        let tiled = renderer.image { _ in
            shown.map.drawHierarchy(in: shown.map.bounds, afterScreenUpdates: true)
        }
        let whole = renderer.image { _ in
            QuestMapDrawing.draw(
                scene: QuestMapScene(chapter: chapter, linked: [:]), looks: drawing.looks, unit: drawing.unit,
                origin: drawing.origin, selected: drawing.selected, palette: drawing.palette,
                bigText: drawing.bigText, ink: QuestMapInk(), in: shown.map.bounds)
        }
        let a = try pixels(tiled), b = try pixels(whole)
        let found = QuestPixels.differences(a, b, width: try XCTUnwrap(tiled.cgImage).width)
        let summary =
            "\(found.total) pixels differ (\(found.share * 100)%), at most \(found.mostInABlock) in a block of 64"
        print("quest map tiles against one drawing, \(name): \(summary)")
        XCTAssertTrue(found.isAlike, "\(name): \(summary)", file: file, line: line)
        keep(tiled, "tiled-\(name)")
        if !found.isAlike { keep(whole, "whole-\(name)") }
    }

    func testTheTilesLookLikeOneDrawing() async throws {
        let chapter = F.wide()
        var looks = mixedLooks(chapter)
        for (id, look) in looks { looks[id] = QuestMapLook(mark: look.mark, title: look.title, icon: nil) }
        let shown = try await show(chapter, looks)
        let map = shown.map, scroll = shown.scroll

        func settle(_ what: String) async { await waitFor(what) { map.isSettled } }

        try compare(shown, chapter, "opened")
        // With the fade at the top, which lies over the map and so is not in the comparisons.
        keep(
            UIGraphicsImageRenderer(size: size).image { _ in
                shown.window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }, "window")
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + 137.3, y: scroll.contentOffset.y + 61.7)
        await settle("moved")
        try compare(shown, chapter, "moved")
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + 600, y: scroll.contentOffset.y)
        await settle("moved far")
        try compare(shown, chapter, "moved-far")
        scroll.zoomScale = 0.6
        await settle("zoomed")
        try compare(shown, chapter, "zoomed")
        shown.camera.showAll()
        await waitFor("all") { shown.camera.isFitted && map.isSettled }
        try compare(shown, chapter, "all")
        let far = chapter.quests[40]
        shown.camera.go(to: far.id, in: chapter.id)
        await waitFor("there") { map.isSettled && abs((shown.camera.place?.x ?? .infinity) - far.x) < 0.1 }
        try compare(shown, chapter, "there")
        for (name, selected) in [("selected", far.id), ("selected-next", chapter.quests[41].id)] {
            shown.model.selected = selected
            await waitFor(name) { map.drawing?.selected == selected && map.isSettled }
            try compare(shown, chapter, name)
        }
        // States change where the tiles are already drawn, also of the lines into the quests,
        // which are no longer faded.
        let done = chapter.quests.suffix(12).map(\.id)
        for id in done { shown.model.marks[id] = .done(unclaimed: true) }
        await waitFor("states") {
            map.drawing?.looks[done[done.count - 1]]?.mark == .done(unclaimed: true) && map.isSettled
        }
        try compare(shown, chapter, "states")
        shown.model.dark = true
        await waitFor("dark") { map.drawing?.palette.dark == true && map.isSettled }
        try compare(shown, chapter, "dark")
        // Names are only larger inside large quests, such as the first one close up.
        let first = chapter.quests[0]
        shown.camera.go(to: first.id, in: chapter.id)
        await waitFor("first") { map.isSettled && abs((shown.camera.place?.x ?? .infinity) - first.x) < 0.1 }
        shown.model.bigText = true
        await waitFor("large text") { map.drawing?.bigText == true && map.isSettled }
        try compare(shown, chapter, "large-text")
        XCTAssertLessThanOrEqual(map.tileCount, 80)
    }

    /// A picture that arrives late is drawn where its quest is.
    func testAnIconThatArrivesIsDrawn() async throws {
        var pictured = F.quest("middle", 0, 0, size: 2, shape: "gear", title: "有圖的任務")
        pictured["icon"] = "picture"
        let chapter = F.chapter([pictured, F.quest("beside", 3, 0, needs: ["middle"])])
        var looks = mixedLooks(chapter)
        for (id, look) in looks { looks[id] = QuestMapLook(mark: .open, title: look.title, icon: nil) }
        let shown = try await show(chapter, looks)
        shown.model.icons["picture"] = pictures[1]
        await waitFor("arrived") { shown.map.drawing?.looks.values.contains { $0.icon != nil } == true }
        await waitFor("drawn") { shown.map.isSettled }
        try compare(shown, chapter, "icon")
    }

    /// How long drawing the largest chapter takes. Printed and not judged: a slow simulator says
    /// little about a phone.
    func testTheTimeOfARedraw() async throws {
        let chapter = F.huge()
        let shown = try await show(chapter, mixedLooks(chapter))
        let map = shown.map, scroll = shown.scroll
        func report(_ what: String, _ seconds: [Double]) {
            let times = seconds.map { $0 * 1000 }.sorted()
            guard !times.isEmpty else { return }
            print(
                "quest map redraw, \(chapter.quests.count) quests, \(what): median \(times[times.count / 2]) ms, "
                    + "most \(times[times.count - 1]) ms, \(times.count) times")
        }
        /// The tiles drawn since the last report, the sharp ones and the overview apart.
        func reportTiles(_ what: String) {
            for (kind, isOverview) in [("sharp tiles", false), ("overview tiles", true)] {
                report("\(what), \(kind)", map.tileTimes.filter { $0.isOverview == isOverview }.map(\.seconds))
            }
            map.tileTimes = []
        }
        func time(_ work: () -> Void) -> Double {
            let began = CACurrentMediaTime()
            work()
            return CACurrentMediaTime() - began
        }
        for name in ["opened", "all"] {
            if name == "all" {
                shown.camera.showAll()
                await waitFor("all") { shown.camera.isFitted && map.isSettled }
            }
            // Everything on the screen at once, as when a chapter opens.
            map.tileTimes = []
            report("\(name), whole screen", (0..<6).map { _ in time { map.redrawScreen() } })
            await waitFor("drawn") { map.isSettled }
            reportTiles("\(name), whole screen")
        }
        shown.camera.zoomIn()
        await waitFor("close") { !shown.camera.isFitted && map.isSettled }
        // One frame of a drag: the scroll view moves about 20 points and one share is drawn.
        var steps: [Double] = []
        map.passTimes = []
        map.tileTimes = []
        for step in 0..<40 {
            let way: CGFloat = step < 20 ? 20 : -20
            steps.append(
                time {
                    scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + way, y: scroll.contentOffset.y + way / 2)
                    map.paint()
                })
        }
        report("one scroll step", steps)
        report("main thread held by one share while scrolling", map.passTimes)
        reportTiles("while scrolling")
        await waitFor("drawn") { map.isSettled }
        map.passTimes = []
        map.tileTimes = []
        scroll.zoomScale = 0.7
        await waitFor("zoomed") { map.isSettled }
        report("main thread held by one share after a zoom", map.passTimes)
        reportTiles("after a zoom")
        XCTAssertLessThanOrEqual(map.tileCount, 80)
    }
}
