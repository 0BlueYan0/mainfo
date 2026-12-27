import SwiftUI
import UIKit
import WaypostKit

// How the chapter and one quest look. Plain Core Graphics, so that the scroll view, the small
// pictures and the screenshot tests draw the same.

/// What a quest looks like now, apart from its place.
struct QuestMapLook: Equatable {
    let mark: QuestMark
    let title: String?
    let icon: CGImage?

    static func == (a: QuestMapLook, b: QuestMapLook) -> Bool {
        // Pictures are loaded once, so the same object is the same picture.
        a.mark == b.mark && a.title == b.title && a.icon === b.icon
    }
}

/// What drawing needs again and again, made once: outlines, measured text and the order of the
/// quests. A map keeps one for one chapter; anything else can make one and drop it.
final class QuestMapInk {
    private struct Shape: Hashable {
        let shape: QuestShape
        let radius: Double
    }

    private struct Name: Hashable {
        let title: String
        let max: Double
    }

    private struct Label: Hashable {
        let string: String
        let size: Double
        let color: UIColor
    }

    private var outlines: [Shape: CGPath] = [:]
    private var icons: [Icon: CGPath] = [:]
    private var names: [Name: [String]] = [:]
    private var labels: [Label: (text: NSAttributedString, width: Double, ascender: Double)] = [:]
    private var order: (selected: String?, indexes: [Int])?

    /// The sizes of a zoom are of no use at the next one.
    func forgetSizes() {
        outlines = [:]
        names = [:]
        labels = [:]
    }

    fileprivate func paintOrder(_ scene: QuestMapScene, selected: String?) -> [Int] {
        if let order, order.selected == selected { return order.indexes }
        let indexes = scene.paintOrder(selected: selected)
        order = (selected, indexes)
        return indexes
    }

    fileprivate func outline(_ shape: QuestShape, radius: Double) -> CGPath {
        let key = Shape(shape: shape, radius: radius)
        if let path = outlines[key] { return path }
        let path = Self.path(QuestOutline.commands(shape, radius: radius))
        outlines[key] = path
        return path
    }

    fileprivate func icon(_ icon: Icon) -> CGPath {
        if let path = icons[icon] { return path }
        let path = Self.path(SVGPath.commands(icon.path) ?? [])
        icons[icon] = path
        return path
    }

    fileprivate func lines(of title: String, max: Double) -> [String] {
        let key = Name(title: title, max: max)
        if let lines = names[key] { return lines }
        let lines = QuestText.wrap(title, max: max)
        names[key] = lines
        return lines
    }

    fileprivate func label(
        _ string: String, size: Double, color: UIColor
    ) -> (text: NSAttributedString, width: Double, ascender: Double) {
        let key = Label(string: string, size: size, color: color)
        if let label = labels[key] { return label }
        let plain = UIFont.systemFont(ofSize: size, weight: .bold)
        let font = plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? plain
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        let label = (text: text, width: Double(text.size().width), ascender: Double(font.ascender))
        labels[key] = label
        return label
    }

