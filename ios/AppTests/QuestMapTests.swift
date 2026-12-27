import Foundation
import WaypostKit
import XCTest

@testable import Waypost

// The geometry of the chapter map. Nothing here needs UIKit, so it also runs on Linux.

/// Chapters made up for the tests. The repository is public, so no pack's quests are in it.
enum QuestFixtures {
    static func quest(
        _ id: String, _ x: Double, _ y: Double, size: Double = 1, shape: String = "circle",
        title: String? = nil, needs: [String] = [], lines: [String]? = nil
    ) -> [String: Any] {
        var fields: [String: Any] = [
            "id": id, "x": x, "y": y, "size": size, "shape": shape, "needs": needs,
        ]
        fields["title"] = title
        fields["lines"] = lines
        return fields
    }

    static func link(_ id: String, to quest: String, _ x: Double, _ y: Double, size: Double = 1) -> [String: Any] {
        ["id": id, "quest": quest, "x": x, "y": y, "size": size, "shape": "square"]
    }

    static func chapter(
        _ quests: [[String: Any]], links: [[String: Any]] = [], id: String = "chapter"
    ) -> QuestChapter {
        let fields: [String: Any] = ["id": id, "quests": quests, "links": links]
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(QuestChapter.self, from: data)
    }

    /// Every shape in every state, ten rows of five, as the design's `q-shape`.
    static let shapeNames = ["圓形", "方形", "圓角方形", "菱形", "五邊形", "六邊形", "八邊形", "齒輪", "愛心", "不畫外框"]

    static func shapes() -> QuestChapter {
        var quests: [[String: Any]] = []
        for (row, shape) in QuestShape.allCases.enumerated() {
            for column in 0..<5 {
                quests.append(
                    quest(
                        "s\(row)-\(column)", Double(column) * 1.55, Double(row) * 1.3,
                        shape: shape.rawValue, title: shapeNames[row],
                        needs: column > 0 ? ["s\(row)-\(column - 1)"] : []))
            }
        }
        return chapter(quests, id: "shapes")
    }

    /// Rings of quests around a big one, spread over `width` by `height` units.
    static func grown(_ count: Int, width: Double, height: Double, id: String) -> QuestChapter {
        var quests = [quest("\(id)0", 0, 0, size: 3, shape: "gear", title: "起點")]
        let golden = Double.pi * (3 - 5.0.squareRoot())
        for index in 1..<max(count, 1) {
            let far = (Double(index) / Double(count)).squareRoot()
            let angle = Double(index) * golden
            quests.append(
                quest(
                    "\(id)\(index)", (cos(angle) * far * width / 2 * 2).rounded() / 2,
                    (sin(angle) * far * height / 2 * 2).rounded() / 2,
                    size: index % 17 == 0 ? 1.75 : 1, shape: "gear", title: "機器零件 \(index)",
                    needs: ["\(id)\(max(0, index - 13))"]))
        }
        return chapter(quests, id: id)
    }

    static func small() -> QuestChapter { grown(90, width: 24, height: 24, id: "small") }
    static func wide() -> QuestChapter { grown(192, width: 70, height: 26, id: "wide") }
    static func big() -> QuestChapter { grown(235, width: 46, height: 50, id: "big") }
    static func huge() -> QuestChapter { grown(407, width: 60, height: 60, id: "huge") }
}

final class QuestMapTests: XCTestCase {
    private typealias F = QuestFixtures

    private func scene(_ chapter: QuestChapter, linked: [String: Quest] = [:]) -> QuestMapScene {
        QuestMapScene(chapter: chapter, linked: linked)
    }

    private func viewport(_ scene: QuestMapScene, top: Double = 124, bottom: Double = 176) -> QuestViewport {
        QuestViewport(width: 390, height: 844, top: top, bottom: bottom, bounds: scene.bounds)
    }

    private func place(_ x: Double, _ y: Double, _ unit: Double) -> QuestPlace {
        QuestPlace(chapter: "chapter", x: x, y: y, unit: unit)
    }

    // MARK: Outlines

    private func points(_ commands: [SVGPath.Command]) -> [CGPoint] {
        commands.flatMap { command -> [CGPoint] in
            switch command {
            case .move(let point), .line(let point): [point]
            case .curve(let end, let first, let second): [first, second, end]
            case .close: []
            }
        }
    }

    func testEveryShapeButNoneHasAClosedOutlineAroundItsMiddle() {
        for shape in QuestShape.allCases {
            let commands = QuestOutline.commands(shape, radius: 100)
            XCTAssertEqual(commands.last, .close, "\(shape)")
            guard case .move = commands.first else { return XCTFail("\(shape)") }
            let all = points(commands)
            let xs = all.map { Double($0.x) }, ys = all.map { Double($0.y) }
            XCTAssertLessThan(xs.min()!, -60, "\(shape)")
            XCTAssertGreaterThan(xs.max()!, 60, "\(shape)")
            XCTAssertLessThan(ys.min()!, -40, "\(shape)")
            XCTAssertGreaterThan(ys.max()!, 60, "\(shape)")
            XCTAssertTrue(all.allSatisfy { abs($0.x) <= 150 && abs($0.y) <= 150 }, "\(shape)")
        }
    }

