import Foundation
import WaypostKit

// Where everything of a chapter is, what a finger hits and how far the map can be moved. Nothing
// here draws, so all of it is tested without UIKit.

/// The box around all quests of a chapter, in the units of the game.
struct QuestBounds: Hashable, Sendable {
    var minX, maxX, minY, maxY: Double
    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
}

/// The places of one chapter and the lines between them.
struct QuestMapScene: Sendable {
    /// A quest, or a place where a link shows one of another chapter.
    struct Node: Hashable, Sendable {
        /// What is selected by a tap. For a link this is the quest it shows.
        let quest: String
        let x, y, size: Double
        let shape: QuestShape
    }

    /// Indexes into `nodes`, from the quest that is needed.
    struct Line: Hashable, Sendable {
        let from, to: Int
    }

    /// Far more than a chapter has, a few hundred at most. Links times the quests that need their
    /// quest would be counted in hundreds of thousands, all walked on every frame.
    static let mostLines = 4000

    /// Quests in the order of the book, then links.
    let nodes: [Node]
    let lines: [Line]
    let bounds: QuestBounds

    /// The numbers come from a server, and a huge or missing one must not break the arithmetic.
    static func sane(_ value: Double, limit: Double) -> Double {
        value.isFinite ? min(limit, max(-limit, value)) : 0
    }

    private static func node(_ quest: String, _ x: Double, _ y: Double, _ size: Double, _ shape: QuestShape) -> Node {
        Node(
            quest: quest, x: sane(x, limit: 100_000), y: sane(y, limit: 100_000),
            size: size.isFinite && size > 0 ? min(100, max(0.1, size)) : 1, shape: shape)
    }

    /// `linked` has the quests the links show. A link without one is left out.
    init(chapter: QuestChapter, linked: [String: Quest]) {
        var nodes = chapter.quests.map { Self.node($0.id, $0.x, $0.y, $0.size, $0.shape) }
        var needed = chapter.quests.map(\.lines)
        for link in chapter.links {
            guard let quest = linked[link.quest] ?? chapter.quests.first(where: { $0.id == link.quest }) else {
                continue
            }
            nodes.append(Self.node(link.quest, link.x, link.y, link.size, link.shape))
            needed.append(quest.lines)
        }
        var places: [String: [Int]] = [:]
        for (index, node) in nodes.enumerated() { places[node.quest, default: []].append(index) }
        var lines: [Line] = []
        // In the order of the book, so the same ones are left out every time.
        all: for (to, node) in nodes.enumerated() {
            var seen: Set<String> = [node.quest]
            for quest in needed[to] where seen.insert(quest).inserted {
                // As the game does it: from every place that shows the needed quest.
                for from in places[quest] ?? [] {
                    guard lines.count < Self.mostLines else { break all }
                    lines.append(Line(from: from, to: to))
                }
            }
        }
        self.nodes = nodes
        self.lines = lines
        let first = nodes.first
        var bounds = QuestBounds(
            minX: first?.x ?? 0, maxX: first?.x ?? 0, minY: first?.y ?? 0, maxY: first?.y ?? 0)
        for node in nodes {
            bounds.minX = min(bounds.minX, node.x - node.size / 2)
            bounds.maxX = max(bounds.maxX, node.x + node.size / 2)
            bounds.minY = min(bounds.minY, node.y - node.size / 2)
            bounds.maxY = max(bounds.maxY, node.y + node.size / 2)
        }
        if first == nil { bounds = QuestBounds(minX: -0.5, maxX: 0.5, minY: -0.5, maxY: 0.5) }
        self.bounds = bounds
    }

    /// The radius a quest is drawn with. Zoomed far out it stays a dot that can be seen.
    static func radius(size: Double, unit: Double) -> Double { max(2.6, unit * size * 0.47) }

    /// Large quests first so that small ones are not hidden, and the selected one on top of all.
    func paintOrder(selected: String?) -> [Int] {
        nodes.indices.sorted { a, b in
            let (first, second) = (nodes[a].quest == selected, nodes[b].quest == selected)
            if first != second { return second }
            if nodes[a].size != nodes[b].size { return nodes[a].size > nodes[b].size }
            return a < b
        }
    }

