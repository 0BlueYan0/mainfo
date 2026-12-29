import XCTest

/// What a notification looks like once the code of the extension is done with it.
final class NoticeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAPrivateMessage() {
        // As in `protocol/samples/apns-notification.json`.
        show("message", saying: ["Alex", "晚上一起打王嗎"])
    }

    @MainActor
    func testAnEvent() {
        show("event", saying: ["Sam", "上線了"])
    }

    @MainActor
    func testAReplyFromTheNotification() {
        let banner = notify("message")
        reply(to: banner, "in ten minutes")
        // Sent: the banner goes, and no other one comes.
        XCTAssertTrue(banner.waitForNonExistence(timeout: 20))
        XCTAssertFalse(banner.waitForExistence(timeout: 5), banner.label)
    }

    /// The system never shows the name of the action, so the field has to say where this goes.
    @MainActor
    func testTheFieldSaysThatAReplyIsPublic() {
        openField(of: notify("mention"))
        shot("shot-reply-public")
        let words = "在聊天頻道回覆"
        let hint = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", words, words))
            .firstMatch
        XCTAssertTrue(hint.exists)
    }

    @MainActor
    func testAReplyThatIsNotSent() {
        reply(to: notify("message", ["-fails"]), "in ten minutes")
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let missed = board.descendants(matching: .any)
            .matching(identifier: "NotificationShortLookView")
            .matching(NSPredicate(format: "label CONTAINS %@", "沒有送出")).firstMatch
        XCTAssertTrue(missed.waitForExistence(timeout: 30))
        shot("shot-reply-missed")
        for word in ["給Alex的回覆沒有送出", "in ten minutes"] {
            XCTAssertTrue(missed.label.contains(word), missed.label)
        }
        missed.tap()
        expectDraft("in ten minutes", in: XCUIApplication())
        shot("shot-reply-draft")
    }

    @MainActor
    func testADarkDraft() {
        draft("dark", ["-dark"])
    }

    @MainActor
    func testALargeDraft() {
        draft(
            "large",
            ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
    }

    private static let chinese = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]

    @MainActor
    private func draft(_ name: String, _ arguments: [String]) {
        let app = XCUIApplication()
        app.launchArguments = ["-sample", "-design", "-reply-draft"] + arguments + Self.chinese
        app.launch()
        expectDraft("等我十分鐘", in: app)
        shot("shot-reply-draft-\(name)")
    }

    @MainActor
    private func expectDraft(_ text: String, in app: XCUIApplication) {
        let field = app.textFields["chat-compose"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertEqual(field.value as? String, text)
        XCTAssertTrue(app.descendants(matching: .any)["沒有送出"].firstMatch.exists)
    }

    /// Leaves the app and waits for its notification.
    @MainActor
    private func notify(_ kind: String, _ arguments: [String] = []) -> XCUIElement {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        app.launchArguments =
            ["-sample", "-design", "-notice", kind] + arguments + Self.chinese
        app.launch()
        // Asked for on the first launch only. The system is in English.
        let allow = board.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCUIDevice.shared.press(.home)
        let banner = board.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30))
        return banner
    }

    /// With one typing action, a long press brings the field and the keyboard.
    @MainActor
    private func openField(of banner: XCUIElement) {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        banner.press(forDuration: 1.5)
        // A new simulator teaches sliding over the keys first.
        let lesson = board.buttons["Continue"].firstMatch
        if lesson.waitForExistence(timeout: 4) { lesson.tap() }
        XCTAssertTrue(board.keyboards.firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    private func reply(to banner: XCUIElement, _ text: String) {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        openField(of: banner)
        let field =
            board.textFields.firstMatch.exists
            ? board.textFields.firstMatch : board.textViews.firstMatch
        if field.exists {
            field.tap()
            field.typeText(text)
        } else {
            board.typeText(text)
        }
        // The title is the app's, in its language.
        let send = board.buttons.matching(NSPredicate(format: "label IN %@", ["送出", "Send"]))
            .firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), board.debugDescription)
        send.tap()
    }

    @MainActor
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func show(_ kind: String, saying words: [String]) {
        let banner = notify(kind)
        // The head is drawn a moment after the banner.
        Thread.sleep(forTimeInterval: 1)
        shot("shot-notice-\(kind)")
        for word in words { XCTAssertTrue(banner.label.contains(word), banner.label) }
    }
}
