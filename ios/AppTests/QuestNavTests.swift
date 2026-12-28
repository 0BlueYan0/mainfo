import Foundation
import WaypostKit
import XCTest

@testable import Waypost

final class QuestNavTests: XCTestCase {
    /// On the list with some of it opened, as someone left it.
    private var opened: QuestNav {
        var nav = QuestNav()
        nav.showsAllHalf = true
        nav.showsUnclaimed = true
        nav.toggle("open-A1")
        return nav
    }

    private func decode<Value: Decodable>(_: Value.Type, _ fields: [String: Any]) -> Value {
        try! JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func quest(_ id: String) -> Quest {
        decode(Quest.self, ["id": id, "x": 0, "y": 0, "size": 1, "shape": "circle", "needs": [String]()])
    }

    private func chapter(_ id: String, _ quests: [Quest] = []) -> QuestChapter {
        decode(QuestChapter.self, ["id": id, "quests": [Any]()])
    }

    // MARK: Going and coming back

    func testFollowingWhatIsMissingFromTheListStaysOnTheList() {
        var nav = opened
        nav.read("A11")
        XCTAssertEqual(nav.sheet, .quest)
        nav.follow("B11", in: "B1")
        XCTAssertEqual(nav.reading, "B11")
        XCTAssertEqual(nav.sheet, .quest)
        XCTAssertNil(nav.chapter)
        nav.sheet = nil
        XCTAssertNil(nav.chapter)
        XCTAssertEqual(nav.showsAllHalf, true)
        XCTAssertTrue(nav.isOpen("open-A1"))
    }

    func testFollowingWhatIsMissingFromTheMapMovesTheMapUnderTheSheet() {
        var nav = opened
        nav.show("A1")
        nav.selected = "A11"
        nav.read("A11")
        nav.follow("A12", in: "A1")
        XCTAssertEqual(nav.chapter, "A1")
        XCTAssertEqual(nav.selected, "A12")
        nav.follow("B11", in: "B1")
        XCTAssertEqual(nav.chapter, "B1")
        XCTAssertEqual(nav.selected, "B11")
        XCTAssertEqual(nav.reading, "B11")
        XCTAssertEqual(nav.sheet, .quest)
    }

    func testTheChapterOfAQuestLeadsToItsPlaceAndBackToTheListAsItWas() {
        var nav = opened
        let before = nav
        nav.read("A11")
        nav.locate("A11", in: "A1")
        XCTAssertNil(nav.sheet)
        XCTAssertEqual(nav.chapter, "A1")
        XCTAssertEqual(nav.selected, "A11")
        nav.back()
        XCTAssertNil(nav.chapter)
        XCTAssertNil(nav.selected)
        XCTAssertNil(nav.sheet)
        XCTAssertEqual(nav.showsAllHalf, before.showsAllHalf)
        XCTAssertEqual(nav.showsUnclaimed, before.showsUnclaimed)
        XCTAssertTrue(nav.isOpen("open-A1"))
    }

    func testPickingAChapterForgetsTheSelectionUnlessItIsTheSame() {
        var nav = QuestNav()
        nav.sheet = .chapters
        nav.show("A1")
        XCTAssertNil(nav.sheet)
        nav.selected = "A11"
        nav.sheet = .chapters
        nav.show("A1")
        XCTAssertNil(nav.sheet)
        XCTAssertEqual(nav.selected, "A11")
        nav.show("B1")
        XCTAssertEqual(nav.chapter, "B1")
        XCTAssertNil(nav.selected)
    }

    func testWhatIsGoneFromTheBookIsLeft() {
        var nav = opened
        nav.show("A1")
        nav.selected = "A11"
        nav.read("A12")
        var same = nav
        same.keep(on: .ready, chapter: { _ in true }, quest: { _ in true })
        XCTAssertEqual(same, nav)
        var noQuests = nav
        noQuests.keep(on: .ready, chapter: { _ in true }, quest: { _ in false })
        XCTAssertEqual(noQuests.chapter, "A1")
        XCTAssertNil(noQuests.selected)
        XCTAssertNil(noQuests.sheet)
        nav.sheet = .chapters
        nav.keep(on: .ready, chapter: { _ in false }, quest: { _ in true })
        XCTAssertNil(nav.chapter)
        XCTAssertNil(nav.selected)
        XCTAssertEqual(nav.sheet, .chapters, "the list of chapters is still true")
    }

    func testNothingIsLeftWhileTheBookIsNotKnown() {
        var nav = opened
        nav.show("A1")
        nav.selected = "A11"
        nav.read("A11")
        let before = nav
        for page in [QuestModel.Page.loading, .offline] {
            nav.keep(on: page, chapter: { _ in false }, quest: { _ in false })
            XCTAssertEqual(nav, before, "\(page)")
        }
    }

    func testAServerWithoutQuestsClosesTheSheetAndKeepsThePlace() {
        for sheet in [QuestNav.Sheet.chapters, .quest] {
            var nav = opened
            nav.show("A1")
            nav.selected = "A11"
            nav.read("A11")
            nav.sheet = sheet
            var expected = nav
            expected.sheet = nil
            nav.keep(on: .none, chapter: { _ in false }, quest: { _ in false })
            XCTAssertEqual(nav, expected)
            XCTAssertEqual(nav.chapter, "A1")
            XCTAssertEqual(nav.selected, "A11")
        }
    }

    // MARK: What the lists show

    func testTheFurthestComeFirstAndTheRestKeepTheirOrder() {
        let entries = [("1", 20), ("2", 75), ("3", 20), ("4", 75), ("5", 0)].map {
            QuestHalfEntry(quest: quest($0.0), chapter: chapter("A1"), percent: $0.1)
        }
        XCTAssertEqual(QuestLists.ranked(entries).map(\.id), ["2", "4", "1", "3", "5"])
    }

    func testManyRewardsAreFoldedByChapter() {
        func list(_ count: Int) -> QuestList {
            QuestList(sections: [], count: count)
        }
        XCTAssertFalse(QuestLists.foldsByChapter(list(20)))
        XCTAssertTrue(QuestLists.foldsByChapter(list(21)))
    }

    // MARK: How far a task is

    private func tasks(_ most: [Int64]) -> [QuestTask] {
        most.map { decode(QuestTask.self, ["type": "item", "max": $0]) }
    }

    func testTheNumbersOfTheTasksStayWithinWhatIsAsked() {
        let counts = QuestCount.of(tasks([2, 12, 1]), progress: [1, 40, -3], isDone: false)
        XCTAssertEqual(counts.map(\.have), [1, 12, 0])
        XCTAssertEqual(counts.map(\.isMet), [false, true, false])
        XCTAssertEqual(counts.map(\.part), [0.5, 1, 0])
    }

    func testTasksAndProgressOfDifferentLengthsDoNotCrash() {
        XCTAssertEqual(QuestCount.of(tasks([2, 3]), progress: [1], isDone: false).map(\.have), [1, 0])
        XCTAssertEqual(QuestCount.of(tasks([2]), progress: [1, 5, 9], isDone: false).map(\.have), [1])
        XCTAssertEqual(QuestCount.of(tasks([2]), progress: nil, isDone: false).map(\.have), [0])
        XCTAssertEqual(QuestCount.of([], progress: [1], isDone: false).count, 0)
    }

    func testAFinishedQuestHasAllOfIt() {
        XCTAssertEqual(QuestCount.of(tasks([16, 1]), progress: nil, isDone: true).map(\.have), [16, 1])
    }

    func testATaskThatAsksForNothingIsNotDividedByZero() {
        let counts = QuestCount.of(tasks([0, -1]), progress: [0, 0], isDone: false)
        XCTAssertEqual(counts.map(\.part), [0, 0])
        XCTAssertEqual(counts.map(\.have), [0, 0])
    }
}