    /// The quest at a place in the units of the game: the top one of those it is inside, or the
    /// nearest. `outside` is how many points off its edge the place is, 0 or less inside.
    func hit(x: Double, y: Double, unit: Double, selected: String?) -> (index: Int, outside: Double)? {
        var nearest: (index: Int, outside: Double)?
        var top: (index: Int, outside: Double)?
        for index in paintOrder(selected: selected) {
            let node = nodes[index]
            let dx = node.x - x, dy = node.y - y
            let outside = (dx * dx + dy * dy).squareRoot() * unit - Self.radius(size: node.size, unit: unit)
            if outside <= 0 { top = (index, outside) }
            if outside < nearest?.outside ?? .infinity { nearest = (index, outside) }
        }
        return top ?? nearest
    }

    /// Where the map opens and what "zoom in" goes to: what is being done, then what can be
    /// started, then a reward to take, then the first.
    func aim(_ mark: (String) -> QuestMark) -> Int? {
        let marks = nodes.map { mark($0.quest) }
        return marks.firstIndex { if case .half = $0 { true } else { false } }
            ?? marks.firstIndex(of: .open)
            ?? marks.firstIndex(of: .done(unclaimed: true))
            ?? (nodes.isEmpty ? nil : 0)
    }

    /// From top to bottom, and from left to right at the same height.
    var readingOrder: [Int] {
        nodes.indices.sorted { a, b in
            (nodes[a].y, nodes[a].x, a) < (nodes[b].y, nodes[b].x, b)
        }
    }
}

/// What a tap on the map does.
struct QuestTap: Equatable {
    /// Where to look now, or `nil` to stay.
    var move: QuestPlace?
    var selected: String?
}

/// The screen over one chapter: how much of it is covered at the top and the bottom, and where the
/// camera can go. A camera is a `QuestPlace`: the unit under the middle of the uncovered part, and
/// the points of one unit.
struct QuestViewport: Equatable, Sendable {
    static let opened = 47.0
    static let most = 132.0

    let width, height, top, bottom: Double
    let bounds: QuestBounds

    /// The height of the middle of the uncovered part.
    var middle: Double { (top + height - bottom) / 2 }

    /// Everything of the chapter, not larger than 88 points a unit.
    var fit: QuestPlace {
        let unit = min(
            88, max(1, width - 24) / max(0.1, bounds.width),
            max(1, height - top - bottom) / max(0.1, bounds.height))
        return QuestPlace(
            chapter: "", x: (bounds.minX + bounds.maxX) / 2, y: (bounds.minY + bounds.maxY) / 2, unit: unit)
    }

    var minUnit: Double { min(fit.unit, 40) * 0.9 }

    func isFitted(_ place: QuestPlace) -> Bool {
        let all = fit.unit
        return abs(place.unit - all) < min(0.5, all * 0.02)
    }

    /// Zooms no further than the ends, and keeps the middle of the screen over the chapter.
    func clamped(_ place: QuestPlace) -> QuestPlace {
        QuestPlace(
            chapter: place.chapter, x: max(bounds.minX, min(bounds.maxX, place.x)),
            y: max(bounds.minY, min(bounds.maxY, place.y)),
            unit: max(minUnit, min(Self.most, place.unit)))
    }

    /// The `contentOffset` of a scroll view whose content is the box of the chapter.
    func offset(of place: QuestPlace) -> CGPoint {
        CGPoint(
            x: (place.x - bounds.minX) * place.unit - width / 2,
            y: (place.y - bounds.minY) * place.unit - middle)
    }

    func place(offsetX: Double, offsetY: Double, unit: Double, chapter: String) -> QuestPlace {
        QuestPlace(
            chapter: chapter, x: bounds.minX + (offsetX + width / 2) / unit,
            y: bounds.minY + (offsetY + middle) / unit, unit: unit)
    }

    func screen(_ x: Double, _ y: Double, from place: QuestPlace) -> CGPoint {
        CGPoint(x: width / 2 + (x - place.x) * place.unit, y: middle + (y - place.y) * place.unit)
    }

    /// The saved place if it is of this chapter and can be true, and otherwise the aim.
    func opening(
        _ saved: QuestPlace?, chapter: String, scene: QuestMapScene, mark: (String) -> QuestMark
    ) -> QuestPlace {
        if let saved, saved.chapter == chapter, saved.x.isFinite, saved.y.isFinite, saved.unit.isFinite,
            // A little room for numbers that went through a file.
            saved.unit >= minUnit * 0.99, saved.unit <= Self.most * 1.01,
            saved.x >= bounds.minX - 0.01, saved.x <= bounds.maxX + 0.01,
            saved.y >= bounds.minY - 0.01, saved.y <= bounds.maxY + 0.01
        {
            return clamped(saved)
        }
        guard let aim = scene.aim(mark) else {
            var all = fit
            all.chapter = chapter
            return all
        }
        return clamped(
            QuestPlace(chapter: chapter, x: scene.nodes[aim].x, y: scene.nodes[aim].y, unit: Self.opened))
    }

