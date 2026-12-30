import Foundation
import MainfoKit

/// What stands in the way of a room. A widget shows a door then.
enum WidgetDoor: String, Codable, Sendable { case join, pairAgain, blocked }

/// What was last known of one server. It is written down, so it has no chat, no private message and
/// no name that is not shown.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// The hash of the token it was asked with. After pairing again it may be for another player.
    let pairing: String
    let me: Player
    var name: String
    /// Set while the server turns this phone away. Nothing else is known then.
    var refused: WidgetDoor?
    var offline = false
    /// When the server last answered.
    var fetched: Date?
    /// When it first did not since.
    var failing: Date?
    var online = 0
    var seats: [Player] = []
    /// Newest first. `nil` before the server has said any.
    var events: [ServerEvent]?
    /// Those of the names in `events` that are of a player.
    var names: Set<String> = []
    /// The skins of those on the seats.
    var skins: [UUID: String] = [:]
    var skinsAsked: Date?

    init(pairing: String, me: Player, name: String) {
        self.pairing = pairing
        self.me = me
        self.name = name
    }

    /// Three have a seat each. With more, the third seat is for how many do not fit.
    private static func seats(_ online: [Player]) -> [Player] {
        online.prefix(online.count > 3 ? 2 : 3).map {
            Player(uuid: $0.uuid, name: WidgetWords.clipped($0.name))
        }
    }

    mutating func refresh(_ status: ServerStatus, _ page: [ServerEvent]?) {
        name = status.server.name
        // Nobody sits there twice, whatever the server says.
        var seen: Set<UUID> = []
        let people = status.online.filter { seen.insert($0.uuid).inserted }
        online = people.count
        seats = Self.seats(people)
        var players = names.union(status.online.map(\.name))
        if let page {
            events = Self.latest(page, over: events ?? [])
            players.formUnion(page.flatMap { [$0.player?.name, $0.to?.name].compactMap(\.self) })
        }
        names = players.intersection((events ?? []).flatMap { $0.args ?? [] })
    }

    /// The two newest a widget tells of. What was kept goes on from where the page ends, as that may
    /// be nothing but chat.
    static func latest(_ page: [ServerEvent], over kept: [ServerEvent]) -> [ServerEvent] {
        // What is not older than the page would be on it. Only a server that was put back to a
        // backup has less, and there it never happened.
        let start = page.map(\.seq).min() ?? .max
        let told = page.filter(isTold).sorted { $0.seq > $1.seq }
        return Array((told + kept.filter { $0.seq < start }).prefix(2))
    }

    private static func isTold(_ event: ServerEvent) -> Bool {
        switch event.type {
        case .death, .advancement, .quest: event.text?.isEmpty == false
        case .serverStart, .serverStop: true
        case .join, .leave, .chat, .msg: false
        }
    }
}

/// What a widget draws at one moment. The faces come beside it.
struct WidgetPicture: Equatable, Sendable {
    /// As it is made, it is the room before anything is known.
    struct Room: Equatable, Sendable {
        var name = ""
        var me: Player?
        var offline = false
        /// `nil` if nobody knows.
        var online: Int?
        var seats: [Player] = []
        /// How many have no seat. The third one is for this number then.
        var more = 0
        /// Newest first, at most two. `nil` if nobody knows, which is not the same as none.
        var events: [WidgetLine]?
        /// When the server last answered, where that has to be said.
        var updated: String?
    }

    enum Scene: Equatable, Sendable {
        case door(WidgetDoor)
        case room(Room)
    }

    let scene: Scene
    /// The one a tap opens.
    let server: UUID?
    /// `zh-Hant` or `en`.
    let language: String

    /// `nil` just opens the app.
    var link: URL? {
        server.flatMap { URL(string: "mainfo://home?s=\($0.uuidString.lowercased())") }
    }

    /// For the list of widgets to add, where nobody is asked. The people and times of the design.
    static func sample(_ words: WidgetWords) -> WidgetPicture {
        // Built in, and a test makes it.
        let sample = try! JSONDecoder().decode(Sample.self, from: Data(Sample.json.utf8))
        let day = TimeZone(identifier: "UTC")!
        var room = Room()
        room.name = "All the Mons"
        room.seats = sample.online
        room.online = sample.online.count
        room.events = sample.events.map {
            words.line($0, players: [], at: Date(timeIntervalSince1970: 0), timeZone: day)
        }
        return WidgetPicture(scene: .room(room), server: nil, language: words.language)
    }

    private struct Sample: Decodable {
        let online: [Player]
        let events: [ServerEvent]

        /// The last digit chooses the color, as in `DemoServer`. 21:20 and 21:12 on the first of all days.
        static let json = #"""
            {"online": [
              {"uuid": "00000000-0000-4000-8000-000000000000", "name": "Alex"},
              {"uuid": "00000000-0000-4000-8000-000000000001", "name": "Sam"},
              {"uuid": "00000000-0000-4000-8000-000000000002", "name": "Kai"}],
             "events": [
              {"seq": 2, "time": 76800000, "type": "quest", "text": "First machine",
               "textZh": "第一台機器",
               "player": {"uuid": "00000000-0000-4000-8000-000000000000", "name": "Alex"}},
              {"seq": 1, "time": 76320000, "type": "death", "text": "Sam was blown up by Creeper",
               "key": "death.attack.explosion.player", "args": ["Sam", "Creeper"],
               "player": {"uuid": "00000000-0000-4000-8000-000000000001", "name": "Sam"}}]}
            """#
    }
}
