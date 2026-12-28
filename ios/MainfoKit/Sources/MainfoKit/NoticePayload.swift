import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// What one server seals its notifications for this phone with. The printed and reflected forms
/// leave it out.
public struct NoticeKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let bytes: Data

    /// `nil` unless there are 32 bytes.
    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    public static func make() -> NoticeKey {
        SymmetricKey(size: .bits256).withUnsafeBytes { NoticeKey(bytes: Data($0))! }
    }

    /// The name a notification has for its key. It gives nothing of the key away.
    public var id: String { String(sha256(bytes).prefix(16)) }

    public var description: String { "NoticeKey" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Where the notifications of this phone go at Apple, and what only the phone can open them with.
/// The printed and reflected forms leave out both.
public struct AppleAddress: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// In lowercase hex.
    let token: String
    let key: NoticeKey

    public init(token: Data, key: NoticeKey) {
        self.token = hex(token)
        self.key = key
    }

    /// What a server that sends to this token answers with.
    public var tokenHash: String { sha256(Data(token.utf8)) }

    public var description: String { "AppleAddress" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// What a notification says, once it is opened.
public struct NoticeContent: Decodable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case msg, mention, join, death, advancement, quest, test
        /// A kind added after this version of the app.
        case other
    }

    public let kind: Kind
    public let title: String
    public let body: String
    /// `server.id`.
    public let server: UUID
    public let player: UUID?
    /// Only if it can be the code of a skin.
    public let skin: String?
    public let seq: Int64?

    private enum CodingKeys: CodingKey { case type, title, body, server, player, skin, seq }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try fields.decode(String.self, forKey: .type)) ?? .other
        title = try fields.decode(String.self, forKey: .title)
        body = try fields.decode(String.self, forKey: .body)
        server = try fields.decode(UUID.self, forKey: .server)
        // The text is worth showing without these.
        player = try? fields.decode(UUID.self, forKey: .player)
        skin = (try? fields.decode(String.self, forKey: .skin)).flatMap {
            SkinCode.isValid($0) ? $0 : nil
        }
        seq = try? fields.decode(Int64.self, forKey: .seq)
    }
}

/// A notification as Apple delivers it.
public enum SealedNotice {
    /// `find` has the key of a name and the server it was made for. `nil` for anything that is not
    /// from that server, whole and unchanged. Nobody else may be believed: Apple passes on whatever
    /// it gets, and the content decides whose chat a reply goes to.
    public static func open(
        _ payload: [AnyHashable: Any], find: (String) -> (server: UUID, key: NoticeKey)?
    ) -> NoticeContent? {
        guard let name = payload["k"] as? String, let text = payload["c"] as? String,
            let (server, key) = find(name), let sealed = Data(base64Encoded: text),
            let box = try? AES.GCM.SealedBox(combined: sealed),
            let plain = try? AES.GCM.open(
                box, using: SymmetricKey(data: key.bytes), authenticating: Data(name.utf8)),
            let content = try? JSONDecoder().decode(NoticeContent.self, from: plain),
            // One server must not speak for the players of another.
            content.server == server
        else { return nil }
        return content
    }
}

private func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}