    func testOutlinesHaveTheCornersOfTheDesign() {
        func corners(_ shape: QuestShape) -> Int {
            QuestOutline.commands(shape, radius: 100).filter {
                if case .line = $0 { true } else { false }
            }.count + 1
        }
        XCTAssertEqual(corners(.diamond), 4)
        XCTAssertEqual(corners(.pentagon), 5)
        XCTAssertEqual(corners(.hexagon), 6)
        XCTAssertEqual(corners(.octagon), 8)
        XCTAssertEqual(corners(.gear), 32)
        // The point of the pentagon is on top, the one of the diamond to the right.
        XCTAssertEqual(points(QuestOutline.commands(.pentagon, radius: 100))[0].y, -105, accuracy: 0.01)
        XCTAssertEqual(points(QuestOutline.commands(.diamond, radius: 100))[0].x, 108, accuracy: 0.01)
        XCTAssertEqual(points(QuestOutline.commands(.square, radius: 100)).map { abs($0.x) }.max()!, 90, accuracy: 0.01)
        XCTAssertEqual(points(QuestOutline.commands(.rsquare, radius: 100)).map { abs($0.y) }.max()!, 92, accuracy: 0.01)
        XCTAssertEqual(points(QuestOutline.commands(.circle, radius: 100)).map { $0.x }.max()!, 100, accuracy: 0.01)
    }

    func testAnOutlineScalesWithItsRadius() {
        for shape in QuestShape.allCases {
            let one = points(QuestOutline.commands(shape, radius: 1))
            let ten = points(QuestOutline.commands(shape, radius: 10))
            XCTAssertEqual(one.count, ten.count)
            for (a, b) in zip(one, ten) {
                XCTAssertEqual(a.x * 10, b.x, accuracy: 0.001, "\(shape)")
                XCTAssertEqual(a.y * 10, b.y, accuracy: 0.001, "\(shape)")
            }
        }
    }

    // MARK: Sizes and thresholds

    func testIconsBadgesAndNamesStartAtTheirDiameters() {
        XCTAssertFalse(QuestNodeMetrics(radius: 12.9, shape: .circle, bigText: false).isBig)
        XCTAssertTrue(QuestNodeMetrics(radius: 13, shape: .circle, bigText: false).isBig)
        XCTAssertFalse(QuestNodeMetrics(radius: 39.9, shape: .circle, bigText: false).isNamed)
        XCTAssertTrue(QuestNodeMetrics(radius: 40, shape: .circle, bigText: false).isNamed)
    }

    func testTheSizesOfTheSpecPage() {
        let alone = QuestNodeMetrics(radius: 42, shape: .gear, bigText: false, named: false)
        XCTAssertFalse(alone.isNamed)
        XCTAssertEqual(alone.iconSize, 42 * 1.12, accuracy: 1e-9)
        XCTAssertEqual(alone.iconY, 0)
        let opened = QuestNodeMetrics(radius: 22, shape: .circle, bigText: false)
        XCTAssertEqual(opened.lineWidth, 1.98, accuracy: 0.001)
        XCTAssertEqual(opened.badgeRadius, 7.92, accuracy: 0.001)
        XCTAssertEqual(opened.iconSize, 22 * 1.12, accuracy: 0.001)
        let most = QuestNodeMetrics(radius: 62, shape: .circle, bigText: false)
        XCTAssertEqual(most.lineWidth, 3)
        XCTAssertEqual(most.badgeRadius, 15)
        XCTAssertEqual(most.nameSize, 12.5)
        XCTAssertEqual(most.iconSize, 62 * 0.8, accuracy: 0.001)
        XCTAssertEqual(most.iconY, -62 * 0.32, accuracy: 0.001)
        XCTAssertEqual(QuestNodeMetrics(radius: 200, shape: .circle, bigText: false).nameSize, 24)
        XCTAssertEqual(QuestNodeMetrics(radius: 62, shape: .circle, bigText: true).nameSize, 17)
        XCTAssertEqual(QuestNodeMetrics(radius: 4, shape: .circle, bigText: false).badgeRadius, 6)
        XCTAssertEqual(QuestNodeMetrics(radius: 22, shape: .none, bigText: false).iconSize, 22 * 1.7, accuracy: 0.001)
        XCTAssertEqual(QuestNodeMetrics(radius: 22, shape: .heart, bigText: false).iconY, -22 * 0.08, accuracy: 0.001)
    }

    // MARK: Names

    func testANameIsOnTwoLinesAtMost() {
        XCTAssertEqual(QuestText.wrap("黃銅漏斗", max: 8), ["黃銅漏斗"])
        XCTAssertEqual(QuestText.wrap("可調式鎖鏈傳動器", max: 5), ["可調式鎖鏈", "傳動器"])
        XCTAssertEqual(QuestText.wrap("一二三四五六七八九十甲乙丙", max: 4), ["一二三四", "五六七…"])
    }