    func tap(_ point: CGPoint, in scene: QuestMapScene, at place: QuestPlace, selected: String?) -> QuestTap {
        let x = place.x + (Double(point.x) - width / 2) / place.unit
        let y = place.y + (Double(point.y) - middle) / place.unit
        let hit = scene.hit(x: x, y: y, unit: place.unit, selected: selected)
        // Quests are too small to aim at: first closer, and select only what was meant.
        if place.unit < 24 {
            guard let hit else { return QuestTap(move: nil, selected: selected) }
            let node = scene.nodes[hit.index]
            let near = hit.outside < 30
            let move = clamped(
                QuestPlace(chapter: place.chapter, x: near ? node.x : x, y: near ? node.y : y, unit: Self.opened))
            return QuestTap(move: move, selected: hit.outside < 14 ? node.quest : selected)
        }
        guard let hit, hit.outside < 10 else { return QuestTap(move: nil, selected: nil) }
        return QuestTap(move: nil, selected: scene.nodes[hit.index].quest)
    }

    /// A step of the way between two cameras, `part` from 0 to 1. The unit changes by the same
    /// factor in every step, which looks even.
    static func between(_ from: QuestPlace, _ to: QuestPlace, _ part: Double) -> QuestPlace {
        if part >= 1 { return to }
        let rest = 1 - max(0, part)
        let eased = 1 - rest * rest * rest
        return QuestPlace(
            chapter: to.chapter, x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased,
            unit: from.unit * pow(to.unit / from.unit, eased))
    }
}

/// The sizes inside one quest, from the radius it is drawn with.
struct QuestNodeMetrics {
    /// Icon and corner marks are drawn.
    let isBig: Bool
    /// The name is written inside.
    let isNamed: Bool
    let lineWidth, iconSize, iconY, badgeRadius, nameSize: Double

    /// Not `named` leaves the middle to the icon, however large the quest is.
    init(radius r: Double, shape: QuestShape, bigText: Bool, named: Bool = true) {
        // A hair of room: 26 points of diameter must not fail by the last bit of a multiplication.
        isBig = r >= 13 - 1e-9
        isNamed = named && r >= 40 - 1e-9
        lineWidth = isBig ? min(3, max(1.6, r * 0.09)) : max(1, r * 0.16)
        let tight = shape == .heart || shape == .pentagon || shape == .diamond
        iconSize = r * (shape == .none ? 1.7 : isNamed ? 0.8 : tight ? 0.95 : 1.12)
        iconY = isNamed ? -r * 0.32 : shape == .heart ? -r * 0.08 : shape == .pentagon ? r * 0.06 : 0
        badgeRadius = min(15, max(6, r * 0.36))
        nameSize = max(bigText ? 17 : 12.5, min(24, r * 0.19))
    }
}

/// The names inside quests. Widths are counted in characters: a Latin one is a little over half as
/// wide as a Chinese one, and the design breaks lines the same way.
enum QuestText {
    static func width(_ text: some StringProtocol) -> Double {
        text.unicodeScalars.reduce(0) { $0 + ($1.value <= 0x24F ? 0.56 : 1) }
    }

    /// Latin words with their space, and every other character on its own.
    private static func parts(_ text: String) -> [String] {
        var parts: [String] = []
        var word = ""
        for character in text {
            if character.isASCII && (character.isLetter || character.isNumber || ".:'-".contains(character)) {
                word.append(character)
                continue
            }
            if !word.isEmpty {
                if character == " " {
                    parts.append(word + " ")
                    word = ""
                    continue
                }
                parts.append(word)
                word = ""
            }
            parts.append(character.isNewline ? " " : String(character))
        }
        if !word.isEmpty { parts.append(word) }
        return parts
    }

    static func wrap(_ text: String, max: Double, lines: Int = 2) -> [String] {
        var out: [String] = []
        var current = ""
        var used = 0.0
        func end() {
            let line = current.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { out.append(line) }
            current = ""
            used = 0
        }
        // Names come from a server: no more than can ever be seen is looked at.
        for part in parts(String(text.prefix(200))) {
            let length = width(part)
            if used + length > max && !current.isEmpty { end() }
            if length > max {
                for character in part {
                    let one = width(String(character))
                    if used + one > max && !current.isEmpty { end() }
                    current.append(character)
                    used += one
                }
            } else {
                current += part
                used += length
            }
        }
        end()
        guard out.count > lines else { return out }
        var last = out[lines - 1]
        while !last.isEmpty && width(last) > max - 1 { last.removeLast() }
        return out.prefix(lines - 1) + [last + "…"]
    }

