import CoreGraphics
import ImageIO
import MainfoKit
import UserNotifications
import XCTest

@testable import Mainfo

/// What the notification extension makes of a notification. The system only runs the extension on
/// a phone, so its work is tested in the app.
final class NoticeMakerTests: XCTestCase {
    private let server = "0d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a10"

    private func notice(_ type: String, player: Bool = true) throws -> NoticeContent {
        let who = player ? #","player":"\#(Fixtures.sam.uuid)""# : ""
        return try JSONDecoder().decode(
            NoticeContent.self,
            from: Data(
                #"{"type":"\#(type)","title":"Sam","body":"on my way","server":"\#(server)"\#(who)}"#.utf8))
    }

    /// As the system hands it over.
    private func delivered() -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Mainfo"
        content.body = "New notification"
        content.sound = .default
        content.userInfo = ["k": "name", "c": "sealed"]
        return content
    }

    private func made(_ notice: NoticeContent, head: Data?) async -> UNNotificationContent {
        let text = NoticeMaker.text(notice, over: delivered())
        return await withCheckedContinuation { continuation in
            NoticeMaker.finish(text, notice, head: head) {
                nonisolated(unsafe) let content = $0
                continuation.resume(returning: content)
            }
        }
    }

    private func head() throws -> Data {
        try XCTUnwrap(HeadPicture.enlarged(XCTUnwrap(HeadPicture.decode(SampleData.samHead))))
    }

    func testTheTextIsThatOfTheContent() throws {
        for (type, thread, category) in [
            ("msg", "\(server)/\(Fixtures.sam.uuid.uuidString.lowercased())", "msg"),
            ("mention", server, "mention"), ("join", server, ""), ("death", server, ""),
            ("test", server, ""), ("weather", server, ""),
        ] {
            let content = NoticeMaker.text(try notice(type), over: delivered())
            XCTAssertEqual(content.title, "Sam")
            XCTAssertEqual(content.body, "on my way")
            XCTAssertEqual(content.threadIdentifier, thread, type)
            XCTAssertEqual(content.categoryIdentifier, category, type)
            XCTAssertNotNil(content.sound)
            // A tap opens the sealed content again.
            XCTAssertEqual(content.userInfo["c"] as? String, "sealed")
        }
    }

    /// Without the other player there is nobody to answer.
    func testAMessageFromNobodyIsPlain() async throws {
        let notice = try notice("msg", player: false)
        let content = await made(notice, head: nil)
        XCTAssertEqual(content.body, "on my way")
        XCTAssertEqual(content.categoryIdentifier, "")
        XCTAssertEqual(content.threadIdentifier, server)
    }

    func testAConversationKeepsItsTextWithAndWithoutAHead() async throws {
        for type in ["msg", "mention"] {
            for picture in [try head(), nil] {
                let notice = try notice(type)
                let content = await made(notice, head: picture)
                XCTAssertEqual(content.title, "Sam")
                XCTAssertEqual(content.body, "on my way")
                XCTAssertEqual(content.categoryIdentifier, type)
                XCTAssertEqual(content.threadIdentifier, NoticeMaker.thread(notice))
                XCTAssertEqual(content.userInfo["c"] as? String, "sealed")
                XCTAssertTrue(content.attachments.isEmpty, "the head is that of the sender")
            }
        }
    }

    func testAnEventHasTheHeadAsItsPicture() async throws {
        for type in ["join", "death", "advancement", "quest"] {
            let with = await made(try notice(type), head: try head())
            XCTAssertEqual(with.attachments.count, 1, type)
            XCTAssertEqual(with.body, "on my way")
            let without = await made(try notice(type), head: nil)
            XCTAssertTrue(without.attachments.isEmpty)
            XCTAssertEqual(without.body, "on my way")
        }
    }

    func testTheHeadIsEnlargedWithSharpEdges() throws {
        let small = try XCTUnwrap(HeadPicture.decode(SampleData.samHead)).cgImage
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try head() as CFData, nil))
        let large = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([large.width, large.height], [128, 128])
        func pixels(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes {
                CGContext(
                    data: $0.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
        let (from, to) = (pixels(small), pixels(large))
        for y in 0..<128 {
            for x in 0..<128 {
                for part in 0..<4 {
                    let expected = Int(from[(y / 16 * 8 + x / 16) * 4 + part])
                    let found = Int(to[(y * 128 + x) * 4 + part])
                    // The PNG may name its colors a little differently.
                    guard abs(expected - found) <= 2 else {
                        return XCTFail("\(x),\(y): \(found), not \(expected)")
                    }
                }
            }
        }
    }

    /// The system never shows the name of a lone action, so the field has to say it.
    @MainActor
    func testOnlyTheFieldOfAPublicReplySaysWhereItGoes() throws {
        for category in NoticeReply.categories {
            let action = try XCTUnwrap(category.actions.first as? UNTextInputNotificationAction)
            let open = category.identifier == NoticeMaker.mentionCategory
            XCTAssertEqual(action.textInputPlaceholder, open ? action.title : "", category.identifier)
        }
        XCTAssertEqual(NoticeReply.categories.count, 2)
    }

    func testANotificationIsDeliveredOnce() {
        final class Got: @unchecked Sendable { var titles: [String] = [] }
        func content(_ title: String) -> UNNotificationContent {
            let content = UNMutableNotificationContent()
            content.title = title
            return content
        }
        for late in [true, false] {
            let got = Got()
            let delivery = NoticeDelivery()
            delivery.expire()
            delivery.begin(content("text")) { got.titles.append($0.title) }
            if late { delivery.expire() }
            delivery.deliver(content("whole"))
            delivery.expire()
            XCTAssertEqual(got.titles, [late ? "text" : "whole"])
        }
    }
}