    func testWordsStayWholeUnlessTheyAreTooLong() {
        XCTAssertEqual(QuestText.wrap("Brass Funnel", max: 4), ["Brass", "Funnel"])
        XCTAssertEqual(QuestText.wrap("Abcdefghijklmnop", max: 5.6).count, 2)
        XCTAssertEqual(QuestText.wrap("", max: 5), [])
        XCTAssertEqual(QuestText.wrap(String(repeating: "長", count: 100_000), max: 3).count, 2)
    }

    func testAQuestWithoutAPictureShowsItsFirstCharacter() {
        XCTAssertEqual(QuestText.initial("黃銅"), "黃")
        XCTAssertEqual(QuestText.initial("  Brass"), "B")
        XCTAssertEqual(QuestText.initial(""), "?")
        XCTAssertEqual(QuestText.initial(nil), "?")
    }

    // MARK: Scene

    func testLinesGoToNeedsThatAreInTheChapterOnly() {
        let chapter = F.chapter([
            F.quest("a", 0, 0),
            F.quest("b", 2, 0, needs: ["a", "a", "b", "gone"]),
            F.quest("c", 4, 0, needs: ["a", "b"], lines: ["b"]),
        ])
        let lines = scene(chapter).lines.map { "\($0.from)-\($0.to)" }
        XCTAssertEqual(lines, ["0-1", "1-2"])
    }

    func testALinkStandsForItsQuestAndHasItsOwnPlace() throws {
        let other = F.chapter([F.quest("far", 9, 9, size: 3, shape: "gear", needs: ["a"])], id: "other")
        let chapter = F.chapter(
            [F.quest("a", 0, 0), F.quest("b", 2, 0, needs: ["far"])],
            links: [F.link("l", to: "far", 4, 1, size: 2), F.link("m", to: "nowhere", 6, 1)])
        let scene = scene(chapter, linked: ["far": other.quests[0]])
        XCTAssertEqual(scene.nodes.map(\.quest), ["a", "b", "far"])
        XCTAssertEqual(scene.nodes[2], QuestMapScene.Node(quest: "far", x: 4, y: 1, size: 2, shape: .square))
        // Both ways, as the game draws them: to the link, and from it.
        XCTAssertEqual(scene.lines.map { "\($0.from)-\($0.to)" }, ["2-1", "0-2"])
    }

    func testAQuestShownTwiceHasLinesFromBothPlaces() {
        let chapter = F.chapter(
            [F.quest("a", 0, 0), F.quest("b", 2, 0, needs: ["a"])], links: [F.link("l", to: "a", 2, 2)])
        let scene = scene(chapter, linked: ["a": chapter.quests[0]])
        XCTAssertEqual(scene.lines.map { "\($0.from)-\($0.to)" }, ["0-1", "2-1"])
    }

    func testTheNumberOfLinesStopsAtAFixedPoint() {
        // 80 places of one quest and 80 quests that need it would be 6480 lines.
        let chapter = F.chapter(
            [F.quest("a", 0, 0)] + (0..<80).map { F.quest("q\($0)", Double($0), 2, needs: ["a"]) },
            links: (0..<80).map { F.link("l\($0)", to: "a", Double($0), 4) })
        let linked = ["a": chapter.quests[0]]
        let lines = scene(chapter, linked: linked).lines
        XCTAssertEqual(lines.count, QuestMapScene.mostLines)
        XCTAssertGreaterThanOrEqual(QuestMapScene.mostLines, 4000)
        XCTAssertEqual(lines, scene(chapter, linked: linked).lines)
        // Kept from the start of the book: the first quest has all its lines.
        XCTAssertEqual(lines.filter { $0.to == 1 }.count, 81)
        XCTAssertEqual(lines.first, QuestMapScene.Line(from: 0, to: 1))
    }

    func testBrokenNumbersDoNotBreakTheMap() {
        let chapter = F.chapter([
            F.quest("zero", 0, 0, size: 0), F.quest("less", 1, 1, size: -4),
            F.quest("far", 1e300, -1e300, size: 1e300),
        ])
        let scene = scene(chapter)
        XCTAssertEqual(scene.nodes.map(\.size), [1, 1, 100])
        XCTAssertEqual(scene.nodes[2].x, 100_000)
        XCTAssertEqual(scene.nodes[2].y, -100_000)
        XCTAssertEqual(QuestMapScene.sane(.nan, limit: 5), 0)
        XCTAssertEqual(QuestMapScene.sane(.infinity, limit: 5), 0)
        let viewport = viewport(scene)
        XCTAssertTrue(viewport.fit.unit.isFinite)
        XCTAssertGreaterThan(viewport.minUnit, 0)
    }

    func testAnEmptyChapterAndOneQuestAreFine() {
        for chapter in [F.chapter([]), F.chapter([F.quest("a", 3, 4)])] {
            let viewport = viewport(scene(chapter))
            XCTAssertEqual(viewport.fit.unit, 88)
            XCTAssertTrue(viewport.fit.x.isFinite && viewport.fit.y.isFinite)
        }
        XCTAssertNil(scene(F.chapter([])).aim { _ in .open })
        XCTAssertNil(scene(F.chapter([])).hit(x: 0, y: 0, unit: 47, selected: nil))
    }