    static func initial(_ name: String?) -> String {
        name?.first { !$0.isWhitespace }.map(String.init) ?? "?"
    }
}

/// What the map was asked to show.
enum QuestMapRequest: Equatable, Sendable {
    case showAll, zoomIn
    case go(quest: String, chapter: String)
}

/// The request no map could do yet. Only the last one counts.
struct QuestMapWaiting {
    private(set) var request: QuestMapRequest?

    mutating func asked(_ new: QuestMapRequest, done: Bool) {
        request = done ? nil : new
    }

    /// Someone moved the map by hand, and it must not jump away later.
    mutating func forget() {
        request = nil
    }
}

extension QuestMapScene {
    enum Going: Equatable {
        /// Another chapter is on the screen. A link to the quest there is not where it lives.
        case wait
        case to(Int)
        case nothing
    }

    func go(to quest: String, of chapter: String, showing: String) -> Going {
        guard chapter == showing else { return .wait }
        return nodes.firstIndex { $0.quest == quest }.map(Going.to) ?? .nothing
    }
}

/// One square of the map drawn at one zoom. Its numbers count squares from the top left corner of
/// the chapter's box, and are negative left of it and above it.
struct QuestTile: Hashable, Sendable {
    let column, row: Int
}

/// Which squares there are and what is in them. The points here are those of one level: a place of
/// the game times the level's unit, counted from the corner of the chapter's box.
enum QuestTiles {
    static let side = 256.0

    static func rect(_ tile: QuestTile) -> CGRect {
        CGRect(x: Double(tile.column) * side, y: Double(tile.row) * side, width: side, height: side)
    }

    /// Far more than any screen needs.
    static let mostAcross = 16

    /// The tiles an area needs, those in its middle first. Never more than `mostAcross` each way,
    /// whatever the area: the list is made in memory.
    static func covering(_ area: CGRect) -> [QuestTile] {
        guard !area.isNull, area.minX.isFinite, area.minY.isFinite, area.maxX.isFinite, area.maxY.isFinite,
            area.width > 0, area.height > 0
        else { return [] }
        func span(_ low: Double, _ high: Double) -> ClosedRange<Int> {
            var first = floor(low / side), last = ceil(high / side) - 1
            if last - first >= Double(mostAcross) {
                first = floor((low / 2 + high / 2) / side) - Double(mostAcross / 2)
                last = first + Double(mostAcross - 1)
            }
            // No map is this far out, and a larger number does not fit an `Int`.
            let start = Int(max(-1e12, min(1e12, first)))
            return start...max(start, Int(max(-1e12, min(1e12, last))))
        }
        let columns = span(area.minX, area.maxX), rows = span(area.minY, area.maxY)
        let x = Double(area.midX) / side - 0.5, y = Double(area.midY) / side - 0.5
        func far(_ tile: QuestTile) -> Double {
            pow(Double(tile.column) - x, 2) + pow(Double(tile.row) - y, 2)
        }
        return rows.flatMap { row in columns.map { QuestTile(column: $0, row: row) } }.sorted { far($0) < far($1) }
    }

    /// Whether a frame has room for one more tile, taking it to cost as much as the longest of
    /// the frame so far. Beginning it just under the budget would hold the main thread for twice
    /// that.
    static func startsAnother(after elapsed: Double, longest: Double, budget: Double) -> Bool {
        elapsed + longest <= budget
    }

    /// The screen and what is drawn ahead of it, to be there before it is scrolled to.
    static func around(_ screen: CGRect) -> CGRect {
        screen.insetBy(dx: -side / 2, dy: -side / 2)
    }

    /// From the middle of a quest to the furthest point anything of it is drawn at.
    static func reach(size: Double, unit: Double) -> Double {
        QuestMapScene.radius(size: size, unit: unit) * 1.4 + 10
    }

    static func lineWidth(unit: Double) -> Double { max(1, min(4, unit * 0.07)) }

    private static func point(_ node: QuestMapScene.Node, _ scene: QuestMapScene, _ unit: Double) -> CGPoint {
        CGPoint(x: (node.x - scene.bounds.minX) * unit, y: (node.y - scene.bounds.minY) * unit)
    }

    private static func frame(_ node: QuestMapScene.Node, _ scene: QuestMapScene, _ unit: Double) -> CGRect {
        let at = point(node, scene, unit), reach = reach(size: node.size, unit: unit)
        return CGRect(x: at.x - reach, y: at.y - reach, width: reach * 2, height: reach * 2)
    }

