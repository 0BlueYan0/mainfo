#if DEBUG
import Foundation
import WaypostKit

/// The quests of `-sample -design`: a book made up to have every state of the design.
enum SampleQuests {
    private typealias Quest = MadeQuests.Quest
    private typealias Task = MadeQuests.Task
    private typealias Reward = MadeQuests.Reward
    private typealias Run = MadeQuests.Run

    private static let done = MadeQuests.State.done(gift: false)

    static let main = MadeQuests(chapters: [
        machines,
        grown("B1", "第一天", group: "主線任務", 42, done: 38, gifts: 1, open: 1),
        grown("B2", "深海", group: "主線任務", 24, done: 6, gifts: 2, half: 2, open: 4, shape: "hexagon"),
        grown("B3", "天空群島", group: "主線任務", 36, open: 1, shape: "diamond"),
        grown("C1", "礦業", group: "科技", 60, done: 22, gifts: 3, half: 1, open: 9, shape: "octagon"),
        factory,
        grown("C3", "擴展與進階的能源網路", group: "科技", 56, done: 3, open: 6, shape: "square"),
        grown("C4", "長途列車", group: "科技", 52, done: 10, gifts: 1, half: 2, open: 15, shape: "rsquare"),
        grown("E1", "星光", group: "魔法", 120, done: 18, half: 1, open: 20, shape: "pentagon"),
        grown("E2", "符文與卷軸", group: "魔法", 34, done: 34, shape: "heart"),
        grown("F1", "Tips and Tricks", group: "探索", 25, done: 9, open: 8),
        grown("F2", "農場與料理", group: "探索", 35, done: 12, open: 6, shape: "hexagon"),
        grown("F3", "最後的首領", group: "探索", 12, shape: "gear"),
    ])

    static let flat = MadeQuests(chapters: chapters(opens: 4) { _, done in done })
    static let stuck = MadeQuests(chapters: chapters { count, _ in count / 3 })
    static let full = MadeQuests(
        chapters: chapters { count, _ in count }.map { chapter in
            var quests = chapter.quests
            // Enough of them to be folded by chapter.
            for index in quests.indices where index < 4 {
                quests[index] = grown(
                    index, chapter.id, quests.count, shape: "circle", state: .done(gift: true))
            }
            return MadeQuests.Chapter(id: chapter.id, title: chapter.title, quests: quests)
        })

    /// Nine chapters without a group, one of them without a name. `done` gets the number of quests
    /// and how many are done in the design.
    private static func chapters(opens: Int = 0, done: (Int, Int) -> Int) -> [MadeQuests.Chapter] {
        let names: [(String?, Int, Int)] = [
            ("新手村", 24, 24), ("石器時代", 40, 31), ("Tips and Tricks", 25, 9), ("擴展與進階的能源網路", 56, 3),
            (nil, 18, 5), ("農場與料理", 35, 12), ("第一次飛行", 16, 0), ("深海", 42, 0), ("最後的首領", 12, 0),
        ]
        return names.enumerated().map { index, one in
            grown(
                String(format: "A%X", index + 1), one.0, group: nil, one.1, done: done(one.1, one.2), open: opens)
        }
    }

    // MARK: Many quests

    private static func grown(
        _ id: String, _ title: String?, group: String?, _ count: Int, done: Int = 0, gifts: Int = 0,
        half: Int = 0, open: Int = 0, shape: String = "circle"
    ) -> MadeQuests.Chapter {
        MadeQuests.Chapter(
            id: id, title: title, group: group,
            quests: (0..<count).map { index in
                let state: MadeQuests.State =
                    index < done
                    ? .done(gift: index > 0 && index <= gifts)
                    : index < done + half
                        ? .half(20 + index * 7 % 50, locked: false) : index < done + half + open ? .open : .locked
                return grown(index, id, count, shape: shape, state: state)
            })
    }

    /// Rings around the first, each quest after one further in.
    private static func grown(
        _ index: Int, _ chapter: String, _ count: Int, shape: String, state: MadeQuests.State
    ) -> Quest {
        let first = ["銅", "鐵", "鋼", "石英", "強化", "進階", "古老的", "發光的"]
        let last = ["齒輪", "管線", "電池", "箱子", "熔爐", "鑽頭", "水晶", "面板", "濾網", "種子", "符文"]
        let name = first[(index * 5 + count) % first.count] + last[(index * 3 + count) % last.count]
        let far = (Double(index) / Double(count)).squareRoot() * Double(count).squareRoot() * 0.95
        let angle = Double(index) * .pi * (3 - 5.0.squareRoot())
        let art = QuestArt.allCases[(index * 7 + count) % QuestArt.allCases.count]
        let icon = index % 3 == 1 ? nil : art
        let most: Int64 = [1, 4, 16, 64][index % 4]
        var have: Int64 = 0
        if case .half(let percent, _) = state { have = max(1, most * Int64(percent) / 100) }
        return Quest(
            id: id(chapter, index), title: name, x: (cos(angle) * far * 2).rounded() / 2 * 1.2,
            y: (sin(angle) * far * 2).rounded() / 2 * 1.2, size: index == 0 ? 2 : index % 11 == 0 ? 1.5 : 1,
            shape: index % 7 == 4 ? "circle" : shape, needs: index == 0 ? [] : [id(chapter, max(0, index - 8))],
            state: state, icon: icon,
            tasks: [Task(type: "item", title: name, have: have, max: most, icon: icon)],
            rewards: index % 2 == 0 ? [Reward(type: "xp", count: 50)] : [])
    }