    func testNoRoomAtAllStillGivesNumbers() {
        let scene = scene(F.shapes())
        let viewport = QuestViewport(width: 0, height: 0, top: 500, bottom: 500, bounds: scene.bounds)
        XCTAssertGreaterThan(viewport.fit.unit, 0)
        XCTAssertGreaterThan(viewport.minUnit, 0)
    }

    // MARK: Camera

    /// Every quest is inside the part that nothing covers.
    private func assertAllFit(_ chapter: QuestChapter, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let scene = scene(chapter)
        for (width, height, top, bottom) in [(390.0, 844.0, 124.0, 176.0), (375, 667, 124, 142), (440, 956, 172, 176)] {
            let viewport = QuestViewport(width: width, height: height, top: top, bottom: bottom, bounds: scene.bounds)
            let fit = viewport.fit
            XCTAssertGreaterThanOrEqual(fit.unit, viewport.minUnit, name, file: file, line: line)
            XCTAssertLessThanOrEqual(fit.unit, 88, name, file: file, line: line)
            XCTAssertEqual(viewport.clamped(fit), fit, name, file: file, line: line)
            for node in scene.nodes {
                let at = viewport.screen(node.x, node.y, from: fit)
                let half = node.size / 2 * fit.unit - 0.001
                XCTAssertGreaterThanOrEqual(at.x - half, 0, name, file: file, line: line)
                XCTAssertLessThanOrEqual(at.x + half, width, name, file: file, line: line)
                XCTAssertGreaterThanOrEqual(at.y - half, top, name, file: file, line: line)
                XCTAssertLessThanOrEqual(at.y + half, height - bottom, name, file: file, line: line)
            }
        }
    }

    func testShowingAllFitsEveryMadeUpChapter() {
        for chapter in [F.shapes(), F.small(), F.wide(), F.big(), F.huge()] {
            assertAllFit(chapter, chapter.id)
        }
    }

    /// The chapters of real packs, which may not go into the repository. `WAYPOST_CHAPTERS` names
    /// files of them, separated by `:`.
    func testShowingAllFitsTheRealChapters() throws {
        guard let paths = ProcessInfo.processInfo.environment["WAYPOST_CHAPTERS"] else {
            throw XCTSkip("WAYPOST_CHAPTERS is not set")
        }
        for path in paths.split(separator: ":") {
            let data = try Data(contentsOf: URL(fileURLWithPath: String(path)))
            let list = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for fields in list {
                let quests = try XCTUnwrap(fields["quests"] as? [[String: Any]])
                let chapter = F.chapter(quests)
                let scene = scene(chapter)
                assertAllFit(chapter, path.description)
                let viewport = viewport(scene)
                print(
                    "real chapter: \(scene.nodes.count) quests, \(scene.lines.count) lines, "
                        + "fit unit \(viewport.fit.unit), smallest \(viewport.minUnit)")
            }
        }
    }

    func testTheZoomStopsAtBothEnds() {
        let viewport = viewport(scene(F.huge()))
        XCTAssertEqual(viewport.minUnit, min(viewport.fit.unit, 40) * 0.9)
        XCTAssertEqual(viewport.clamped(place(0, 0, 1000)).unit, 132)
        XCTAssertEqual(viewport.clamped(place(0, 0, 0)).unit, viewport.minUnit)
        let out = viewport.clamped(place(1e9, -1e9, 47))
        XCTAssertEqual(out.x, viewport.bounds.maxX)
        XCTAssertEqual(out.y, viewport.bounds.minY)
    }

    func testTheOffsetOfTheScrollViewAndTheCameraAreTheSameThing() {
        let viewport = viewport(scene(F.wide()))
        let camera = place(3, -4, 71)
        let offset = viewport.offset(of: camera)
        let back = viewport.place(offsetX: offset.x, offsetY: offset.y, unit: 71, chapter: "chapter")
        XCTAssertEqual(back.x, 3, accuracy: 1e-9)
        XCTAssertEqual(back.y, -4, accuracy: 1e-9)
        // The camera looks at the middle of what is not covered.
        XCTAssertEqual(viewport.screen(3, -4, from: camera), CGPoint(x: 195, y: (124 + 844 - 176) / 2.0))
    }

    func testAFittedCameraIsTold() {
        let viewport = viewport(scene(F.wide()))
        XCTAssertTrue(viewport.isFitted(viewport.fit))
        XCTAssertFalse(viewport.isFitted(place(0, 0, 47)))
        XCTAssertFalse(viewport.isFitted(place(0, 0, viewport.fit.unit * 1.2)))
    }

    func testTheWayToAPlaceEasesOutAndEndsThere() {
        let from = place(0, 0, 10), to = place(10, 20, 40)
        XCTAssertEqual(QuestViewport.between(from, to, 0), from)
        XCTAssertEqual(QuestViewport.between(from, to, 1), to)
        let half = QuestViewport.between(from, to, 0.5)
        XCTAssertEqual(half.x, 8.75, accuracy: 1e-9)
        XCTAssertEqual(half.unit, 10 * pow(4, 0.875), accuracy: 1e-9)
    }

    // MARK: Where a chapter opens