    private static func segment(
        _ line: QuestMapScene.Line, _ scene: QuestMapScene, _ unit: Double
    ) -> QuestSegment {
        QuestSegment(
            from: point(scene.nodes[line.from], scene, unit), to: point(scene.nodes[line.to], scene, unit),
            reach: lineWidth(unit: unit) + 3)
    }

    /// What looks different after `quests` changed and the lines into `linesInto` did.
    static func changed(
        _ scene: QuestMapScene, unit: Double, quests: Set<String>, linesInto: Set<String>
    ) -> QuestTileChange {
        QuestTileChange(
            areas: scene.nodes.filter { quests.contains($0.quest) }.map { frame($0, scene, unit) },
            lines: scene.lines.filter { linesInto.contains(scene.nodes[$0.to].quest) }.map { segment($0, scene, unit) })
    }

    /// Only the background is there, so no picture of it is needed.
    static func isBlank(_ tile: QuestTile, of scene: QuestMapScene, unit: Double) -> Bool {
        let area = rect(tile)
        return !scene.nodes.contains { frame($0, scene, unit).intersects(area) }
            && !scene.lines.contains { segment($0, scene, unit).touches(area) }
    }

    /// The whole chapter is also kept small, to have something to show where the sharp tiles are
    /// not drawn yet. Its longer side is at most four tiles, whatever the chapter.
    static func overviewUnit(_ bounds: QuestBounds) -> Double {
        min(88, side * 4 / max(0.1, bounds.width, bounds.height))
    }

    static func overviewArea(_ scene: QuestMapScene, unit: Double) -> CGRect {
        scene.nodes.reduce(
            CGRect(x: 0, y: 0, width: scene.bounds.width * unit, height: scene.bounds.height * unit)
        ) { $0.union(frame($1, scene, unit)) }
    }
}

/// A straight line with its width, in the points of a level.
struct QuestSegment {
    let from, to: CGPoint
    /// How far from its middle it is drawn.
    let reach: Double

    /// Cuts the line down to the part inside the area and sees whether any is left. It takes the
    /// same time however long the line is, and a slanted one claims only what it runs through.
    func touches(_ area: CGRect) -> Bool {
        var first = 0.0, last = 1.0
        func keep(_ step: Double, _ room: Double) -> Bool {
            if step == 0 { return room >= 0 }
            if step < 0 { first = max(first, room / step) } else { last = min(last, room / step) }
            return first <= last
        }
        let dx = Double(to.x - from.x), dy = Double(to.y - from.y)
        return keep(-dx, Double(from.x - area.minX) + reach) && keep(dx, Double(area.maxX - from.x) + reach)
            && keep(-dy, Double(from.y - area.minY) + reach) && keep(dy, Double(area.maxY - from.y) + reach)
    }
}

/// The quests and lines that look different now.
struct QuestTileChange {
    let areas: [CGRect]
    let lines: [QuestSegment]

    func touches(_ area: CGRect) -> Bool {
        areas.contains { $0.intersects(area) } || lines.contains { $0.touches(area) }
    }
}

/// The tiles held of one level, and which of them no longer show what is true.
struct QuestTileLevel {
    let unit: Double
    private(set) var held: Set<QuestTile> = []
    /// Held and still shown, until drawn again.
    private(set) var outOfDate: Set<QuestTile> = []

    init(unit: Double) {
        self.unit = unit
    }

    func needs(_ tile: QuestTile) -> Bool { !held.contains(tile) || outOfDate.contains(tile) }

    func missing(in wanted: [QuestTile]) -> [QuestTile] { wanted.filter(needs) }

    mutating func drawn(_ tile: QuestTile) {
        held.insert(tile)
        outOfDate.remove(tile)
    }

    mutating func invalidate(_ change: QuestTileChange) {
        for tile in held where change.touches(QuestTiles.rect(tile)) {
            outOfDate.insert(tile)
        }
    }

    /// Which of the held tiles are in an area. Picked from those held and not listed from the
    /// area, which after zooming far out is larger than any number of tiles that could be made.
    func held(in area: CGRect) -> Set<QuestTile> {
        held.filter { QuestTiles.rect($0).intersects(area) }
    }

    mutating func invalidateAll() {
        outOfDate = held
    }

    /// Lets go of all others and says which they were.
    mutating func evict(keeping: Set<QuestTile>) -> Set<QuestTile> {
        let gone = held.subtracting(keeping)
        held.subtract(gone)
        outOfDate.subtract(gone)
        return gone
    }
}
