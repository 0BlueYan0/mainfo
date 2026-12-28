import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import MainfoKit
import Testing

private let home = UUID(uuidString: "3f2b8c1e-9a4d-4e7f-b0c2-5d6e7f8a9b0c")!

/// `apns-notification.json`, which the tests of the mod make again byte by byte.
private struct Sample {
    let key: NoticeKey
    var payload: [AnyHashable: Any]
    let content: [String: Any]

    init() throws {
        let file = try #require(
            JSONSerialization.jsonObject(with: Samples.data("apns-notification.json")) as? [String: Any])
        key = try #require(NoticeKey(bytes: Data(base64Encoded: file["key"] as? String ?? "") ?? Data()))
        payload = try #require(file["payload"] as? [String: Any])
        content = try #require(file["content"] as? [String: Any])
    }

    func open(_ payload: [AnyHashable: Any]? = nil) -> NoticeContent? {
        SealedNotice.open(payload ?? self.payload) { $0 == key.id ? (home, key) : nil }
    }
}

/// Seals any text as the mod does.
private func seal(_ text: String, with key: NoticeKey) throws -> [AnyHashable: Any] {
    let box = try AES.GCM.seal(
        Data(text.utf8), using: SymmetricKey(data: key.bytes), authenticating: Data(key.id.utf8))
    return ["k": key.id, "c": try #require(box.combined).base64EncodedString()]
}

struct NoticePayloadTests {
    @Test func theExampleOfTheModIsOpened() throws {
        let sample = try Sample()
        #expect(sample.key.id == sample.payload["k"] as? String)
        let notice = try #require(sample.open())
        #expect(notice.kind == .msg)
        #expect(notice.title == sample.content["title"] as? String)
        #expect(notice.body == sample.content["body"] as? String)
        #expect(notice.server == home)
        #expect(notice.player == UUID(uuidString: "b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405"))
        #expect(notice.skin == sample.content["skin"] as? String)
        #expect(notice.seq == 42)
    }

    @Test func oneChangedByteAnywhereKeepsItClosed() throws {
        let sample = try Sample()
        let sealed = try #require(Data(base64Encoded: sample.payload["c"] as? String ?? ""))
        // The nonce, the ciphertext and the tag.
        for at in [0, 11, 12, sealed.count / 2, sealed.count - 16, sealed.count - 1] {
            var changed = sealed
            changed[at] ^= 1
            var payload = sample.payload
            payload["c"] = changed.base64EncodedString()
            #expect(sample.open(payload) == nil, "byte \(at)")
        }
    }

    /// The name of the key is sealed in, so it cannot be swapped even for one that finds the key.
    @Test func anotherNameOfTheKeyKeepsItClosed() throws {
        let sample = try Sample()
        var payload = sample.payload
        payload["k"] = "0000000000000000"
        #expect(SealedNotice.open(payload) { _ in (home, sample.key) } == nil)
    }

    @Test func withoutTheKeyItStaysClosed() throws {
        let sample = try Sample()
        #expect(SealedNotice.open(sample.payload) { _ in nil } == nil)
        #expect(SealedNotice.open(sample.payload) { _ in (home, NoticeKey.make()) } == nil)
    }

    /// The owner of one server must not be able to speak for the players of another.
    @Test func aServerCannotSpeakForAnother() throws {
        let sample = try Sample()
        #expect(SealedNotice.open(sample.payload) { _ in (UUID(), sample.key) } == nil)
    }

    @Test func whatIsNotSealedIsNotOpened() throws {
        let sample = try Sample()
        let broken: [[AnyHashable: Any]] = [
            [:], ["k": sample.key.id], ["c": "AAAA"], ["k": 5, "c": 5],
            ["k": sample.key.id, "c": ""], ["k": sample.key.id, "c": "AAAA"],
            ["k": sample.key.id, "c": "not base64!"],
        ]
        for payload in broken { #expect(sample.open(payload) == nil, "\(payload)") }
    }

    @Test(arguments: [
        "", "[]", "{}", "null", #"{"type":"msg","title":"Alex","body":"hi"}"#,
        #"{"type":"msg","title":"Alex","server":"3f2b8c1e-9a4d-4e7f-b0c2-5d6e7f8a9b0c"}"#,
        #"{"type":"msg","body":"hi","server":"3f2b8c1e-9a4d-4e7f-b0c2-5d6e7f8a9b0c"}"#,
        #"{"title":"Alex","body":"hi","server":"3f2b8c1e-9a4d-4e7f-b0c2-5d6e7f8a9b0c"}"#,
        #"{"type":"msg","title":"Alex","body":"hi","server":"home"}"#,
    ])
    func contentWithoutWhatItTakesIsNotShown(text: String) throws {
        let sample = try Sample()
        #expect(sample.open(try seal(text, with: sample.key)) == nil)
    }

    @Test func whatCanBeMissingMayAlsoBeWrong() throws {
        let sample = try Sample()
        for rest in [
            "", #","player":null,"skin":null,"seq":null"#, #","player":"Alex","skin":"../8","seq":"x""#,
            #","player":7,"skin":7,"seq":1.5,"later":{}"#,
        ] {
            let text = #"{"type":"weather","title":"Alex","body":"hi","server":"\#(home)"\#(rest)}"#
            let notice = try #require(sample.open(try seal(text, with: sample.key)), "\(rest)")
            #expect(notice.kind == .other)
            #expect(notice.title == "Alex" && notice.body == "hi")
            #expect(notice.player == nil && notice.skin == nil && notice.seq == nil)
        }
    }

    @Test func everyKeyIsNewAndWhole() {
        let keys = (0..<20).map { _ in NoticeKey.make() }
        #expect(Set(keys.map(\.bytes)).count == 20)
        #expect(Set(keys.map(\.id)).count == 20)
        #expect(keys.allSatisfy { $0.bytes.count == 32 && $0.id.utf8.count == 16 })
        #expect(NoticeKey(bytes: Data(count: 31)) == nil)
        #expect(NoticeKey(bytes: Data(count: 33)) == nil)
    }

    @Test func keysAndTokensAreNeverPrinted() throws {
        let key = try Sample().key
        let address = AppleAddress(token: Data(repeating: 0xAB, count: 32), key: key)
        for value in [key as Any, address as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            let text = "\(value) \(String(reflecting: value)) \(dumped)"
            #expect(!text.contains("abab") && !text.contains("AAEC"), "\(text)")
            #expect(!text.contains("32 bytes"), "\(text)")
        }
    }
}