    func testAChapterOpensAtWhatIsBeingDone() {
        let scene = scene(F.chapter([F.quest("a", 0, 0), F.quest("b", 2, 0), F.quest("c", 4, 0), F.quest("d", 6, 0)]))
        func aim(_ marks: [String: QuestMark]) -> String? {
            scene.aim { marks[$0] ?? .locked }.map { scene.nodes[$0].quest }
        }
        XCTAssertEqual(aim(["c": .half(percent: 10), "b": .open, "a": .done(unclaimed: true)]), "c")
        XCTAssertEqual(aim(["d": .open, "a": .done(unclaimed: true)]), "d")
        XCTAssertEqual(aim(["a": .done(unclaimed: false), "b": .done(unclaimed: true)]), "b")
        XCTAssertEqual(aim([:]), "a")
    }

    func testTheSavedPlaceOfThisChapterIsUsedIfItMakesSense() {
        let scene = scene(F.shapes())
        let viewport = viewport(scene)
        func opened(_ saved: QuestPlace?) -> QuestPlace {
            viewport.opening(saved, chapter: "shapes", scene: scene) { $0 == "s2-1" ? .open : .locked }
        }
        let aimed = QuestPlace(chapter: "shapes", x: 1.55, y: 2.6, unit: 47)
        XCTAssertEqual(opened(nil), aimed)
        let saved = QuestPlace(chapter: "shapes", x: 2, y: 3, unit: 60)
        XCTAssertEqual(opened(saved), saved)
        XCTAssertEqual(opened(QuestPlace(chapter: "other", x: 2, y: 3, unit: 60)), aimed)
        for broken in [(Double.nan, 3, 60.0), (2, .infinity, 60), (2, 3, 0), (2, 3, -1), (2, 3, 1e9), (500, 3, 60)] {
            XCTAssertEqual(
                opened(QuestPlace(chapter: "shapes", x: broken.0, y: broken.1, unit: broken.2)), aimed, "\(broken)")
        }
    }

    // MARK: Taps

    func testEveryShapeCanBeHit() {
        for shape in QuestShape.allCases {
            let scene = scene(F.chapter([F.quest("a", 1, 1, size: 2, shape: shape.rawValue)]))
            // At 47 points a unit the outline has a radius of 2 * 0.47 * 47 = 44.18.
            func hit(_ dx: Double) -> Double? { scene.hit(x: 1 + dx / 47, y: 1, unit: 47, selected: nil)?.outside }
            XCTAssertLessThanOrEqual(hit(0)!, 0, "\(shape)")
            XCTAssertLessThanOrEqual(hit(44)!, 0, "\(shape)")
            XCTAssertEqual(hit(54)!, 9.82, accuracy: 0.001, "\(shape)")
            let viewport = viewport(scene)
            let camera = place(1, 1, 47)
            let middle = viewport.screen(1, 1, from: camera)
            let near = viewport.tap(CGPoint(x: middle.x + 54, y: middle.y), in: scene, at: camera, selected: nil)
            XCTAssertEqual(near, QuestTap(move: nil, selected: "a"), "\(shape)")
            let far = viewport.tap(CGPoint(x: middle.x + 55, y: middle.y), in: scene, at: camera, selected: "a")
            XCTAssertEqual(far, QuestTap(move: nil, selected: nil), "\(shape)")
        }
    }

    func testTheUpperOfTwoQuestsOnEachOtherIsTaken() {
        // The smaller one is drawn later, so it is on top, wherever it is in the book.
        let scene = scene(F.chapter([F.quest("small", 0.2, 0, size: 1), F.quest("big", 0, 0, size: 3)]))
        XCTAssertEqual(scene.nodes[scene.hit(x: 0.1, y: 0, unit: 47, selected: nil)!.index].quest, "small")
        XCTAssertEqual(scene.paintOrder(selected: nil), [1, 0])
        // The selected one is drawn last.
        XCTAssertEqual(scene.paintOrder(selected: "big"), [0, 1])
        XCTAssertEqual(scene.nodes[scene.hit(x: 0.1, y: 0, unit: 47, selected: "big")!.index].quest, "big")
        let same = self.scene(F.chapter([F.quest("first", 0, 0), F.quest("second", 0, 0)]))
        XCTAssertEqual(same.hit(x: 0, y: 0, unit: 47, selected: nil)?.index, 1)
    }

    func testATapOnALinkSelectsItsQuest() {
        let chapter = F.chapter([F.quest("a", 0, 0)], links: [F.link("l", to: "a", 5, 0)])
        let scene = scene(chapter, linked: ["a": chapter.quests[0]])
        let viewport = viewport(scene)
        let camera = place(5, 0, 47)
        XCTAssertEqual(
            viewport.tap(viewport.screen(5, 0, from: camera), in: scene, at: camera, selected: nil).selected, "a")
    }

