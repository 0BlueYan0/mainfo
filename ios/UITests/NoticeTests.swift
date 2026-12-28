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
    private func show(_ kind: String, saying words: [String]) {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        app.launchArguments = [
            "-sample", "-notice", kind, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
        ]
        app.launch()
        // Asked for on the first launch only. The system is in English.
        let allow = board.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCUIDevice.shared.press(.home)
        let banner = board.descendants(matching: .any)["NotificationShortLookView"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30))
        // The head is drawn a moment after the banner.
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "shot-notice-\(kind)"
        attachment.lifetime = .keepAlways
        add(attachment)
        for word in words { XCTAssertTrue(banner.label.contains(word), banner.label) }
    }
}