    private static func path(_ commands: [SVGPath.Command]) -> CGPath {
        let path = CGMutablePath()
        for command in commands {
            switch command {
            case .move(let point): path.move(to: point)
            case .line(let point): path.addLine(to: point)
            case .curve(let end, let first, let second): path.addCurve(to: end, control1: first, control2: second)
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

enum QuestMapDrawing {
    /// The whole map as seen by `place`, into the current context, whose size is that of
    /// `viewport`. Only what touches `dirty` is drawn.
    static func draw(
        scene: QuestMapScene, looks: [String: QuestMapLook], place: QuestPlace, viewport: QuestViewport,
        selected: String?, palette: Palette, bigText: Bool, in dirty: CGRect
    ) {
        draw(
            scene: scene, looks: looks, unit: place.unit,
            origin: viewport.screen(scene.bounds.minX, scene.bounds.minY, from: place), selected: selected,
            palette: palette, bigText: bigText, ink: QuestMapInk(), in: dirty)
    }

    /// The same with the corner of the chapter's box at `origin`, as a tile needs it.
    static func draw(
        scene: QuestMapScene, looks: [String: QuestMapLook], unit: Double, origin: CGPoint, selected: String?,
        palette: Palette, bigText: Bool, ink: QuestMapInk, in dirty: CGRect
    ) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        uiColor(palette.cork).setFill()
        context.fill(dirty)
        let centers = scene.nodes.map {
            CGPoint(x: origin.x + ($0.x - scene.bounds.minX) * unit, y: origin.y + ($0.y - scene.bounds.minY) * unit)
        }
        drawLines(context, scene, looks, centers, unit, selected, palette, dirty)
        for index in ink.paintOrder(scene, selected: selected) {
            let node = scene.nodes[index]
            let reach = QuestTiles.reach(size: node.size, unit: unit)
            let frame = CGRect(
                x: centers[index].x - reach, y: centers[index].y - reach, width: reach * 2, height: reach * 2)
            guard frame.intersects(dirty), let look = looks[node.quest] else { continue }
            context.saveGState()
            context.translateBy(x: centers[index].x, y: centers[index].y)
            drawNode(
                context, radius: QuestMapScene.radius(size: node.size, unit: unit), shape: node.shape,
                look: look, selected: node.quest == selected, named: true, edge: palette.questEdge,
                palette: palette, bigText: bigText, ink: ink)
            context.restoreGState()
        }
    }

    private static func drawLines(
        _ context: CGContext, _ scene: QuestMapScene, _ looks: [String: QuestMapLook], _ centers: [CGPoint],
        _ unit: Double, _ selected: String?, _ palette: Palette, _ dirty: CGRect
    ) {
        let width = QuestTiles.lineWidth(unit: unit)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(width)
        let hot = CGMutablePath()
        for line in scene.lines {
            let from = centers[line.from], to = centers[line.to]
            let reach = width + 3
            let box = CGRect(
                x: min(from.x, to.x) - reach, y: min(from.y, to.y) - reach,
                width: abs(from.x - to.x) + reach * 2, height: abs(from.y - to.y) + reach * 2)
            guard box.intersects(dirty) else { continue }
            let quest = scene.nodes[line.to].quest
            if quest == selected {
                hot.move(to: from)
                hot.addLine(to: to)
                continue
            }
            let faded = looks[quest]?.mark == .locked
            context.setStrokeColor(uiColor(palette.string, alpha: faded ? 0.5 : 1).cgColor)
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
        }
        if !hot.isEmpty {
            context.setStrokeColor(uiColor(palette.accent).cgColor)
            context.setLineWidth(width + 2.5)
            context.addPath(hot)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// One quest around (0, 0). `named` allows the name inside, when it is large enough.
    static func drawNode(
        _ context: CGContext, radius r: Double, shape: QuestShape, look: QuestMapLook, selected: Bool,
        named: Bool, edge: Paint, palette: Palette, bigText: Bool, ink cache: QuestMapInk
    ) {
        let metrics = QuestNodeMetrics(radius: r, shape: shape, bigText: bigText, named: named)
        let isNamed = metrics.isNamed
        let none = shape == .none
        let locked = look.mark == .locked
        if selected {
            let ring = circle(r * 1.2 + 5)
            stroke(context, ring, .white, width: 8)
            stroke(context, ring, uiColor(palette.accent), width: 4.5)
        }
        // A quest without an outline is only its picture, and a dot when zoomed out.
        if !(none && metrics.isBig) {
            let outline = cache.outline(
                none ? .circle : shape, radius: none ? r * 0.6 : r - metrics.lineWidth / 2)
            fill(context, outline, look.mark, big: metrics.isBig, palette)
            context.saveGState()
            if locked && metrics.isBig {
                context.setLineDash(phase: 0, lengths: [metrics.lineWidth * 1.8, metrics.lineWidth * 1.6])
            }
            let fade = !locked ? 1 : metrics.isBig ? 0.7 : 0.85
            stroke(context, outline, uiColor(edge, alpha: fade), width: metrics.lineWidth)
            context.restoreGState()
        }
        guard metrics.isBig else {
            if look.mark == .done(unclaimed: true) {
                context.saveGState()
                context.translateBy(x: r * 0.5, y: -r * 0.5)
                let dot = circle(max(2.4, r * 0.5))
                context.setFillColor(uiColor(palette.badge).cgColor)
                context.addPath(dot)
                context.fillPath()
                stroke(context, dot, .white, width: 1.2)
                context.restoreGState()
            }
            return
        }
        // With the lines of the design: an icon on a quest without an outline is on the map itself.
        let ink: Paint =
            switch look.mark {
            case .done: palette.questInk
            case .open: palette.achInk
            case .half, .locked: palette.noteInk
            }
        drawPicture(
            context, look, radius: r, named: isNamed, metrics: metrics, ink: none ? palette.noteInk : ink, cache)
        if isNamed {
            drawName(look.title, radius: r, metrics: metrics, ink: uiColor(ink), cache)
        }
        drawMarks(context, look.mark, radius: r, shape: shape, metrics: metrics, edge: edge, palette: palette, cache)
    }

    private static func fill(_ context: CGContext, _ outline: CGPath, _ mark: QuestMark, big: Bool, _ palette: Palette) {
        let color: Paint? =
            switch mark {
            case .done: palette.quest
            case .open, .half: palette.ach
            case .locked: big ? palette.questLock : nil
            }
        guard let color else { return }
        context.saveGState()
        context.addPath(outline)
        context.clip()
        let box = outline.boundingBoxOfPath
        context.setFillColor(uiColor(color).cgColor)
        context.fill(box)
        // Filled from the bottom as far as it is done. A dot only says that something is.
        if case .half(let percent) = mark {
            let empty = big ? 1 - Double(min(100, max(0, percent))) / 100 : 0.5
            context.setFillColor(uiColor(palette.questHalf).cgColor)
            context.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height * empty))
        }
        context.restoreGState()
    }

    private static func drawPicture(
        _ context: CGContext, _ look: QuestMapLook, radius r: Double, named: Bool, metrics: QuestNodeMetrics, ink: Paint,
        _ cache: QuestMapInk
    ) {
        let locked = look.mark == .locked
        if let icon = look.icon {
            let size = metrics.iconSize
            context.saveGState()
            // Pixel art: larger pixels, never smooth ones.
            context.interpolationQuality = .none
            UIImage(cgImage: icon).draw(
                in: CGRect(x: -size / 2, y: metrics.iconY - size / 2, width: size, height: size),
                blendMode: .normal, alpha: locked ? 0.5 : 1)
            context.restoreGState()
        } else {
            text(
                QuestText.initial(look.title), size: r * (named ? 0.68 : 0.95),
                color: uiColor(ink, alpha: locked ? 0.75 : 1), baseline: metrics.iconY + r * (named ? 0.24 : 0.34),
                cache)
        }
    }

    private static func drawName(
        _ title: String?, radius r: Double, metrics: QuestNodeMetrics, ink: UIColor, _ cache: QuestMapInk
    ) {
        let size = metrics.nameSize
        let name = title ?? String(localized: "No name")
        let lines = cache.lines(of: name, max: max(3, r * 1.62 / size))
        for (index, line) in lines.enumerated() {
            let baseline = r * 0.3 + Double(index) * size * 1.12 + (lines.count < 2 ? size * 0.35 : 0)
            text(line, size: size, color: ink, baseline: baseline, cache)
        }
    }

    private static func drawMarks(
        _ context: CGContext, _ mark: QuestMark, radius r: Double, shape: QuestShape, metrics: QuestNodeMetrics,
        edge: Paint, palette: Palette, _ cache: QuestMapInk
    ) {
        let b = metrics.badgeRadius
        let far = r * 0.74
        func badge(x: Double, y: Double, _ background: Paint, _ ink: UIColor, _ icon: Icon) {
            context.saveGState()
            context.translateBy(x: x, y: y)
            let round = circle(b)
            context.setFillColor(uiColor(background).cgColor)
            context.addPath(round)
            context.fillPath()
            stroke(context, round, uiColor(edge), width: min(1.6, b * 0.16))
            context.scaleBy(x: b * 1.3 / 24, y: b * 1.3 / 24)
            context.translateBy(x: -12, y: -12)
            stroke(context, cache.icon(icon), ink, width: 3.4)
            context.restoreGState()
        }
        let none = shape == .none
        switch mark {
        case .done(let unclaimed):
            badge(x: far, y: far, Paint(0xFFFFFF), uiColor(Paint(0x17623F)), .check)
            if unclaimed { badge(x: far, y: -far, palette.badge, .white, .gift) }
        case .locked:
            badge(x: far, y: far, palette.leave, uiColor(palette.leaveInk), .message)
        case .open:
            // Without an outline nothing else says what state it is in.
            if none { badge(x: far, y: far, palette.ach, uiColor(palette.achInk), .quest) }
        case .half:
            if none {
                context.saveGState()
                context.translateBy(x: far, y: far)
                let round = circle(b)
                fill(context, round, mark, big: true, palette)
                stroke(context, round, uiColor(edge), width: 1.5)
                context.restoreGState()
            }
        }
    }

    // MARK: Pieces

    static func uiColor(_ paint: Paint, alpha: Double = 1) -> UIColor {
        UIColor(
            red: Double(paint.rgb >> 16 & 0xFF) / 255, green: Double(paint.rgb >> 8 & 0xFF) / 255,
            blue: Double(paint.rgb & 0xFF) / 255, alpha: paint.alpha * alpha)
    }

    private static func circle(_ r: Double) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
    }

    private static func stroke(_ context: CGContext, _ path: CGPath, _ color: UIColor, width: Double) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.addPath(path)
        context.strokePath()
    }

    /// Bold and round, centred on x = 0, with its baseline at `baseline`.
    private static func text(
        _ string: String, size: Double, color: UIColor, baseline: Double, _ cache: QuestMapInk
    ) {
        let label = cache.label(string, size: size, color: color)
        label.text.draw(at: CGPoint(x: -label.width / 2, y: baseline - label.ascender))
    }
}

/// One quest as a small picture, for the lists, the name below the map and the details.
struct QuestPicture: View {
    let shape: QuestShape
    let title: String?
    let mark: QuestMark
    let icon: CGImage?
    let size: CGFloat
    /// On a board, where the edge of a locked quest is as on the map.
    var onCork = false