    func testZoomedOutATapZoomsInFirst() {
        let scene = scene(F.chapter([F.quest("a", 0, 0), F.quest("b", 30, 30)]))
        let viewport = viewport(scene)
        let camera = viewport.clamped(place(15, 15, 10))
        let middle = viewport.screen(0, 0, from: camera)
        func tap(_ dx: Double) -> QuestTap {
            viewport.tap(CGPoint(x: middle.x + dx, y: middle.y), in: scene, at: camera, selected: "old")
        }
        // On the quest: it is looked at and selected.
        XCTAssertEqual(tap(0), QuestTap(move: place(0, 0, 47), selected: "a"))
        // Near it: looked at, the selection stays.
        XCTAssertEqual(tap(25), QuestTap(move: place(0, 0, 47), selected: "old"))
        // Away from everything: the place of the finger is looked at.
        XCTAssertEqual(tap(100).selected, "old")
        XCTAssertEqual(tap(100).move!.x, 100 / camera.unit, accuracy: 1e-9)
        XCTAssertEqual(tap(100).move!.unit, 47)
        // From 24 points a unit on a tap selects at once.
        let close = place(0, 0, 24)
        XCTAssertNil(viewport.tap(viewport.screen(0, 0, from: close), in: scene, at: close, selected: nil).move)
    }

    // MARK: Going to a quest

    func testGoingWaitsForTheChapterOfTheQuest() {
        // This chapter only shows the quest "far" through a link.
        let other = F.chapter([F.quest("far", 9, 9)], id: "other")
        let here = scene(
            F.chapter([F.quest("a", 0, 0)], links: [F.link("l", to: "far", 4, 0)]), linked: ["far": other.quests[0]])
        XCTAssertEqual(here.go(to: "far", of: "other", showing: "chapter"), .wait)
        XCTAssertEqual(scene(other).go(to: "far", of: "other", showing: "other"), .to(0))
        // A link to it asked for in the chapter of the link is gone to.
        XCTAssertEqual(here.go(to: "far", of: "chapter", showing: "chapter"), .to(1))
        // The right chapter without the quest: nothing to wait for.
        XCTAssertEqual(here.go(to: "gone", of: "chapter", showing: "chapter"), .nothing)
    }

    func testOnlyTheLastRequestWaitsAndADragEndsIt() {
        var waiting = QuestMapWaiting()
        let first = QuestMapRequest.go(quest: "a", chapter: "one")
        waiting.asked(first, done: false)
        XCTAssertEqual(waiting.request, first)
        let second = QuestMapRequest.go(quest: "b", chapter: "two")
        waiting.asked(second, done: false)
        XCTAssertEqual(waiting.request, second)
        for later in [QuestMapRequest.showAll, .zoomIn, first] {
            waiting.asked(second, done: false)
            waiting.asked(later, done: true)
            XCTAssertNil(waiting.request)
        }
        waiting.asked(second, done: false)
        waiting.forget()
        XCTAssertNil(waiting.request)
    }

    // MARK: Tiles

    func testTheTilesCoveringAnAreaStartInTheMiddle() {
        let tiles = QuestTiles.covering(CGRect(x: -10, y: 0, width: 600, height: 800))
        XCTAssertEqual(Set(tiles.map(\.column)), [-1, 0, 1, 2])
        XCTAssertEqual(Set(tiles.map(\.row)), [0, 1, 2, 3])
        XCTAssertEqual(tiles.count, 16)
        XCTAssertEqual(tiles.first, QuestTile(column: 1, row: 1))
        XCTAssertEqual(QuestTiles.rect(QuestTile(column: -1, row: 2)), CGRect(x: -256, y: 512, width: 256, height: 256))
        // An edge that only touches the next tile does not ask for it.
        XCTAssertEqual(QuestTiles.covering(CGRect(x: 0, y: 0, width: 256, height: 256)).count, 1)
        XCTAssertEqual(QuestTiles.covering(.null), [])
    }

    func testAScreenNeedsABoundedNumberOfTiles() {
        for offset in stride(from: 0.0, to: 256, by: 17) {
            let screen = CGRect(x: offset, y: offset * 3, width: 430, height: 932)
            XCTAssertLessThanOrEqual(QuestTiles.covering(screen).count, 15)
            XCTAssertLessThanOrEqual(QuestTiles.covering(QuestTiles.around(screen)).count, 24)
        }
    }

    func testALevelDrawsWhatIsMissingAndDropsWhatIsFarAway() {
        var level = QuestTileLevel(unit: 47)
        let wanted = QuestTiles.covering(CGRect(x: 0, y: 0, width: 500, height: 500))
        XCTAssertEqual(level.missing(in: wanted), wanted)
        for tile in wanted { level.drawn(tile) }
        XCTAssertEqual(level.missing(in: wanted), [])
        level.invalidate(QuestTileChange(areas: [CGRect(x: 250, y: 10, width: 10, height: 10)], lines: []))
        XCTAssertEqual(Set(level.missing(in: wanted)), [QuestTile(column: 0, row: 0), QuestTile(column: 1, row: 0)])
        // Out of date, but still to be shown until the new one is there.
        XCTAssertEqual(level.held.count, 4)
        level.invalidateAll()
        XCTAssertEqual(level.missing(in: wanted).count, 4)
        let gone = level.evict(keeping: [QuestTile(column: 0, row: 0)])
        XCTAssertEqual(gone.count, 3)
        // What is let go of is not drawn again.
        XCTAssertEqual(level.outOfDate, [QuestTile(column: 0, row: 0)])
        XCTAssertEqual(level.held, [QuestTile(column: 0, row: 0)])
    }

