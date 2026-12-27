import Foundation
import WaypostKit

/// Quests that are made up here, and answered as a server answers them.
struct MadeQuests: Sendable {
    enum State: Sendable {
        /// With `gift` the reward is not taken yet.
        case done(gift: Bool)
        case half(Int, locked: Bool)
        case open, locked
    }

    struct Task: Sendable {
        let type: String
        let title: String?
        var have: Int64 = 0
        let max: Int64
        var icon: QuestArt?
    }

    struct Reward: Sendable {
        let type: String
        var title: String?
        var count: Int64?
        var icon: QuestArt?
    }

    struct Run: Sendable {
        let text: String
        var color: String?
    }

    struct Quest: Sendable {
        let id: String
        let title: String?
        let x, y: Double
        var size = 1.0
        var shape = "circle"
        var needs: [String] = []
        let state: State
        var icon: QuestArt?
        var tasks: [Task] = []
        var rewards: [Reward] = []
        var text: [[Run]] = []
        var repeats = false
        var isOptional = false
        var hidden: String?
    }

    struct Chapter: Sendable {
        let id: String
        let title: String?
        /// The title of its group, which is also its id.
        var group: String?
        let quests: [Quest]
    }

    let chapters: [Chapter]

    /// `nil` for what is not about quests.
    func answer(_ method: String, _ path: String, _ body: [String: Any]) -> HTTPReply? {
        switch (method, path) {
        case ("GET", "quests"): return Self.reply(book)
        case ("GET", "quests/state"): return Self.reply(state)
        case ("POST", "quests/icons"):
            var icons: [String: String] = [:]
            for name in body["icons"] as? [String] ?? [] {
                icons[name] = QuestArt(rawValue: name)?.png.base64EncodedString()
            }
            return Self.reply(["icons": icons])
        case ("GET", _) where path.hasPrefix("quests/chapter/"):
            guard let chapter = chapters.first(where: { path.hasSuffix("/" + $0.id) }) else {
                return HTTPReply(body: Data(#"{"error":"no_chapter"}"#.utf8), status: 404)
            }
            return Self.reply(Self.details(chapter))
        default: return nil
        }
    }

    private static func reply(_ fields: [String: Any]) -> HTTPReply {
        HTTPReply(body: json(fields), status: 200)
    }

    static func json(_ fields: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
    }

    var book: [String: Any] {
        var groups: [String] = []
        for case let group? in chapters.map(\.group) where !groups.contains(group) { groups.append(group) }
        return [
            "groups": groups.map { ["id": $0, "title": $0] },
            "chapters": chapters.map { chapter -> [String: Any] in
                var fields: [String: Any] = ["id": chapter.id, "quests": chapter.quests.map(Self.place)]
                fields["title"] = chapter.title
                fields["group"] = chapter.group
                return fields
            },
        ]
    }

    private static func place(_ quest: Quest) -> [String: Any] {
        var fields: [String: Any] = [
            "id": quest.id, "x": quest.x, "y": quest.y, "size": quest.size, "shape": quest.shape,
            "needs": quest.needs,
        ]
        fields["title"] = quest.title
        fields["icon"] = quest.icon?.name
        return fields
    }

    var state: [String: Any] {
        var done: [String] = []
        var unclaimed: [String] = []
        var open: [String] = []
        var half: [[String: Any]] = []
        for quest in chapters.flatMap(\.quests) {
            switch quest.state {
            case .done(let gift):
                done.append(quest.id)
                if gift { unclaimed.append(quest.id) }
            case .open: open.append(quest.id)
            case .half(let percent, let locked):
                half.append([
                    "id": quest.id, "percent": percent, "tasks": quest.tasks.map(\.have), "locked": locked,
                ])
            case .locked: break
            }
        }
        // Nothing here ever changes, so the tag does not either.
        return ["book": "made", "done": done, "unclaimed": unclaimed, "open": open, "half": half]
    }

    static func details(_ chapter: Chapter) -> [String: Any] {
        func about(_ quest: Quest) -> [String: Any] {
            var fields: [String: Any] = [
                "id": quest.id, "repeat": quest.repeats, "optional": quest.isOptional,
            ]
            fields["hidden"] = quest.hidden
            guard quest.hidden != "all" else { return fields }
            fields["tasks"] = quest.tasks.map { task -> [String: Any] in
                var fields: [String: Any] = ["type": task.type, "max": task.max]
                fields["title"] = task.title
                fields["icon"] = task.icon?.name
                return fields
            }
            fields["rewards"] = quest.rewards.map { reward -> [String: Any] in
                var fields: [String: Any] = ["type": reward.type]
                fields["title"] = reward.title
                fields["count"] = reward.count
                fields["icon"] = reward.icon?.name
                return fields
            }
            fields["text"] = quest.text.map { runs in
                [
                    "runs": runs.map { run -> [String: Any] in
                        var fields: [String: Any] = ["t": run.text]
                        fields["c"] = run.color
                        return fields
                    }
                ]
            }
            return fields
        }
        return ["id": chapter.id, "quests": chapter.quests.map(about)]
    }
}

/// The three chapters of the demo, as the design has them.
enum DemoQuests {
    static func made(zh: Bool) -> MadeQuests {
        typealias Quest = MadeQuests.Quest
        typealias Task = MadeQuests.Task
        typealias Reward = MadeQuests.Reward
        func say(_ en: String, _ zh_: String) -> String { zh ? zh_ : en }
        func crystal(_ count: Int64) -> Reward {
            Reward(type: "item", title: say("Crystal shard", "水晶碎片"), count: count, icon: .crystalBlue)
        }
        func copper(_ count: Int64) -> Reward {
            Reward(type: "item", title: say("Copper ingot", "銅錠"), count: count, icon: .ingotCopper)
        }
        func redstone(_ count: Int64) -> Reward {
            Reward(type: "item", title: say("Redstone", "紅石"), count: count, icon: .dustRed)
        }
        func xp(_ count: Int64) -> Reward { Reward(type: "xp", count: count) }
        /// A quest that asks for what it is named after.
        func quest(
            _ id: String, _ title: String, _ x: Double, _ y: Double, _ shape: String, _ size: Double,
            needs: [String] = [], _ state: MadeQuests.State, _ icon: QuestArt?, type: String = "item",
            have: Int64 = 0, _ max: Int64, _ rewards: [Reward] = [], optional: Bool = false
        ) -> Quest {
            Quest(
                id: id, title: title, x: x, y: y, size: size, shape: shape, needs: needs, state: state,
                icon: icon,
                tasks: [
                    Task(type: type, title: title, have: have, max: max, icon: type == "item" ? icon : nil)
                ],
                rewards: rewards, isOptional: optional)
        }
        let done = MadeQuests.State.done(gift: false)
        return MadeQuests(chapters: [
            MadeQuests.Chapter(
                id: "D1", title: say("First steps", "起步"),
                quests: [
                    quest("D11", say("Crafting table", "工作台"), 0, 0, "rsquare", 2, done, .gearCopper, 1, [crystal(2)]),
                    quest(
                        "D12", say("Iron age", "鐵器時代"), 2, 0, "hexagon", 1.25, needs: ["D11"], .done(gift: true), nil, 4,
                        [crystal(4)]),
                    quest(
                        "D13", say("First machine", "第一台機器"), 4, -0.5, "gear", 1.5, needs: ["D12"], done, .blockGrey, 4),
                    quest(
                        "D14", say("Auto furnace", "自動熔爐"), 5.5, 1, "square", 1, needs: ["D13"], .open, .blockGold, 16,
                        [crystal(16)]),
                    quest(
                        "D15", say("Storage", "儲存系統"), 4, 2.5, "diamond", 1.3, needs: ["D14"], .locked, nil, 1, [copper(8)]),
                    quest(
                        "D16", say("Jetpack", "噴射背包"), 2, 2.5, "heart", 1.5, needs: ["D15"], .locked, .blockPurple, 1,
                        [redstone(8)]),
                ]),
            MadeQuests.Chapter(
                id: "D2", title: say("Machines", "機器"),
                quests: [
                    quest("D21", say("Generator", "發電機"), 0, 0, "gear", 2, done, .gearGrey, 8, [redstone(2)]),
                    quest(
                        "D22", say("Cables", "電線"), 2, -1.5, "circle", 1, needs: ["D21"], .half(34, locked: false),
                        .bookBlue, have: 22, 64, [crystal(8)]),
                    quest("D23", say("Crusher", "粉碎機"), 2, 1.5, "gear", 1, needs: ["D21"], .open, .blockGrey, 16),
                    quest("D24", say("Alloy furnace", "合金爐"), 4, 1.5, "gear", 1.25, needs: ["D23"], .locked, nil, 8, [xp(8)]),
                    quest(
                        "D25", say("Diamond drill", "鑽石鑽頭"), 5.5, 0, "octagon", 1.5, needs: ["D24", "D22"], .locked,
                        .pickBlue, 1, [copper(2)]),
                    quest(
                        "D26", say("Solar panel", "太陽能板"), 4, -1.5, "hexagon", 1.25, needs: ["D22"], .locked,
                        .bookGreen, 4),
                ]),
            MadeQuests.Chapter(
                id: "D3", title: say("Journeys", "遠行"),
                quests: [
                    quest(
                        "D31", say("Nether portal", "地獄門"), 0, 0, "pentagon", 2, .open, .blockGold, type: "go", 1,
                        [xp(16)], optional: true),
                    quest(
                        "D32", say("Blaze rod", "烈焰桿"), 0, 2.5, "diamond", 1.3, needs: ["D31"], .locked, nil, 8, [xp(2)]),
                    quest(
                        "D33", say("Eye of ender", "終界之眼"), 2, 2.5, "circle", 1.25, needs: ["D32"], .locked,
                        .blockBlue, 1),
                    quest(
                        "D34", say("Ender dragon", "終界龍"), 4, 1.5, "octagon", 2, needs: ["D33"], .locked, nil, type: "kill",
                        1, [redstone(8)]),
                    quest("D35", say("Elytra", "鞘翅"), 4, -0.75, "heart", 1.25, needs: ["D34"], .locked, nil, 1, [xp(4)]),
                    quest(
                        "D36", say("Shulker box", "界伏盒"), 6, 1.5, "rsquare", 1, needs: ["D34"], .locked, .blockGrey,
                        16, [redstone(16)], optional: true),
                ]),
        ])
    }
}
