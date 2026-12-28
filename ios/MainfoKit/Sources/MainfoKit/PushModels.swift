import Foundation

public enum PushState: String, Decodable, Sendable {
    case off, on
    /// The notification service no longer knows the address.
    case failed
}

/// What a device is notified about. The defaults are those of the design.
public struct PushSettings: Codable, Hashable, Sendable {
    public var msg: Bool
    public var mention: Bool
    public var follow: Bool
    public var death: Bool
    public var advancement: Bool
    public var quest: Bool
    public var followed: [Player]

    public init(
        msg: Bool = true, mention: Bool = true, follow: Bool = true, death: Bool = false,
        advancement: Bool = false, quest: Bool = false, followed: [Player] = []
    ) {
        self.msg = msg
        self.mention = mention
        self.follow = follow
        self.death = death
        self.advancement = advancement
        self.quest = quest
        self.followed = followed
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        msg = try fields.decode(Bool.self, forKey: .msg)
        mention = try fields.decode(Bool.self, forKey: .mention)
        follow = try fields.decode(Bool.self, forKey: .follow)
        death = try fields.decode(Bool.self, forKey: .death)
        advancement = try fields.decode(Bool.self, forKey: .advancement)
        // A mod from before there were quests does not have it.
        quest = try fields.decodeIfPresent(Bool.self, forKey: .quest) ?? false
        followed = try fields.decode([Player].self, forKey: .followed)
    }
}

/// The app a server can reach through Apple, and which of the two services of Apple it uses.
public struct AppleTopic: Decodable, Equatable, Sendable {
    /// The bundle id.
    public let topic: String
    /// `production` or `sandbox`.
    public let environment: String

    public init(topic: String, environment: String) {
        self.topic = topic
        self.environment = environment
    }
}

/// The printed and reflected forms leave out the address, which lets anyone send to the phone.
public struct PushStatus: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The ways this server can send. Apps leave out those they do not know.
    public let methods: [String]
    /// Whether the server can tell about finished quests.
    public let knowsQuests: Bool
    public let state: PushState
    /// The way in use, `bark` or `apns`. Left out while notifications are off.
    public let method: String?
    public let url: String?
    /// Only from a server that can send through Apple.
    public let apple: AppleTopic?
    /// Which token of Apple the server sends to.
    public let tokenHash: String?
    /// The defaults while notifications are off, as the server has none then.
    public let settings: PushSettings

    private enum CodingKeys: CodingKey { case methods, kinds, state, method, url, apns, tokenHash }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        methods = try fields.decode([String].self, forKey: .methods)
        knowsQuests =
            try fields.decodeIfPresent([String].self, forKey: .kinds)?.contains("quest") ?? false
        state = try fields.decode(PushState.self, forKey: .state)
        method = try fields.decodeIfPresent(String.self, forKey: .method)
        url = try fields.decodeIfPresent(String.self, forKey: .url)
        apple = try? fields.decode(AppleTopic.self, forKey: .apns)
        tokenHash = try fields.decodeIfPresent(String.self, forKey: .tokenHash)
        settings = state == .off ? PushSettings() : try PushSettings(from: decoder)
    }

    public var description: String { "PushStatus(state: \(state), methods: \(methods))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["methods": methods, "state": state, "settings": settings])
    }
}

/// The body of a new set of settings, or of a test, which has none.
struct PushRequest: Encodable {
    /// Without an address the server keeps the one it has.
    enum Way {
        case bark(url: String?)
        case apple(AppleAddress?)
    }

    let way: Way
    let language: String
    let settings: PushSettings?

    private enum CodingKeys: CodingKey { case method, url, token, key, language }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        // An address that is not given is left out, not null.
        switch way {
        case .bark(let url):
            try fields.encode("bark", forKey: .method)
            try fields.encodeIfPresent(url, forKey: .url)
        case .apple(let address):
            try fields.encode("apns", forKey: .method)
            try fields.encodeIfPresent(address?.token, forKey: .token)
            try fields.encodeIfPresent(address?.key.bytes.base64EncodedString(), forKey: .key)
        }
        try fields.encode(language, forKey: .language)
        try settings?.encode(to: encoder)
    }
}