    func testOnlyTheTilesOfWhatChangedAreOutOfDate() {
        // "a" far left, "b" needs it far right, "c" far below.
        let chapter = F.chapter([
            F.quest("a", 0, 0), F.quest("b", 30, 0, needs: ["a"]), F.quest("c", 0, 30),
        ])
        let map = scene(chapter)
        func tiles(_ change: QuestTileChange) -> Set<QuestTile> {
            let all = QuestTiles.covering(CGRect(x: -512, y: -512, width: 2560, height: 2560))
            return Set(all.filter { change.touches(QuestTiles.rect($0)) })
        }
        func tile(_ x: Double, _ y: Double) -> QuestTile {
            QuestTile(column: Int(floor((x - map.bounds.minX) * 47 / 256)), row: Int(floor((y - map.bounds.minY) * 47 / 256)))
        }
        let picture = tiles(QuestTiles.changed(map, unit: 47, quests: ["c"], linesInto: []))
        XCTAssertTrue(picture.contains(tile(0, 30)))
        XCTAssertFalse(picture.contains(tile(0, 0)))
        XCTAssertFalse(picture.contains(tile(30, 0)))
        // A selection or a state also colors the line into the quest, all along.
        let selected = tiles(QuestTiles.changed(map, unit: 47, quests: ["b"], linesInto: ["b"]))
        for x in stride(from: 0.0, through: 30, by: 1) { XCTAssertTrue(selected.contains(tile(x, 0)), "\(x)") }
        XCTAssertFalse(selected.contains(tile(0, 30)))
        // The ring of a selected quest reaches over the edge of its tile.
        let reach = QuestTiles.changed(map, unit: 47, quests: ["a"], linesInto: []).areas[0]
        XCTAssertGreaterThanOrEqual(reach.width / 2, QuestMapScene.radius(size: 1, unit: 47) * 1.2 + 9)
    }

    func testATileWithNothingInItIsNotDrawn() {
        let map = scene(F.chapter([F.quest("a", 0, 0), F.quest("b", 30, 30, needs: ["a"])]))
        XCTAssertFalse(QuestTiles.isBlank(QuestTile(column: 0, row: 0), of: map, unit: 47))
        XCTAssertTrue(QuestTiles.isBlank(QuestTile(column: 4, row: 0), of: map, unit: 47))
        // Only a line runs through here.
        XCTAssertFalse(QuestTiles.isBlank(QuestTile(column: 2, row: 2), of: map, unit: 47))
    }

    func testTheOverviewOfAnyChapterIsSmall() {
        for chapter in [F.small(), F.huge(), F.chapter([F.quest("a", -100_000, 0), F.quest("b", 100_000, 5)]), F.chapter([])] {
            let map = scene(chapter)
            let unit = QuestTiles.overviewUnit(map.bounds)
            XCTAssertGreaterThan(unit, 0)
            XCTAssertLessThanOrEqual(unit, 88)
            XCTAssertLessThanOrEqual(QuestTiles.covering(QuestTiles.overviewArea(map, unit: unit)).count, 36)
        }
    }

    func testZoomingFarOutAsksForNoMoreTilesThanAreHeld() {
        for (from, to) in [(132.0, 0.0018), (47, 1e-9)] {
            for far in [100_000.0, 1e300] {
                let map = scene(F.chapter([F.quest("a", -far, -far), F.quest("b", far, far, needs: ["a"])]))
                var level = QuestTileLevel(unit: from)
                let near = QuestTiles.covering(CGRect(x: 0, y: 0, width: 390, height: 844))
                for tile in near { level.drawn(tile) }
                // The screen as the old level counts it: wider by the ratio of the zooms.
                let seen = CGRect(x: -100, y: -100, width: 390 * from / to, height: 844 * from / to)
                XCTAssertEqual(level.held(in: seen), Set(near))
                XCTAssertEqual(level.held(in: CGRect(x: 1e12, y: 0, width: 1, height: 1)), [])
                let viewport = QuestViewport(width: 390, height: 844, top: 124, bottom: 176, bounds: map.bounds)
                XCTAssertGreaterThan(viewport.fit.unit, 0)
                XCTAssertLessThanOrEqual(
                    QuestTiles.covering(QuestTiles.overviewArea(map, unit: QuestTiles.overviewUnit(map.bounds))).count, 36)
            }
        }
    }

    func testAnAbsurdAreaDoesNotListAllItsTiles() {
        for width in [1e9, 1e300] {
            let tiles = QuestTiles.covering(CGRect(x: -width / 2, y: -width / 2, width: width, height: width))
            XCTAssertEqual(tiles.count, QuestTiles.mostAcross * QuestTiles.mostAcross)
        }
        XCTAssertEqual(QuestTiles.covering(CGRect(x: 0, y: 0, width: Double.infinity, height: 10)), [])
    }

    func testATileAmongThousandsOfLongLinesIsQuick() {
        let map = scene(
            F.chapter(
                [F.quest("a", -100_000, 0)]
                    + (0..<3999).map { F.quest("q\($0)", 100_000, Double($0 % 7), needs: ["a"]) }))
        XCTAssertEqual(map.lines.count, 3999)
        let began = Date()
        // Far below every line, so all of them are looked at.
        XCTAssertTrue(QuestTiles.isBlank(QuestTile(column: 500, row: 40), of: map, unit: 47))
        let took = Date().timeIntervalSince(began)
        print("quest tiles: one tile among \(map.lines.count) long lines took \(took * 1000) ms")
        XCTAssertLessThan(took, 0.1)
    }

