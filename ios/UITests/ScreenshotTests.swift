import XCTest

final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // The screens of the design, on its own server and events, so that the two can be compared.

    @MainActor
    func testLightScreens() {
        screens("light")
    }

    @MainActor
    func testDarkScreens() {
        screens("dark", ["-dark"])
    }

    @MainActor
    func testLargeScreens() {
        screens("large", Self.largeText)
    }

    @MainActor
    func testLightStates() {
        states("light")
    }

    @MainActor
    func testDarkStates() {
        states("dark", ["-dark"])
    }

    @MainActor
    func testLargeStates() {
        states("large", Self.largeText)
    }

    @MainActor
    func testLightMap() {
        mapScreens("light")
    }

    @MainActor
    func testDarkMap() {
        mapScreens("dark", ["-dark"])
    }

    @MainActor
    func testLargeMap() {
        mapScreens("large", Self.largeText)
    }

    @MainActor
    func testLightNotifications() {
        noticeScreens("light")
    }

    @MainActor
    func testDarkNotifications() {
        noticeScreens("dark", ["-dark"])
    }

    @MainActor
    func testLargeNotifications() {
        noticeScreens("large", Self.largeText)
    }

    @MainActor
    func testLightQuests() {
        questScreens("light")
    }

    @MainActor
    func testDarkQuests() {
        questScreens("dark", ["-dark"])
    }

    @MainActor
    func testLargeQuests() {
        questScreens("large", Self.largeText)
    }

    /// From a phone without a server into the demo, through all of it and out again. Real buttons
    /// and screens, which the tests of the models do not reach.
    @MainActor
    func testTheWholeDemo() {
        demo("light")
    }

    @MainActor
    func testTheWholeDemoInTheDark() {
        demo("dark", ["-dark"])
    }

    @MainActor
    func testTheWholeDemoWithLargeText() {
        demo("large", Self.largeText)
    }

    @MainActor
    func testLightRanks() {
        ranks("light")
    }

    @MainActor
    func testDarkRanks() {
        ranks("dark", ["-dark"])
    }

    @MainActor
    func testLargeRanks() {
        ranks("large", Self.largeText)
    }

    /// The podium and the list behind it, on real sheets and with real fingers.
    @MainActor
    private func ranks(_ suffix: String, _ extra: [String] = []) {
        func room(_ flags: [String]) -> XCUIApplication {
            let app = launch(["-sample", "-design"] + flags + extra)
            let left = app.buttons["左邊的房間"].firstMatch
            XCTAssertTrue(left.waitForExistence(timeout: 20))
            left.tap()
            settle(app)
            return app
        }
        let app = room([])
        let podium = app.buttons["podium"].firstMatch
        XCTAssertTrue(podium.waitForExistence(timeout: 10))
        shoot(app, "shot-rank-room-\(suffix)")
        podium.tap()
        XCTAssertTrue(app.buttons["rank-week"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["rank-week"].firstMatch.isSelected)
        settle(app)
        shoot(app, "shot-rank-list-\(suffix)")
        // Pulled up a little, the first three are rows.
        let list = app.scrollViews.containing(.button, identifier: "Alex").firstMatch
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -60)))
        settle(app)
        shoot(app, "shot-rank-rows-\(suffix)")
        let alex = app.buttons["Alex"].firstMatch
        XCTAssertTrue(alex.exists)
        XCTAssertGreaterThan(alex.frame.width, 300, "still on the stage")
        app.buttons["rank-all"].firstMatch.tap()
        settle(app)
        XCTAssertLessThan(app.buttons["Alex"].firstMatch.frame.width, 200, "another range starts on the stage")
        app.buttons["Alex"].firstMatch.tap()
        settle(app)
        shoot(app, "shot-rank-all-\(suffix)")
        app.buttons["關閉"].firstMatch.tap()
        XCTAssertTrue(podium.waitForExistence(timeout: 5))

        let many = room(["-rank-many"])
        many.buttons["podium"].firstMatch.tap()
        XCTAssertTrue(many.buttons["rank-month"].firstMatch.waitForExistence(timeout: 5))
        many.buttons["rank-month"].firstMatch.tap()
        settle(many)
        shoot(many, "shot-rank-many-\(suffix)")

        let offline = room(["-offline"])
        shoot(offline, "shot-rank-room-offline-\(suffix)")
        offline.buttons["podium"].firstMatch.tap()
        XCTAssertTrue(element(offline, containing: "上次更新").waitForExistence(timeout: 5))
        settle(offline)
        shoot(offline, "shot-rank-offline-\(suffix)")

        let empty = room(["-rank-empty"])
        shoot(empty, "shot-rank-room-empty-\(suffix)")
        empty.buttons["podium"].firstMatch.tap()
        XCTAssertTrue(empty.staticTexts["還沒有人"].firstMatch.waitForExistence(timeout: 5))
        settle(empty)
        shoot(empty, "shot-rank-empty-\(suffix)")

        let old = room(["-rank-old"])
        XCTAssertFalse(old.buttons["podium"].firstMatch.exists)
        shoot(old, "shot-rank-room-old-\(suffix)")
    }

    @MainActor
    private func demo(_ suffix: String, _ extra: [String] = []) {
        // `-pair` starts a sample with no server.
        let app = launch(["-sample", "-pair"] + extra)
        let manual = app.buttons["輸入"].firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 20))
        allowCamera()
        shoot(app, "shot-demo-pair-\(suffix)")
        manual.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        shoot(app, "shot-demo-code-\(suffix)")
        app.buttons["先看看示範"].firstMatch.tap()

        XCTAssertTrue(element(app, containing: "在線 3").waitForExistence(timeout: 20))
        settle(app)
        shoot(app, "shot-demo-home-\(suffix)")
        openTab(app, "feed")
        XCTAssertTrue(element(app, containing: "新內容").waitForExistence(timeout: 10))
        settle(app)
        shoot(app, "shot-demo-feed-\(suffix)")
        openTab(app, "messages")
        let sam = element(app, containing: "Sam")
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        // Sam is on the other tabs too.
        XCTAssertTrue(app.buttons["新私訊"].firstMatch.waitForExistence(timeout: 5))
        shoot(app, "shot-demo-pm-\(suffix)")
        sam.tap()
        XCTAssertTrue(app.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(app)
        shoot(app, "shot-demo-chat-\(suffix)")
        app.buttons["返回"].firstMatch.tap()

        openTab(app, "map")
        XCTAssertTrue(app.buttons["回到自己"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["切換伺服器"].exists)
        // Sam walks, so the screen never comes to rest.
        Thread.sleep(forTimeInterval: 1)
        shoot(app, "shot-demo-map-\(suffix)")
        openTab(app, "quests")
        XCTAssertTrue(element(app, containing: "電線").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["切換伺服器"].exists)
        settle(app)
        shoot(app, "shot-demo-quest-\(suffix)")
        app.buttons["quest-chapters"].firstMatch.tap()
        let machines = app.buttons["chapter-D2"]
        XCTAssertTrue(machines.waitForExistence(timeout: 5))
        machines.tap()
        XCTAssertTrue(app.buttons["換章節"].firstMatch.waitForExistence(timeout: 5))
        settle(app)
        shoot(app, "shot-demo-quest-map-\(suffix)")

        app.buttons["離開示範"].firstMatch.tap()
        XCTAssertTrue(app.buttons["先看看示範"].firstMatch.waitForExistence(timeout: 10))
    }

    private static let largeText = [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
    ]

    /// The kinds of events that the design has no example of.
    @MainActor
    func testEveryKindOfEvent() {
        let app = launch(["-sample"])
        openTab(app, "feed")
        XCTAssertTrue(element(app, containing: "伺服器關閉").waitForExistence(timeout: 20))
        shoot(app, "shot-timeline-light")
    }

    @MainActor
    func testSwitchingTheAddressAsksFirst() {
        let app = launch(["-sample", "-switch"])
        let pair = app.buttons["配對"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 20))
        pair.tap()
        XCTAssertTrue(app.alerts["換成新的網址？"].waitForExistence(timeout: 10))
        settle(app)
        shoot(app, "shot-switch-address-light")
    }

    // `-long` is 60 older chats (rows 1 to 60) before the ten samples (rows 61 to 70).

    @MainActor
    func testNewEventsAreFollowedAtTheBottom() {
        let app = launch(["-sample", "-long", "-live"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        let live = row(app, 71)
        XCTAssertTrue(live.waitForExistence(timeout: 20))
        XCTAssertTrue(live.isHittable)
    }

    /// The keyboard goes while the app is left and is back at once, in the middle of connecting. It
    /// may go again by itself.
    @MainActor
    func testWhatCameWhileTheAppWasLeftIsInSight() {
        let app = launch(["-sample", "-long", "-away"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        app.textFields["compose"].tap()
        settle(app)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCUIDevice.shared.press(.home)
        // The system takes a few seconds to lay the app out without the keyboard.
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        // Asked about its rows at once, the app takes up to half a minute to come to the front.
        Thread.sleep(forTimeInterval: 4)
        let last = row(app, 72)
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        shoot(app, "shot-back")
        XCTAssertTrue(last.isHittable)
    }

    @MainActor
    func testAReaderFurtherUpIsNotPulledDown() {
        let app = launch(["-sample", "-long", "-live"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        app.swipeDown()
        app.swipeDown()
        // Longer than the sample takes to send its event.
        Thread.sleep(forTimeInterval: 10)
        let live = row(app, 71)
        XCTAssertTrue(live.exists)
        XCTAssertFalse(live.isHittable)
    }

    @MainActor
    func testLoadingEarlierKeepsThePlace() {
        let app = launch(["-sample", "-long"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        // Row 21 is the oldest of the first page of fifty. Scroll up until the page above arrives.
        let older = row(app, 15)
        for _ in 0..<15 where !older.waitForExistence(timeout: 2) {
            app.swipeDown(velocity: .slow)
        }
        Thread.sleep(forTimeInterval: 2)
        shoot(app, "shot-earlier")
        // The load starts with the top rows of the first page still under the header, so this
        // one is a few below them. Without keeping the place, the new page pushes it off screen.
        let kept = row(app, 23)
        XCTAssertTrue(kept.isHittable, "the view moved")
        XCTAssertLessThan(kept.frame.minY, app.frame.height / 2, "the view moved")
    }

    @MainActor
    private func openTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.buttons["tab-\(name)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20))
        tab.tap()
    }

    /// Rows are found by identifier: matching on the label asks the app about every row one by
    /// one, which takes longer than the test allows with this many.
    @MainActor
    private func row(_ app: XCUIApplication, _ seq: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "row-\(seq)").firstMatch
    }

    @MainActor
    private func screens(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design"] + extra

        let home = launch(design)
        XCTAssertTrue(element(home, containing: "在線 3").waitForExistence(timeout: 20))
        // The heads come in a moment after the people.
        settle(home)
        shoot(home, "shot-home-\(suffix)")
        openTab(home, "messages")
        let sam = element(home, containing: "Sam")
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        shoot(home, "shot-messages-\(suffix)")
        home.buttons["新私訊"].firstMatch.tap()
        XCTAssertTrue(home.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(home)
        shoot(home, "shot-new-message-\(suffix)")
        home.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        sam.tap()
        XCTAssertTrue(home.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(home)
        shoot(home, "shot-chat-\(suffix)")

        let feed = launch(design)
        openTab(feed, "feed")
        XCTAssertTrue(element(feed, containing: "新內容").waitForExistence(timeout: 20))
        settle(feed)
        shoot(feed, "shot-feed-\(suffix)")
        element(feed, containing: "在線 3").tap()
        XCTAssertTrue(element(feed, containing: "3 人在線").waitForExistence(timeout: 5))
        settle(feed)
        shoot(feed, "shot-players-\(suffix)")
        // The rows of the timeline are behind the list, so the last match is the one in it.
        let sams = feed.buttons.matching(NSPredicate(format: "label == %@", "Sam"))
        sams.element(boundBy: sams.count - 1).tap()
        let compose = feed.textFields["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        XCTAssertEqual(compose.value as? String, "/msg Sam ")
        settle(feed)
        shoot(feed, "shot-private-\(suffix)")

        let pairing = launch(["-sample", "-pair"] + extra)
        XCTAssertTrue(pairing.buttons["輸入"].firstMatch.waitForExistence(timeout: 20))
        allowCamera()
        shoot(pairing, "shot-scan-\(suffix)")
        pairing.buttons["輸入"].firstMatch.tap()
        XCTAssertTrue(pairing.textFields.firstMatch.waitForExistence(timeout: 5))
        shoot(pairing, "shot-code-\(suffix)")
    }

    @MainActor
    private func states(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design"] + extra

        let offline = launch(design + ["-offline"])
        XCTAssertTrue(element(offline, containing: "離線").waitForExistence(timeout: 20))
        settle(offline)
        shoot(offline, "shot-offline-home-\(suffix)")
        openTab(offline, "feed")
        settle(offline)
        shoot(offline, "shot-offline-feed-\(suffix)")

        let empty = launch(design + ["-empty"])
        openTab(empty, "feed")
        XCTAssertTrue(element(empty, containing: "還沒有動態").waitForExistence(timeout: 20))
        shoot(empty, "shot-empty-\(suffix)")

        let failing = launch(design + ["-fails"])
        write(failing, "等一下就上線")
        XCTAssertTrue(element(failing, containing: "再傳一次").waitForExistence(timeout: 10))
        hideKeyboard(failing)
        shoot(failing, "shot-failed-\(suffix)")

        let unknown = launch(design + ["-unknown"])
        write(unknown, "/msg Mia 明天一起玩嗎")
        XCTAssertTrue(element(unknown, containing: "找不到這個玩家").waitForExistence(timeout: 10))
        hideKeyboard(unknown)
        shoot(unknown, "shot-unknown-\(suffix)")

        let busy = launch(design + ["-busy"])
        write(busy, "等一下就上線")
        XCTAssertTrue(element(busy, containing: "訊息傳太快").waitForExistence(timeout: 10))
        shoot(busy, "shot-busy-\(suffix)")

        let repair = launch(design + ["-repair"])
        XCTAssertTrue(element(repair, containing: "需要重新配對").waitForExistence(timeout: 20))
        shoot(repair, "shot-repair-\(suffix)")

        let blocked = launch(design + ["-blocked"])
        XCTAssertTrue(element(blocked, containing: "不能使用這個伺服器").waitForExistence(timeout: 20))
        shoot(blocked, "shot-blocked-\(suffix)")
    }

    /// The twelve states of the map in the design.
    @MainActor
    private func mapScreens(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design", "-kai"] + extra
        func map(_ flags: [String] = []) -> XCUIApplication {
            let app = launch(design + flags)
            openTab(app, "map")
            return app
        }
        func button(_ app: XCUIApplication, _ label: String) -> XCUIElement {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), label)
            return button
        }
        func see(_ app: XCUIApplication, _ text: String) {
            XCTAssertTrue(element(app, containing: text).waitForExistence(timeout: 20), text)
        }
        func picture(_ app: XCUIApplication, _ state: String) {
            settle(app)
            shoot(app, "shot-map-\(state)-\(suffix)")
        }

        let app = map()
        _ = button(app, "找Sam")
        XCTAssertFalse(app.buttons["不要再跟著Sam"].exists)
        picture(app, "idle")
        button(app, "換地圖").tap()
        see(app, "Reawakening Sanctum")
        picture(app, "list")
        // Closes the sheet and stays on the same map.
        button(app, "主世界").tap()
        button(app, "找Sam").tap()
        button(app, "跟著Sam").tap()
        _ = button(app, "不要再跟著Sam")
        picture(app, "follow")
        button(app, "找Alex").tap()
        _ = button(app, "跟著Alex")
        XCTAssertEqual(app.buttons["換地圖"].value as? String, "The Aether")
        picture(app, "alex")

        let four = map(["-map-four"])
        button(four, "找Sam").tap()
        button(four, "跟著Sam").tap()
        _ = button(four, "不要再跟著Sam")
        _ = button(four, "找Mia")
        // Large text has room for three cells, so one of the four is counted there.
        XCTAssertEqual(four.buttons["全部玩家"].exists, suffix == "large")
        picture(four, "four")

        let many = map(["-map-many"])
        button(many, "找Sam").tap()
        button(many, "跟著Sam").tap()
        _ = button(many, "不要再跟著Sam")
        _ = button(many, "全部玩家")
        picture(many, "many")
        button(many, "全部玩家").tap()
        _ = button(many, "找Zoe")
        picture(many, "all")

        let load = map(["-map-load"])
        see(load, "載入地圖")
        picture(load, "load")
        // It gives up after 20 seconds, which a slow picture could have shown.
        see(load, "載入地圖")

        let none = map(["-map-none"])
        see(none, "沒有人在線")
        picture(none, "none")

        let stray = map(["-map-stray"])
        button(stray, "找Alex").tap()
        see(stray, "地圖上找不到Alex")
        picture(stray, "stray")

        let off = map(["-offline"])
        see(off, "連不上伺服器")
        _ = button(off, "再試一次")
        picture(off, "off")

        let noMap = map(["-map-nomap"])
        see(noMap, "這個伺服器沒有地圖")
        picture(noMap, "nomap")
    }

    /// The twelve states of the notifications in the design, and the wait after too many tests.
    @MainActor
    private func noticeScreens(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design", "-kai"] + extra
        func button(_ app: XCUIApplication, _ label: String) -> XCUIElement {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), label)
            return button
        }
        func see(_ app: XCUIApplication, _ text: String) {
            XCTAssertTrue(element(app, containing: text).waitForExistence(timeout: 20), text)
        }
        func picture(_ app: XCUIApplication, _ state: String) {
            settle(app)
            shoot(app, "shot-note-\(state)-\(suffix)")
        }
        /// The page of the notifications, through the bell in the room on the right.
        func open(_ flags: [String]) -> XCUIApplication {
            let app = launch(design + flags)
            button(app, "右邊的房間").tap()
            let bell = button(app, "通知")
            settle(app)
            bell.tap()
            return app
        }

        let setup = launch(design + ["-push-off"])
        button(setup, "右邊的房間").tap()
        let bell = button(setup, "通知")
        picture(setup, "room")
        // It exists in the other rooms as well, only out of sight.
        XCTAssertTrue(bell.isHittable)
        bell.tap()
        see(setup, "安裝Bark")
        XCTAssertFalse(button(setup, "送一則測試通知").isEnabled)
        picture(setup, "setup")

        let short = open(["-push-off", "-paste-short"])
        button(short, "送一則測試通知").tap()
        see(short, "Bark的網址不對")
        picture(short, "url")

        let fails = open(["-push-off", "-paste-address", "-test-fails"])
        button(fails, "送一則測試通知").tap()
        see(fails, "測試送不出去")
        picture(fails, "fail")

        let hangs = open(["-push-off", "-paste-address", "-test-hangs"])
        button(hangs, "送一則測試通知").tap()
        see(hangs, "正在送出")
        picture(hangs, "busy")

        let limited = open(["-push-off", "-paste-address", "-test-limited"])
        button(limited, "送一則測試通知").tap()
        see(limited, "秒後可以傳送")
        picture(limited, "wait")

        let row = open(["-test-limited"])
        button(row, "再送一次測試").tap()
        see(row, "秒後可以傳送")
        picture(row, "wait-on")

        let sent = open(["-push-off", "-paste-address"])
        button(sent, "送一則測試通知").tap()
        see(sent, "已送出")
        _ = button(sent, "收到了")
        picture(sent, "sent")

        let on = open([])
        _ = button(on, "換網址")
        XCTAssertTrue((button(on, "關注的玩家").value as? String ?? "").contains("Sam"))
        picture(on, "on")
        button(on, "關注的玩家").tap()
        see(on, "最近出現")
        see(on, "Noah")
        picture(on, "pick")
        button(on, "完成").tap()
        button(on, "關閉通知").tap()
        _ = button(on, "關閉All the Mons的通知")
        picture(on, "off")

        let nobody = open(["-push-empty"])
        _ = button(nobody, "換網址")
        XCTAssertEqual(button(nobody, "關注的玩家").value as? String ?? "", "")
        picture(nobody, "empty")

        let failed = launch(design + ["-push-failed"])
        let arrow = button(failed, "右邊的房間")
        let broken = "Bark的網址失效了"
        // The answer comes a moment after the screen.
        for _ in 0..<40 where arrow.value as? String != broken {
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertEqual(arrow.value as? String, broken)
        picture(failed, "alert")
        arrow.tap()
        let ringing = button(failed, "通知")
        settle(failed)
        ringing.tap()
        see(failed, broken)
        _ = button(failed, "送一則測試通知")
        picture(failed, "bad")

        pushScreens(suffix, extra)
    }

    /// The notifications of the iPhone, on an app that can be pushed.
    @MainActor
    private func pushScreens(_ suffix: String, _ extra: [String]) {
        let design = ["-sample", "-design", "-kai", "-push-native"] + extra
        let off = "iPhone的通知關著"
        func button(_ app: XCUIApplication, _ label: String) -> XCUIElement {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), label)
            return button
        }
        func see(_ app: XCUIApplication, _ text: String) {
            XCTAssertTrue(element(app, containing: text).waitForExistence(timeout: 20), text)
        }
        func picture(_ app: XCUIApplication, _ state: String) {
            settle(app)
            shoot(app, "shot-push-\(state)-\(suffix)")
        }
        func open(_ flags: [String]) -> XCUIApplication {
            let app = launch(design + flags)
            button(app, "右邊的房間").tap()
            let bell = button(app, "通知")
            settle(app)
            bell.tap()
            return app
        }

        let start = open(["-push-off"])
        XCTAssertTrue(button(start, "開啟通知").isHittable)
        picture(start, "off")

        let asking = open(["-push-off", "-perm-ask"])
        button(asking, "開啟通知").tap()
        see(asking, "正在開啟")
        picture(asking, "busy")

        let denied = open(["-push-off", "-perm-no"])
        see(denied, off)
        XCTAssertTrue(button(denied, "打開設定").isHittable)
        picture(denied, "deny")

        let fails = open(["-push-off", "-test-fails"])
        button(fails, "開啟通知").tap()
        see(fails, "測試送不出去")
        XCTAssertTrue(button(fails, "再試一次").isHittable)
        picture(fails, "fail")

        let on = open([])
        _ = button(on, "再送一次測試")
        XCTAssertFalse(on.buttons["換網址"].exists)
        picture(on, "on")
        button(on, "再送一次測試").tap()
        see(on, "已送出")
        picture(on, "sent")

        let bark = open(["-push-bark"])
        _ = button(bark, "改用iPhone通知")
        _ = button(bark, "換網址")
        picture(bark, "bark")

        let refused = open(["-push-bark", "-perm-no"])
        button(refused, "改用iPhone通知").tap()
        see(refused, off)
        _ = button(refused, "打開設定")
        picture(refused, "bark-deny")

        let paused = launch(design + ["-perm-no"])
        let arrow = button(paused, "右邊的房間")
        for _ in 0..<40 where arrow.value as? String != off {
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertEqual(arrow.value as? String, off)
        picture(paused, "home")
        arrow.tap()
        let bell = button(paused, "通知")
        picture(paused, "bell")
        bell.tap()
        see(paused, off)
        _ = button(paused, "打開設定")
        picture(paused, "paused")
    }

    /// The states of the quests in the design that `QuestMapPictureTests` does not draw, on a book
    /// made up to have them. On the way it goes where the buttons lead and back.
    @MainActor
    private func questScreens(_ suffix: String, _ extra: [String] = []) {
        func quests(_ flags: [String] = []) -> XCUIApplication {
            let app = launch(["-sample", "-design"] + flags + extra)
            openTab(app, "quests")
            return app
        }
        func see(_ app: XCUIApplication, _ text: String) {
            XCTAssertTrue(element(app, containing: text).waitForExistence(timeout: 20), text)
        }
        func button(_ app: XCUIApplication, _ text: String) -> XCUIElement {
            let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
            XCTAssertTrue(found.waitForExistence(timeout: 20), text)
            return found
        }
        func picture(_ app: XCUIApplication, _ state: String) {
            settle(app)
            shoot(app, "shot-q-\(state)-\(suffix)")
        }
        /// Rows out of sight do not exist yet.
        func reach(_ app: XCUIApplication, _ text: String) -> XCUIElement {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
            let bar = app.buttons["tab-quests"].frame.minY
            for _ in 0..<12 where !row.exists || row.frame.maxY > bar - 8 {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(row.exists, text)
            return row
        }
        func close(_ app: XCUIApplication) {
            button(app, "關閉").tap()
            settle(app)
        }
        /// By its id: the page under the list of chapters has rows with the same names.
        func pick(_ app: XCUIApplication, chapter: String) {
            let row = app.buttons["chapter-\(chapter)"]
            XCTAssertTrue(row.waitForExistence(timeout: 20), chapter)
            settle(app)
            row.tap()
            XCTAssertTrue(app.buttons["換章節"].waitForExistence(timeout: 5), chapter)
        }
        /// One of the quests that are still missing, which are on the map under them too.
        func follow(_ app: XCUIApplication, _ name: String? = nil) {
            var needs = app.buttons.matching(identifier: "quest-need")
            if let name { needs = needs.matching(NSPredicate(format: "label BEGINSWITH %@", name)) }
            XCTAssertTrue(needs.firstMatch.waitForExistence(timeout: 5), name ?? "a quest")
            needs.firstMatch.tap()
            settle(app)
        }
        /// Selects a quest on the map and opens it.
        func open(_ app: XCUIApplication, _ name: String) {
            let all = app.buttons["看全部"]
            if all.exists { all.tap() }
            settle(app)
            button(app, name).tap()
            let card = app.buttons["quest-card"]
            XCTAssertTrue(card.waitForExistence(timeout: 5), name)
            settle(app)
            XCTAssertTrue(card.label.hasPrefix(name), "\(card.label) instead of \(name)")
            card.tap()
            see(app, "在章節地圖上看")
        }

        let app = quests()
        see(app, "兩段式長距離輸送帶")
        picture(app, "home")
        reach(app, "獎勵還沒領").tap()
        _ = reach(app, "風箱")
        picture(app, "gift")
        reach(app, "機械工坊").tap()
        let clutch = reach(app, "切換軸")
        picture(app, "open")
        let place = clutch.frame.minY
        clutch.tap()
        see(app, "停下來")
        picture(app, "d-now")
        button(app, "在章節地圖上看").tap()
        XCTAssertTrue(app.buttons["quest-card"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["換章節"].value as? String, "機械工坊")
        picture(app, "tap")
        // Back on the list everything is as it was, and nothing is left of the map.
        button(app, "返回").tap()
        settle(app)
        XCTAssertFalse(app.buttons["換章節"].exists)
        XCTAssertTrue(clutch.isHittable)
        // Large text makes rows of different heights, which the lazy list only estimates above the
        // screen.
        let near = suffix == "large" ? 30.0 : 1
        XCTAssertEqual(clutch.frame.minY, place, accuracy: near)
        openTab(app, "home")
        openTab(app, "quests")
        settle(app)
        XCTAssertEqual(clutch.frame.minY, place, accuracy: near * 2)

        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        let chapters = app.buttons["quest-chapters"]
        XCTAssertTrue(chapters.waitForExistence(timeout: 5))
        chapters.tap()
        pick(app, chapter: "AA")
        for (name, state) in [
            ("兩段式長距離輸送帶", "d-half"), ("風箱", "d-reward"), ("歡迎", "d-long"), ("厚鐵片", "d-done"), ("辣味派", "d-both"),
            ("第一班車", "d-hide"), ("神秘的包裹", "d-secret"), ("沒有名稱", "d-noname"),
        ] {
            open(app, name)
            picture(app, state)
            close(app)
        }
        picture(app, "nonamed")
        open(app, "月台")
        picture(app, "d-lock")
        follow(app, "鋪好鐵道")
        see(app, "0/64")
        close(app)
        XCTAssertTrue(app.buttons["quest-card"].label.hasPrefix("鋪好鐵道"))
        // What this one needs is in another chapter, and the map goes along.
        open(app, "替車廂上色")
        picture(app, "d-half-locked")
        follow(app)
        close(app)
        XCTAssertEqual(app.buttons["換章節"].value as? String, "大型工廠")
        open(app, "自動化工廠")
        picture(app, "d-many")
        close(app)
        app.buttons["換章節"].tap()
        see(app, "農場與料理")
        picture(app, "list")

        let flat = quests(["-quests-flat"])
        see(flat, "可以開始")
        flat.buttons["quest-chapters"].tap()
        XCTAssertTrue(flat.buttons["chapter-A5"].waitForExistence(timeout: 5))
        picture(flat, "flat")
        pick(flat, chapter: "A5")
        XCTAssertEqual(flat.buttons["換章節"].value as? String, "沒有名稱")
        picture(flat, "noname")

        let load = quests(["-quests-load"])
        see(load, "載入任務")
        picture(load, "load")

        let none = quests(["-quests-none"])
        see(none, "這個伺服器沒有任務")
        picture(none, "none")

        let stuck = quests(["-quests-stuck"])
        see(stuck, "沒有任何能做的任務")
        picture(stuck, "stuck")

        let full = quests(["-quests-full"])
        see(full, "全部完成")
        picture(full, "full")
        button(full, "獎勵還沒領").tap()
        _ = button(full, "新手村")
        picture(full, "full-gift")

        let off = quests(["-offline"])
        see(off, "再試一次")
        picture(off, "off")
        off.buttons["quest-chapters"].tap()
        pick(off, chapter: "E1")
        see(off, "離線")
        picture(off, "offmap")
        // Never opened while there was a connection.
        off.buttons["看全部"].tap()
        settle(off)
        off.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "可以開始")).firstMatch.tap()
        XCTAssertTrue(off.buttons["quest-card"].waitForExistence(timeout: 5))
        off.buttons["quest-card"].tap()
        see(off, "連不上伺服器")
        picture(off, "d-off")
    }

    /// Sends a text from the feed.
    @MainActor
    private func write(_ app: XCUIApplication, _ text: String) {
        openTab(app, "feed")
        let compose = app.textFields["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        // The field stays off until the sample is connected.
        XCTAssertTrue(element(app, containing: "在線 3").waitForExistence(timeout: 20))
        compose.tap()
        settle(app)
        compose.typeText(text)
        app.buttons["傳送"].firstMatch.tap()
    }

    /// Dragging the list down hides the keyboard, and dragging it back up returns to the end.
    @MainActor
    private func hideKeyboard(_ app: XCUIApplication) {
        app.swipeDown()
        settle(app)
        app.swipeUp()
        settle(app)
    }

    /// Waits for animations, and for the tutorial with which a fresh simulator covers its keyboard.
    @MainActor
    private func settle(_ app: XCUIApplication) {
        let tutorial = app.buttons["Continue"]
        if tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    /// The scan page asks for the camera as soon as it is shown.
    @MainActor
    private func allowCamera() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for title in ["Allow", "允許", "OK", "好"] where system.buttons[title].waitForExistence(timeout: 1) {
            system.buttons[title].tap()
            return
        }
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func shoot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