    private static func id(_ chapter: String, _ index: Int) -> String {
        chapter + String(format: "%03X", index)
    }

    // MARK: The states of one quest

    private static let machines: MadeQuests.Chapter = {
        func item(_ title: String, _ have: Int64, _ max: Int64, _ icon: QuestArt?) -> Task {
            Task(type: "item", title: title, have: have, max: max, icon: icon)
        }
        func thing(_ title: String, _ count: Int64, _ icon: QuestArt?) -> Reward {
            Reward(type: "item", title: title, count: count, icon: icon)
        }
        func at(_ index: Int) -> String { id("AA", index) }
        return MadeQuests.Chapter(
            id: "AA", title: "機械工坊", group: nil,
            quests: [
                Quest(
                    id: at(0), title: "歡迎", x: 0, y: 0, size: 3, shape: "gear", state: done, icon: .blockPurple,
                    tasks: [Task(type: "check", title: "看完說明", max: 1)], rewards: [thing("工作手套", 1, .leverGrey)],
                    text: long),
                Quest(
                    id: at(1), title: "厚鐵片", x: 0, y: 3, size: 1.75, shape: "gear", needs: [at(0)], state: done,
                    icon: .ingotGrey, tasks: [item("厚鐵片", 0, 16, .ingotGrey)], rewards: [Reward(type: "xp", count: 50)],
                    text: [[Run(text: "後面的機器幾乎都會用到，記得多做一些。")]]),
                Quest(
                    id: at(2), title: "切換軸", x: -3, y: 4, shape: "gear", needs: [at(1)], state: .open,
                    icon: .gearGreen, tasks: [item("切換軸", 0, 1, .gearGrey)],
                    rewards: [thing("轉盤", 2, .leverGrey), thing("火花粉", 9, .dustRed)],
                    text: [
                        [
                            Run(text: "切換軸", color: "light_purple"),
                            Run(text: "裝在兩台機器中間，平常不會有任何影響。"),
                        ],
                        [
                            Run(text: "接上"), Run(text: "開關", color: "dark_red"), Run(text: "之後，它會把"),
                            Run(text: "後面的機器", color: "light_purple"), Run(text: "停下來。"),
                        ],
                    ]),
                Quest(
                    id: at(3), title: "兩段式長距離輸送帶", x: -1.5, y: 5, shape: "gear", needs: [at(1)],
                    state: .half(75, locked: false), icon: .gearCopper,
                    tasks: [item("兩段式長距離輸送帶", 1, 2, .gearGrey), item("感應器", 1, 1, .leverGrey)],
                    rewards: [thing("火花粉", 5, .dustRed)]),
                Quest(
                    id: at(4), title: "風箱", x: 1.5, y: 5, size: 1.25, shape: "gear", needs: [at(1)],
                    state: .done(gift: true), icon: .blockBlue, tasks: [item("風箱", 0, 1, .blockBlue)],
                    rewards: [thing("厚鐵片", 8, .ingotGrey)],
                    text: [[Run(text: "風箱", color: "gold"), Run(text: "讓爐火燒得更旺，做鐵片會快一倍。")]]),
                Quest(
                    id: at(5), title: "辣味派", x: 3.5, y: -1, needs: [at(0)], state: .open,
                    tasks: [item("辣味派", 0, 1, .dustRed)], rewards: [thing("煤炭", 4, .dustGrey)], repeats: true,
                    isOptional: true),
                Quest(
                    id: at(6), title: "鋪好鐵道", x: 3, y: 4, shape: "gear", needs: [at(1)], state: .open,
                    icon: .ingotGold, tasks: [item("鋪好鐵道", 0, 64, .ingotGold)]),
                Quest(
                    id: at(7), title: "月台", x: 5, y: 5, shape: "gear", needs: [at(6), at(9)], state: .locked,
                    icon: .saplingGreen, tasks: [item("月台", 0, 8, .saplingGreen)],
                    rewards: [thing("水晶碎片", 2, .crystalBlue)]),
                Quest(
                    id: at(8), title: "第一班車", x: 7, y: 4, size: 1.5, shape: "gear", needs: [at(6), at(7)],
                    state: .locked, hidden: "all"),
                Quest(
                    id: at(9), title: "車廂", x: 4.5, y: 3, shape: "gear", needs: [at(1)], state: .open, icon: .bucketBlue,
                    tasks: [Task(type: "go", title: "鐵路博物館", max: 1)]),
                Quest(
                    id: at(10), title: nil, x: -3.5, y: 0, shape: "hexagon", needs: [at(0)], state: .open,
                    tasks: [Task(type: "check", title: nil, max: 1), Task(type: "other", title: nil, max: 1000)],
                    rewards: [Reward(type: "choice"), Reward(type: "random", title: "常見的戰利品")]),
                // Some of it can be done early, and its text is still secret. What it needs is in
                // another chapter.
                Quest(
                    id: at(11), title: "替車廂上色", x: 6, y: 1, shape: "rsquare", needs: [id("C2", 0)],
                    state: .half(50, locked: true), icon: .gearGold, tasks: [item("油漆刷", 1, 2, .pickGrey)],
                    hidden: "text"),
                // Nothing before it is missing, and its text is secret all the same.
                Quest(
                    id: at(36), title: "神秘的包裹", x: -5.5, y: 2, shape: "rsquare", needs: [at(0)],
                    state: .open, icon: .blockGrey, tasks: [item("包裹", 0, 1, .blockGrey)],
                    rewards: [thing("煤炭", 2, .dustGrey)], hidden: "text"),
            ]
                + (0..<24).map { index in
                    let one = grown(index + 12, "AA", 60, shape: "gear", state: index < 16 ? done : .locked)
                    return Quest(
                        id: id("AA", index + 12), title: one.title, x: -7.5 + Double(index % 8) * 1.2,
                        y: -9 + Double(index / 8) * 1.2, shape: "gear", needs: index > 7 ? [id("AA", index + 4)] : [],
                        state: one.state, icon: one.icon, tasks: one.tasks)
                })
    }()