    func testALineJustOutsideATileIsStillDrawnInIt() {
        // The line runs 2 points under the first row of tiles, and is wider than that.
        let y = 258.0 / 47 - 0.5
        let map = scene(
            F.chapter([F.quest("c", 0, 0), F.quest("a", 0, y), F.quest("b", 30, y, needs: ["a"])]))
        let tile = QuestTile(column: 3, row: 0)
        XCTAssertFalse(QuestTiles.isBlank(tile, of: map, unit: 47))
        let change = QuestTiles.changed(map, unit: 47, quests: ["b"], linesInto: ["b"])
        XCTAssertTrue(change.touches(QuestTiles.rect(tile)))
    }

    func testNoFurtherTileIsBegunThatWouldNotFitTheFrame() {
        // Another one like the longest so far would still be within the share of the frame.
        XCTAssertTrue(QuestTiles.startsAnother(after: 0.002, longest: 0.002, budget: 0.008))
        XCTAssertFalse(QuestTiles.startsAnother(after: 0.007, longest: 0.002, budget: 0.008))
        XCTAssertFalse(QuestTiles.startsAnother(after: 0.0075, longest: 0.0075, budget: 0.008))
        // Tests draw everything at once.
        XCTAssertTrue(QuestTiles.startsAnother(after: 10, longest: 1, budget: .infinity))
    }

    // MARK: Comparing pictures

    func testComparingPicturesCatchesASeamAndASmallOldDot() {
        let width = 256, height = 192
        let plain = [UInt8](repeating: 100, count: width * height * 4)
        func changed(_ pixels: [(Int, Int)], by amount: UInt8 = 60) -> [UInt8] {
            var other = plain
            for (x, y) in pixels { other[(y * width + x) * 4] += amount }
            return other
        }
        func alike(_ other: [UInt8]) -> Bool {
            QuestPixels.differences(plain, other, width: width).isAlike
        }
        XCTAssertTrue(alike(plain))
        // Edges rounded the other way: faint everywhere, or a few pixels here and there.
        XCTAssertTrue(alike(changed((0..<width).map { ($0, 50) }, by: 20)))
        XCTAssertTrue(alike(changed((0..<8).map { ($0 * 30, $0 * 20) })))
        XCTAssertFalse(alike(changed((0..<width).map { ($0, 50) })))
        XCTAssertFalse(alike(changed((0..<height).map { (64, $0) })))
        // A dot six pixels across, also where four blocks meet.
        for corner in [10, 61] {
            XCTAssertFalse(alike(changed((0..<36).map { (corner + $0 % 6, corner + $0 / 6) })), "\(corner)")
        }
    }

    // MARK: VoiceOver

    func testVoiceOverReadsFromTopToBottomAndLeftToRight() {
        let scene = scene(
            F.chapter([F.quest("c", 5, 1), F.quest("b", 2, 1), F.quest("a", 9, 0), F.quest("d", 0, 2)]))
        XCTAssertEqual(scene.readingOrder.map { scene.nodes[$0].quest }, ["a", "b", "c", "d"])
    }
}

/// How far apart two pictures of the same size are, as RGBA bytes.
enum QuestPixels {
    struct Differences {
        /// Pixels with a color off by more than a rounding of an edge.
        var total = 0
        /// The most of them in any square of 64 pixels, which a thin seam or a small dot fills
        /// long before it is much of the whole picture.
        var mostInABlock = 0
        var pixels = 0

        var share: Double { Double(total) / Double(max(1, pixels)) }
        var isAlike: Bool { share < 0.001 && mostInABlock <= 24 }
    }

    static func differences(_ a: [UInt8], _ b: [UInt8], width: Int) -> Differences {
        var found = Differences(pixels: a.count / 4)
        guard a.count == b.count, width > 0 else { return Differences(total: 1, mostInABlock: .max, pixels: 1) }
        // Counted in squares of 32, of which any four that touch make a square of 64.
        let columns = width / 32 + 1
        var small = [Int](repeating: 0, count: columns * (a.count / 4 / width / 32 + 1))
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for pixel in 0..<a.count / 4 {
                    let at = pixel * 4
                    guard abs(Int(a[at]) - Int(b[at])) > 24 || abs(Int(a[at + 1]) - Int(b[at + 1])) > 24
                        || abs(Int(a[at + 2]) - Int(b[at + 2])) > 24
                    else { continue }
                    found.total += 1
                    small[pixel / width / 32 * columns + pixel % width / 32] += 1
                }
            }
        }
        let rows = small.count / columns
        for row in 0..<rows {
            for column in 0..<columns {
                var sum = 0
                for y in row..<min(rows, row + 2) {
                    for x in column..<min(columns, column + 2) { sum += small[y * columns + x] }
                }
                found.mostInABlock = max(found.mostInABlock, sum)
            }
        }
        return found
    }
}
