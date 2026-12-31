import Foundation
import MainfoKit

/// The server of the demo. It answers as a real one does, so that the screens of a real server show
/// it, and holds everything in memory: no request leaves the phone and nothing is written.
struct DemoServer: HTTPTransport {
    static let id = UUID(uuidString: "00000000-0000-4000-8000-0000000000de")!
    /// Only so that the screens do not ask for pairing. Nothing checks it.
    static let token = "demo"

    /// The one who looks at the demo, who is in the game like the others.
    static let me = player("Kai")
    static let online = [player("Alex"), player("Sam"), me]
    static let followed = [player("Sam"), player("Mia")]

    private static let kinds = ["msg", "mention", "follow", "death", "advancement", "quest"]

    private static let alexSkin = String(repeating: "a", count: 64)
    private static let samSkin = String(repeating: "b", count: 64)
    /// Faces of 8 by 8. Alex's is a file as mc-heads.net sent it, which the person allowed to use.
    static let alexHead = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAACXBIWXMAAA7EAAAOxAGVKw4bAAAA3UlEQVQYlVWPMUsCcRiHn//pdWJQeohGS1NjfQi3PkBtkd/BJieHEBqagkZvaRIhGos2h4O2XAyk5AZFTEqh9/TC7m2ooXumHzzwg8dEvVvlj2pjnYua8B/zNhgoQD47SYiPsAhAemPZJeVuEekOtm1jWVOiaJN8bs73+Bmrcvp76ZiAk+M74riAYwL4mtEJihjxPU3nXM4vr3nql9ku7RIuFlydxaxm76Qyzlp9mNnjdRTTbBxyUHZ56Hxyc7+i99IG8T1VEX3sD1VFElt8T434ngJk948SFWG3BcAPgdFjvkVdxEEAAAAASUVORK5CYII="
    )!
    /// Drawn for the demo and the tests.
    static let samHead = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAhElEQVR42mOMser5z4AHMMEYrz48wq9g2RQjhgktInAJGJsxxqrn/5l3K7DqNhGKYGB4s2/B/1+/fv2/VmHzX0PD5L+Ghgmc/2bfgv8sDAwMDHp6Vig6YfwjbgwMjG/2LYD74tObNwwMDAwMfCIItzBF5ZyDc55tu8LwbNsVOD8q5xwDACqFNNNd7DryAAAAAElFTkSuQmCC"
    )!
    static let heads = [alexSkin: alexHead, samSkin: samHead]

    /// Kept by the demo for as long as it runs.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var events: [ServerEvent] = []
        var streams: [AsyncThrowingStream<String, any Error>.Continuation] = []
        var push: [String: Any] = [:]
        /// How far Sam has walked.
        var step = 0
    }

    let server: SavedServer
    private let zh: Bool
    private let apple: AppleTopic?
    private let quests: MadeQuests
    private let state = State()
    private var report: @Sendable (Bool) async -> Void = { _ in }

    /// `apple` is what the app was built for, if it can be pushed.
    init(language: String, apple: AppleTopic? = nil, now: Date = Date()) {
        self.apple = apple
        zh = language.hasPrefix("zh")
        quests = DemoQuests.made(zh: zh)
        server = SavedServer(
            id: Self.id, name: zh ? "示範伺服器" : "Demo server",
            address: URL(string: "https://demo.invalid")!, player: Self.me)
        let alex = Self.online[0]
        let sam = Self.online[1]
        func event(
            _ seq: Int64, _ minutesAgo: Double, _ type: String, _ player: Player,
            _ more: [String: Any] = [:]
        ) -> ServerEvent {
            var fields = more
            fields["seq"] = seq
            fields["time"] = Int64((now.timeIntervalSince1970 - minutesAgo * 60) * 1000)
            fields["type"] = type
            fields["player"] = Self.fields(player)
            return Self.decode(ServerEvent.self, fields)
        }
        state.events = [
            event(1, 19, "join", alex),
            // The keys of the game, which the app translates as it does for a real server.
            event(
                2, 13, "advancement", alex,
                ["text": "Acquire Hardware", "key": "advancements.story.smelt_iron.title"]),
            event(
                3, 11, "death", sam,
                [
                    "text": "Sam was blown up by Creeper", "key": "death.attack.explosion.player",
                    "args": ["Sam", "Creeper"],
                ]),
            event(4, 8, "chat", sam, ["text": zh ? "等我撿東西" : "Wait, picking up my stuff"]),
            event(5, 3, "quest", alex, ["text": "First machine", "textZh": "第一台機器"]),
            event(
                6, 1, "msg", sam,
                ["text": zh ? "你要上線嗎" : "Coming online?", "to": Self.fields(Self.me)]),
        ]
        var push = Self.pushOff(apple)
        push["state"] = "on"
        if apple == nil {
            push["method"] = "bark"
            push["url"] = "https://api.day.app/AbCdEf123456"
        } else {
            push["method"] = "apns"
        }
        state.push = push.merging([
            "msg": true, "mention": true, "follow": true, "death": false, "advancement": false,
            "quest": false, "followed": Self.followed.map(Self.fields),
        ]) { _, new in new }
    }

    private static func pushOff(_ apple: AppleTopic?) -> [String: Any] {
        var push: [String: Any] = ["methods": ["bark"], "kinds": kinds, "state": "off"]
        if let apple {
            push["methods"] = ["bark", "apns"]
            push["apns"] = ["topic": apple.topic, "environment": apple.environment]
        }
        return push
    }

    /// What the demo starts with: the quest and the private message are news.
    var seed: Timeline {
        var timeline = Timeline()
        timeline.lastReadSeq = 4
        return timeline
    }

    var step: Int { state.lock.withLock { state.step } }
    func walked(to step: Int) { state.lock.withLock { state.step = step } }

    /// The same server for a connection that wants to hear whether it is up.
    func reporting(_ report: @escaping @Sendable (Bool) async -> Void) -> DemoServer {
        var copy = self
        copy.report = report
        return copy
    }

    static func player(_ name: String) -> Player {
        // The last digit chooses the color. These are the ones of the design.
        let number =
            switch name {
            case "Alex": 0
            case "Sam": 1
            case "Kai": 2
            case "Mia": 3
            case "Noah": 4
            case "Ivy": 5
            default: 9
            }
        return decode(
            Player.self, ["uuid": "00000000-0000-4000-8000-00000000000\(number)", "name": name])
    }

    /// The answer to `playtime` with these six, who are in the places of Alex, Sam, Mia, Kai, Noah
    /// and Ivy. Kai is the fourth of every list, to be seen below the podium.
    static func playTimes(_ players: [[String: Any]]) -> [String: Any] {
        /// Who, seconds at the controls, seconds away and, for some in `all`, seconds from before.
        func list(_ rows: [(Int, Int, Int, Int?)]) -> [[String: Any]] {
            rows.enumerated().map { place, row in
                var fields: [String: Any] = [
                    "rank": place + 1, "player": players[row.0], "active": row.1, "afk": row.2,
                ]
                fields["before"] = row.3
                return fields
            }
        }
        let (alex, sam, mia, kai, noah, ivy) = (0, 1, 2, 3, 4, 5)
        return [
            // The last 30 days, which hold the week and are in the month.
            "podium": list([
                (alex, 186_000, 22_000, nil), (sam, 171_000, 15_000, nil), (mia, 121_000, 9_000, nil),
            ]),
            "today": list([
                (alex, 11_400, 1_200, nil), (sam, 9_000, 600, nil), (mia, 7_500, 0, nil),
                (kai, 4_800, 900, nil), (noah, 2_400, 300, nil), (ivy, 1_500, 4_200, nil),
            ]),
            "week": list([
                (sam, 45_000, 4_000, nil), (alex, 41_000, 5_200, nil), (mia, 30_600, 1_800, nil),
                (kai, 22_800, 3_600, nil), (noah, 12_600, 900, nil), (ivy, 6_300, 16_200, nil),
            ]),
            "month": list([
                (alex, 192_000, 22_800, nil), (sam, 176_400, 15_600, nil), (mia, 124_200, 9_300, nil),
                (kai, 97_200, 15_000, nil), (noah, 54_000, 3_900, nil), (ivy, 28_800, 66_600, nil),
            ]),
            "all": list([
                (alex, 520_000, 61_000, 540_000), (mia, 330_000, 25_000, 520_000),
                (sam, 610_000, 52_000, nil), (kai, 270_000, 38_000, 260_000),
                (noah, 200_000, 12_000, nil), (ivy, 60_000, 150_000, 90_000),
            ]),
        ]
    }

    private static func fields(_ player: Player) -> [String: Any] {
        ["uuid": player.uuid.uuidString.lowercased(), "name": player.name]
    }

    /// The types of the package can only be made from what a server sends.
    private static func decode<Value: Decodable>(_: Value.Type, _ fields: [String: Any]) -> Value {
        try! JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private static func json(_ event: ServerEvent) -> String {
        String(decoding: try! JSONEncoder().encode(event), as: UTF8.self)
    }

    private static func reply(_ fields: [String: Any]) -> HTTPReply {
        HTTPReply(body: try! JSONSerialization.data(withJSONObject: fields), status: 200)
    }

    private static func query(_ request: URLRequest, _ name: String) -> Int64? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == name }?.value.flatMap(Int64.init)
    }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        let path = request.url?.path.components(separatedBy: "/api/v1/").last ?? ""
        let body =
            request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            ?? [:]
        if let answer = quests.answer(request.httpMethod ?? "", path, body) { return answer }
        switch (request.httpMethod ?? "", path) {
        case ("GET", "status"):
            return Self.reply([
                "server": ["id": Self.id.uuidString.lowercased(), "name": server.name],
                "online": Self.online.map(Self.fields),
            ])
        case ("GET", "events"):
            let before = Self.query(request, "before") ?? .max
            let page = state.lock.withLock { state.events.filter { $0.seq < before } }
                .suffix(Int(Self.query(request, "limit") ?? 50))
            let events = page.reversed().map(Self.json).joined(separator: ",")
            return HTTPReply(body: Data(#"{"events":[\#(events)]}"#.utf8), status: 200)
        case ("GET", "playtime"):
            let players = ["Alex", "Sam", "Mia", "Kai", "Noah", "Ivy"].map {
                Self.fields(Self.player($0))
            }
            return Self.reply(Self.playTimes(players))
        case ("GET", "skins"):
            return Self.reply([
                "skins": [
                    Self.online[0].uuid.uuidString: Self.alexSkin,
                    Self.online[1].uuid.uuidString: Self.samSkin,
                ]
            ])
        case ("POST", "chat"):
            say("chat", ["text": body["text"] ?? ""])
            return HTTPReply(body: Data(), status: 202)
        case ("POST", "msg"):
            let name = (body["to"] as? String ?? "").lowercased()
            guard let to = (Self.online + Self.followed).first(where: { $0.name.lowercased() == name })
            else {
                return HTTPReply(body: Data(#"{"error":"unknown_player"}"#.utf8), status: 404)
            }
            guard to.uuid != Self.me.uuid else {
                return HTTPReply(body: Data(#"{"error":"bad_request"}"#.utf8), status: 400)
            }
            say("msg", ["text": body["text"] ?? "", "to": Self.fields(to)])
            return HTTPReply(body: Data(), status: 202)
        case ("GET", "map"):
            let step = step
            let players = Self.online.map { player in
                let place = DemoMap.place(player.name, step: step)
                var fields = Self.fields(player)
                fields["map"] = DemoMap.id
                fields["x"] = place.x
                fields["y"] = 64
                fields["z"] = place.y
                return fields
            }
            return Self.reply([
                "maps": [["id": DemoMap.id, "name": zh ? "示範島" : "Demo Island"]], "players": players,
            ])
        case ("POST", "map/session"):
            return Self.reply(["cookie": "demo", "maxAge": 3600])
        case ("GET", "push"):
            return state.lock.withLock { Self.reply(state.push) }
        case ("PUT", "push"):
            state.lock.withLock {
                var push = state.push
                // As a real server, it never answers with the token or the key.
                for (key, value) in body where !["language", "token", "key"].contains(key) {
                    push[key] = value
                }
                push["state"] = "on"
                state.push = push
            }
            return HTTPReply(body: Data(), status: 204)
        case ("DELETE", "push"):
            state.lock.withLock { state.push = Self.pushOff(apple) }
            return HTTPReply(body: Data(), status: 204)
        case ("POST", "push/test"), ("DELETE", "device"):
            return HTTPReply(body: Data(), status: 204)
        default:
            return HTTPReply(body: Data(), status: 404)
        }
    }

    /// Adds what was said here and sends it back down the streams, as a real server does.
    private func say(_ type: String, _ more: [String: Any]) {
        state.lock.withLock {
            var fields = more
            fields["seq"] = (state.events.last?.seq ?? 0) + 1
            fields["time"] = Int64(Date().timeIntervalSince1970 * 1000)
            fields["type"] = type
            fields["player"] = Self.fields(Self.me)
            fields["source"] = "app"
            let event = Self.decode(ServerEvent.self, fields)
            state.events.append(event)
            for stream in state.streams { stream.yield("data: " + Self.json(event)) }
        }
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        let after = Self.query(request, "after") ?? 0
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        // Under one lock, so that nothing is said between the two and lost.
        state.lock.withLock {
            for event in state.events where event.seq > after {
                continuation.yield("data: " + Self.json(event))
            }
            state.streams.append(continuation)
        }
        await report(true)
        return stream
    }
}