    init(shape: QuestShape, mark: QuestMark, icon: CGImage?, size: CGFloat, onCork: Bool) {
        self.shape = shape
        title = nil
        self.mark = mark
        self.icon = icon
        self.size = size
        self.onCork = onCork
    }

    init(quest: Quest, mark: QuestMark, icon: CGImage?, size: CGFloat) {
        shape = quest.shape
        title = quest.title
        self.mark = mark
        self.icon = icon
        self.size = size
    }

    @Environment(\.palette) private var palette

    var body: some View {
        Canvas { canvas, area in
            canvas.withCGContext { context in
                UIGraphicsPushContext(context)
                defer { UIGraphicsPopContext() }
                context.translateBy(x: area.width / 2, y: area.height / 2)
                // The brown edge of a locked quest does not show on a dark surface.
                let edge = palette.dark && mark == .locked && !onCork ? palette.muted : palette.questEdge
                QuestMapDrawing.drawNode(
                    context, radius: size * 0.4, shape: shape,
                    look: QuestMapLook(mark: mark, title: title, icon: icon), selected: false, named: false,
                    edge: edge, palette: palette, bigText: false, ink: QuestMapInk())
            }
        }
        .frame(width: size, height: size)
        // The row or the heading beside it says the name and the state.
        .accessibilityHidden(true)
    }
}