    /// A quest with many tasks.
    private static let factory: MadeQuests.Chapter = {
        let rest = grown("C2", "大型工廠", group: "科技", 60, done: 30, gifts: 1, half: 1, open: 8, shape: "hexagon")
        let many = Quest(
            id: id("C2", 60), title: "自動化工廠", x: 9, y: 9, size: 1.5, shape: "rsquare", needs: [id("C2", 0)],
            state: .half(53, locked: false), icon: .crystalBlue,
            tasks: [
                Task(type: "item", title: "控制面板", have: 1, max: 1, icon: .leverGrey),
                Task(type: "item", title: "鋼錠", have: 38, max: 64, icon: .ingotGrey),
                Task(type: "item", title: "感應器", have: 4, max: 4, icon: .leverGrey),
                Task(type: "kill", title: "劫掠者", have: 3, max: 12),
                Task(type: "kill", title: "骷髏", have: 20, max: 20),
                Task(type: "go", title: "村莊", have: 1, max: 1),
                Task(type: "go", title: "沙漠神殿", max: 1),
                Task(type: "goal", title: "第一座熔爐", max: 1),
                Task(type: "check", title: "蓋好廠房", max: 1),
                Task(type: "item", title: "機器外殼", have: 9, max: 16, icon: .gearGold),
                Task(type: "item", title: "沒有圖的東西", have: 64, max: 64),
                Task(type: "other", title: "不認得的項目", max: 1),
            ],
            rewards: [
                Reward(type: "item", title: "鋼錠", count: 32, icon: .ingotGrey), Reward(type: "xp", count: 200),
                Reward(type: "levels", count: 5),
            ])
        // The start is not done here, so that another chapter waits for it.
        var quests = rest.quests + [many]
        quests[0] = grown(0, "C2", 60, shape: "hexagon", state: .half(65, locked: false))
        return MadeQuests.Chapter(id: "C2", title: "大型工廠", group: "科技", quests: quests)
    }()

    private static let long: [[Run]] = {
        func say(_ parts: (String, String?)...) -> [Run] { parts.map { Run(text: $0.0, color: $0.1) } }
        return [
            say(("歡迎來到機械工坊！", "gold"), ("這一章教你", nil), ("蓋一座工廠", "light_purple"), ("，從一片鐵片開始。", nil)),
            say(("先做一些", nil), ("厚鐵片", "gray"), ("。它便宜，後面的外殼與支架都要用。", nil)),
            say(("東西怎麼搬？", "aqua")),
            say(
                ("推車", "green"), ("最簡單。", nil), ("輸送帶", "blue"), ("不用人顧。", nil), ("吊臂", "white"),
                ("搬得動大東西。", nil), ("鐵道", "red"), ("適合很遠的地方。", nil)),
            say(
                ("每台機器都會", nil), ("發熱", "dark_purple"), ("。整排機器一起停下來，通常是", nil),
                ("太燙了", "dark_red"), ("。看", nil), ("溫度計", "yellow"), ("就知道還能放幾台。", nil)),
            say(
                ("接著可以做", nil), ("倉庫", "dark_aqua"), ("、", nil), ("農場", "dark_green"), ("或", nil),
                ("車站", "dark_blue"), ("，先做哪一個都可以。", nil)),
            say(("慢慢來，機器不會跑掉。", "dark_gray")),
        ]
    }()
}
#endif
