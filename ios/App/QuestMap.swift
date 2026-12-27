import Observation
import SwiftUI
import UIKit
import WaypostKit

/// One chapter of quests, to drag, zoom and tap. It fills its space and is meant to reach under
/// the bars; `insets` says how much of it they cover.
struct QuestMap: View {
    let chapter: QuestChapter
    /// The quests of other chapters that links show.
    let quest: (String) -> Quest?
    let mark: (String) -> QuestMark
    /// The picture of an icon name, `nil` while it has not arrived or if there is none.
    let icon: (String) -> CGImage?
    let insets: EdgeInsets
    @Binding var selected: String?
    let camera: QuestMapCamera

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        chapter: QuestChapter, quest: @escaping (String) -> Quest?, mark: @escaping (String) -> QuestMark,
        icon: @escaping (String) -> CGImage?, insets: EdgeInsets, selected: Binding<String?>, camera: QuestMapCamera
    ) {
        self.chapter = chapter
        self.quest = quest
        self.mark = mark
        self.icon = icon
        self.insets = insets
        _selected = selected
        self.camera = camera
    }

    var body: some View {
        // Asked for here and not in the UIKit view, so that SwiftUI sees what the map depends on.
        var looks: [String: QuestMapLook] = [:]
        var linked: [String: Quest] = [:]
        func look(_ quest: Quest) -> QuestMapLook {
            QuestMapLook(mark: mark(quest.id), title: quest.title, icon: quest.icon.flatMap(icon))
        }
        for one in chapter.quests { looks[one.id] = look(one) }
        for link in chapter.links where looks[link.quest] == nil {
            guard let one = quest(link.quest) else { continue }
            linked[link.quest] = one
            looks[link.quest] = look(one)
        }
        let cork = palette.cork.color
        return QuestMapSurface(
            content: QuestMapContent(
                chapter: chapter, linked: linked, looks: looks, selected: selected, palette: palette,
                // Text made larger than the usual size.
                bigText: typeSize > .large, top: insets.top, bottom: insets.bottom),
            selected: $selected, camera: camera
        )
        // The map fades out under the status bar and the title.
        .overlay(alignment: .top) {
            LinearGradient(colors: [cork, cork.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 64)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Where the map looks, for the button on it and for what is kept for the next time.
@MainActor
@Observable
final class QuestMapCamera {
    /// Updated when the map comes to rest. A map opens here if it is of its chapter.
    var place: QuestPlace?
    /// All of the chapter is on the screen, so the button should zoom in.
    fileprivate(set) var isFitted = false

    @ObservationIgnored fileprivate weak var map: QuestMapUIView?
    /// Asked for while no map could do it, such as before the chapter of a quest is shown.
    @ObservationIgnored fileprivate var waiting = QuestMapWaiting()

    init(place: QuestPlace? = nil) {
        self.place = place
    }

    func showAll() { ask(.showAll) }

    /// To the selected quest, or to what is being done.
    func zoomIn() { ask(.zoomIn) }

    /// `chapter` is the one the quest is of. The map goes there when it shows that chapter.
    func go(to quest: String, in chapter: String) { ask(.go(quest: quest, chapter: chapter)) }

    private func ask(_ request: QuestMapRequest) {
        waiting.asked(request, done: map?.obey(request, animated: true) == true)
    }
}

private struct QuestMapContent {
    let chapter: QuestChapter
    let linked: [String: Quest]
    let looks: [String: QuestMapLook]
    let selected: String?
    let palette: Palette
    let bigText: Bool
    let top, bottom: Double
}

private struct QuestMapSurface: UIViewRepresentable {
    let content: QuestMapContent
    @Binding var selected: String?
    let camera: QuestMapCamera

    func makeUIView(context: Context) -> QuestMapUIView {
        QuestMapUIView()
    }

    func updateUIView(_ view: QuestMapUIView, context: Context) {
        let binding = $selected
        view.onSelect = { binding.wrappedValue = $0 }
        view.attach(camera)
        view.show(content)
    }

    static func dismantleUIView(_ view: QuestMapUIView, coordinator: ()) {
        view.detach()
    }
}

/// The scroll view does the dragging, the zooming and the momentum over an empty view as large as
/// the chapter. Under it the map is drawn in tiles: those on the screen and just around it, which
/// only move while scrolling, so memory does not grow with the chapter. While the zoom changes the
/// old tiles are scaled, over a small drawing of the whole chapter, and drawn anew when it rests.
/// All drawing is on the main thread, a few tiles a frame.
final class QuestMapUIView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// The points of one unit at a zoom scale of 1.
    private static let base = QuestViewport.opened
    private static let flightTime = 0.32
    /// How long one frame draws tiles. Only a single tile that takes longer goes over it.
    static let paintTime = 0.008
    /// How long a zoom must rest before the tiles are drawn for it.
    private static let zoomRest = 0.1

    var onSelect: (String?) -> Void = { _ in }

    private let scroll = UIScrollView()
    private let zoomed = UIView()
    /// Holds the tiles, under the scroll view.
    private let surface = UIView()
    private weak var camera: QuestMapCamera?

    private var content: QuestMapContent?
    private var scene: QuestMapScene?
    private var place = QuestPlace(chapter: "", x: 0, y: 0, unit: 47)
    private var isPlaced = false
    /// Set while the scroll view is being moved from here, when what it reports is half done.
    private var isMoving = false
    private var laidSize = CGSize.zero
    private var flight: (link: CADisplayLink, from: QuestPlace, to: QuestPlace, began: CFTimeInterval)?
    private var tapCounts = false
    private var saidFitted: Bool?
    private var elements: [QuestMapElement] = []

    private var ink = QuestMapInk()
    /// From the bottom: the whole chapter small, the tiles of the last zoom until those of this
    /// one cover the screen, and those of this one.
    private var overview: QuestMapSheet?
    private var stale: QuestMapSheet?
    private var detail: QuestMapSheet?
    /// Where the corner of the chapter's box is on the screen, on a whole pixel.
    private var origin = CGPoint.zero
    /// Nothing drawn before can stay, such as in another appearance.
    private var needsTiles = true
    private var painter: CADisplayLink?
    private var lastUnit = 0.0
    private var unitSince: CFTimeInterval = 0
    /// How long each drawing of tiles held the main thread, in seconds, the latest last.
    var passTimes: [Double] = []
    /// How long each tile took, of the sharp ones and of the small drawing of the chapter.
    var tileTimes: [(isOverview: Bool, seconds: Double)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = false
        // From iOS 26 a scroll view blurs what reaches its edges. Its content here is empty, and
        // the blur falls on the tiles under it.
        if #available(iOS 26.0, *) {
            scroll.topEdgeEffect.isHidden = true
            scroll.leftEdgeEffect.isHidden = true
            scroll.bottomEdgeEffect.isHidden = true
            scroll.rightEdgeEffect.isHidden = true
        }
        zoomed.isUserInteractionEnabled = false
        surface.isUserInteractionEnabled = false
        surface.clipsToBounds = true
        addSubview(surface)
        addSubview(scroll)
        scroll.addSubview(zoomed)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scroll.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: What is shown

    func attach(_ camera: QuestMapCamera) {
        self.camera = camera
        camera.map = self
    }

    func detach() {
        stopFlight()
        stopPainting()
        if camera?.map === self { camera?.map = nil }
    }

    fileprivate func show(_ new: QuestMapContent) {
        let old = content
        content = new
        let newScene = old == nil || old!.chapter != new.chapter || old!.linked != new.linked
        if newScene {
            if old?.chapter.id != new.chapter.id {
                stopFlight()
                isPlaced = false
                saidFitted = nil
            }
            scene = QuestMapScene(chapter: new.chapter, linked: new.linked)
            buildElements()
        }
        backgroundColor = QuestMapDrawing.uiColor(new.palette.cork)
        if newScene || old!.palette != new.palette || old!.bigText != new.bigText {
            needsTiles = true
        } else {
            invalidate(since: old!)
        }
        if newScene || old!.top != new.top || old!.bottom != new.bottom {
            layOut()
        } else if needsTiles {
            moved()
        } else {
            schedulePainting()
        }
        if old != nil && (old!.selected != new.selected || old!.looks != new.looks) { describeElements() }
        obeyWaiting()
    }

    /// Marks the tiles that show something else now than `old` did.
    private func invalidate(since old: QuestMapContent) {
        guard let scene, let content else { return }
        var quests = Set(content.looks.filter { old.looks[$0.key] != $0.value }.keys)
        // A state and the selection also change the color of the lines into the quest.
        var lines = quests.filter { old.looks[$0]?.mark != content.looks[$0]?.mark }
        if old.selected != content.selected {
            for quest in [old.selected, content.selected].compactMap({ $0 }) {
                quests.insert(quest)
                lines.insert(quest)
            }
        }
        guard !quests.isEmpty else { return }
        for sheet in [overview, detail].compactMap({ $0 }) {
            sheet.level.invalidate(
                QuestTiles.changed(scene, unit: sheet.level.unit, quests: quests, linesInto: lines))
        }
        // It would go on showing how things were.
        stale?.layer.removeFromSuperlayer()
        stale = nil
    }

    // MARK: Tiles

    private var screenScale: CGFloat { max(1, traitCollection.displayScale) }

    /// The part of the screen in the points of a level.
    private func seen(by sheet: QuestMapSheet) -> CGRect {
        let ratio = place.unit / sheet.level.unit
        return CGRect(
            x: -origin.x / ratio, y: -origin.y / ratio, width: bounds.width / ratio, height: bounds.height / ratio)
    }

    private var isSharp: Bool {
        guard let detail else { return false }
        return abs(place.unit / detail.level.unit - 1) < 1e-6
    }

    /// Moves what is drawn to where the camera looks.
    private func arrange() {
        guard let viewport, let scene else { return }
        let corner = viewport.screen(scene.bounds.minX, scene.bounds.minY, from: place)
        let scale = screenScale
        // Between two pixels the tiles would be blurred.
        origin = CGPoint(x: (corner.x * scale).rounded() / scale, y: (corner.y * scale).rounded() / scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
        for sheet in [overview, stale, detail].compactMap({ $0 }) {
            let ratio = sheet === detail && isSharp ? 1 : place.unit / sheet.level.unit
            sheet.layer.position = origin
            sheet.layer.transform = CATransform3DMakeScale(ratio, ratio, 1)
        }
        if let detail, isSharp {
            detail.keep(Set(QuestTiles.covering(QuestTiles.around(seen(by: detail)))))
        }
        CATransaction.commit()
    }

    private func sheet(unit: Double) -> QuestMapSheet {
        let sheet = QuestMapSheet(unit: unit)
        surface.layer.addSublayer(sheet.layer)
        return sheet
    }

    /// Starts over, with everything on the screen drawn before it is shown.
    func redrawScreen() {
        guard isPlaced, let scene else { return }
        let began = CACurrentMediaTime()
        needsTiles = false
        for sheet in [overview, stale, detail].compactMap({ $0 }) { sheet.layer.removeFromSuperlayer() }
        ink = QuestMapInk()
        stale = nil
        overview = sheet(unit: QuestTiles.overviewUnit(scene.bounds))
        let new = sheet(unit: place.unit)
        detail = new
        arrange()
        for tile in QuestTiles.covering(seen(by: new)) { paintTile(tile, into: new) }
        note(began)
        schedulePainting()
    }

    /// Tiles for the zoom the map has now come to.
    private func drawForNewZoom() {
        guard let old = detail else { return }
        if old.level.held.isEmpty {
            old.layer.removeFromSuperlayer()
        } else {
            stale?.layer.removeFromSuperlayer()
            old.keep(old.level.held(in: seen(by: old)))
            stale = old
        }
        ink.forgetSizes()
        detail = sheet(unit: place.unit)
        arrange()
    }

    private func paintTile(_ tile: QuestTile, into sheet: QuestMapSheet) {
        guard let scene, let content else { return }
        let began = CACurrentMediaTime()
        defer {
            tileTimes.append((sheet === overview, CACurrentMediaTime() - began))
            if tileTimes.count > 500 { tileTimes.removeFirst(tileTimes.count - 500) }
        }
        let unit = sheet.level.unit
        var image: CGImage?
        if !QuestTiles.isBlank(tile, of: scene, unit: unit) {
            let area = QuestTiles.rect(tile)
            let format = UIGraphicsImageRendererFormat()
            // The small drawing of the whole chapter is only ever a stand-in.
            format.scale = sheet === overview ? min(2, screenScale) : screenScale
            format.opaque = true
            format.preferredRange = .standard
            image =
                UIGraphicsImageRenderer(size: area.size, format: format).image { _ in
                    QuestMapDrawing.draw(
                        scene: scene, looks: content.looks, unit: unit,
                        origin: CGPoint(x: -area.minX, y: -area.minY), selected: content.selected,
                        palette: content.palette, bigText: content.bigText, ink: ink,
                        in: CGRect(origin: .zero, size: area.size))
                }.cgImage
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.show(image, at: tile, background: QuestMapDrawing.uiColor(content.palette.cork).cgColor)
        CATransaction.commit()
    }

    /// One frame's share of drawing: what is on the screen, then the whole chapter small, then
    /// what is just off the screen. Returns whether there is more to do.
    @discardableResult
    func paint(for budget: Double = QuestMapUIView.paintTime) -> Bool {
        // With `needsTiles` the sheets and the order of the quests are still those of what was
        // shown before.
        guard isPlaced, !needsTiles, let scene, detail != nil, let overview else { return false }
        let began = CACurrentMediaTime()
        if place.unit != lastUnit {
            lastUnit = place.unit
            unitSince = began
        }
        if !isSharp && flight == nil && began - unitSince >= Self.zoomRest { drawForNewZoom() }
        guard let detail else { return false }
        let screen = seen(by: detail)
        let area = QuestTiles.overviewArea(scene, unit: overview.level.unit)
        // Scaled tiles get no new neighbours, but what they show is kept true.
        var jobs = (isSharp ? QuestTiles.covering(screen) : Array(detail.level.outOfDate)).map { (detail, $0) }
        jobs += QuestTiles.covering(area).map { (overview, $0) }
        if isSharp { jobs += QuestTiles.covering(QuestTiles.around(screen)).map { (detail, $0) } }
        var drawn = false
        var left = false
        var longest = 0.0
        for (sheet, tile) in jobs where sheet.level.needs(tile) {
            let now = CACurrentMediaTime()
            // At least one, so that the work ends.
            if drawn && !QuestTiles.startsAnother(after: now - began, longest: longest, budget: budget) {
                left = true
                break
            }
            paintTile(tile, into: sheet)
            longest = max(longest, CACurrentMediaTime() - now)
            drawn = true
        }
        if isSharp && detail.level.missing(in: QuestTiles.covering(screen)).isEmpty {
            stale?.layer.removeFromSuperlayer()
            stale = nil
        }
        if drawn { note(began) }
        return left || !isSharp
    }

    private func note(_ began: CFTimeInterval) {
        passTimes.append(CACurrentMediaTime() - began)
        if passTimes.count > 500 { passTimes.removeFirst(passTimes.count - 500) }
    }

    private func schedulePainting() {
        guard painter == nil, window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        painter = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        if !paint() { stopPainting() }
    }

    /// The display link holds the view, so it must end when there is nothing to draw.
    private func stopPainting() {
        painter?.invalidate()
        painter = nil
    }

    // MARK: What the tests look at

    /// Everything on the screen is drawn for where the camera looks, and nothing is moving.
    var isSettled: Bool {
        guard isPlaced, !needsTiles, flight == nil, stale == nil, isSharp, let detail, let overview, let scene else {
            return false
        }
        return detail.level.missing(in: QuestTiles.covering(seen(by: detail))).isEmpty
            && overview.level.missing(
                in: QuestTiles.covering(QuestTiles.overviewArea(scene, unit: overview.level.unit))
            ).isEmpty
    }

    var tileCount: Int {
        [overview, stale, detail].reduce(0) { $0 + ($1?.level.held.count ?? 0) }
    }

    /// What one drawing of the whole screen needs to look the same as the tiles.
    var drawing:
        (unit: Double, origin: CGPoint, looks: [String: QuestMapLook], selected: String?, palette: Palette, bigText: Bool)?
    {
        content.map { (place.unit, origin, $0.looks, $0.selected, $0.palette, $0.bigText) }
    }

    // MARK: Where it looks

    private var viewport: QuestViewport? {
        guard let scene, let content, bounds.width > 0, bounds.height > 0 else { return nil }
        return QuestViewport(
            width: bounds.width, height: bounds.height, top: content.top, bottom: content.bottom, bounds: scene.bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidSize else { return }
        laidSize = bounds.size
        scroll.frame = bounds
        layOut()
        obeyWaiting()
    }

    /// Sets up the scroll view for the chapter and the size of the screen, keeping what is looked at.
    private func layOut() {
        guard let viewport, let scene, let content else { return }
        isMoving = true
        scroll.minimumZoomScale = viewport.minUnit / Self.base
        scroll.maximumZoomScale = QuestViewport.most / Self.base
        scroll.zoomScale = 1
        zoomed.transform = .identity
        zoomed.frame = CGRect(
            x: 0, y: 0, width: scene.bounds.width * Self.base, height: scene.bounds.height * Self.base)
        scroll.contentSize = zoomed.frame.size
        // The middle of the uncovered part can reach every side of the chapter and no further.
        scroll.contentInset = UIEdgeInsets(
            top: viewport.middle, left: viewport.width / 2, bottom: viewport.height - viewport.middle,
            right: viewport.width / 2)
        isMoving = false
        let isNew = !isPlaced
        isPlaced = true
        if isNew {
            move(
                to: viewport.opening(camera?.place, chapter: content.chapter.id, scene: scene) {
                    content.looks[$0]?.mark ?? .locked
                })
            settle()
        } else {
            move(to: viewport.clamped(place))
        }
    }

    private func move(to new: QuestPlace) {
        guard let viewport else { return }
        isMoving = true
        scroll.zoomScale = new.unit / Self.base
        scroll.contentOffset = viewport.offset(of: new)
        isMoving = false
        place = new
        moved()
    }

    private func moved() {
        if needsTiles {
            redrawScreen()
        } else {
            arrange()
            schedulePainting()
        }
        guard let viewport else { return }
        let fitted = viewport.isFitted(place)
        guard fitted != saidFitted else { return }
        saidFitted = fitted
        // Not now: this can be in the middle of an update of SwiftUI.
        Task { @MainActor [weak camera] in camera?.isFitted = fitted }
    }

    private func settle() {
        // A zoom that has ended needs no more waiting before it is drawn.
        unitSince = 0
        lastUnit = place.unit
        let rest = place
        Task { @MainActor [weak camera] in
            if camera?.place != rest { camera?.place = rest }
        }
    }

    private func scrolled() {
        guard !isMoving, isPlaced, let viewport else { return }
        place = viewport.place(
            offsetX: scroll.contentOffset.x, offsetY: scroll.contentOffset.y,
            unit: scroll.zoomScale * Self.base, chapter: place.chapter)
        moved()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { zoomed }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { camera?.waiting.forget() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        // Setting the scale from here can count as zooming too.
        if !isMoving { camera?.waiting.forget() }
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { scrolled() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { scrolled() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { settle() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    // MARK: Going somewhere

    /// Whether it could: there has to be a chapter on the screen, with the quest in it.
    func obey(_ request: QuestMapRequest, animated: Bool) -> Bool {
        guard isPlaced, let scene, let viewport, let content else { return false }
        func node(_ quest: String) -> QuestMapScene.Node? { scene.nodes.first { $0.quest == quest } }
        func close(_ node: QuestMapScene.Node) -> QuestPlace {
            viewport.clamped(
                QuestPlace(chapter: content.chapter.id, x: node.x, y: node.y, unit: QuestViewport.opened))
        }
        switch request {
        case .showAll:
            var all = viewport.fit
            all.chapter = content.chapter.id
            fly(to: all, animated: animated)
        case .zoomIn:
            let aim = content.selected.flatMap(node)
                ?? scene.aim { content.looks[$0]?.mark ?? .locked }.map { scene.nodes[$0] }
            guard let aim else { return false }
            fly(to: close(aim), animated: animated)
        case .go(let quest, let chapter):
            switch scene.go(to: quest, of: chapter, showing: content.chapter.id) {
            case .wait: return false
            case .to(let index): fly(to: close(scene.nodes[index]), animated: animated)
            case .nothing: break
            }
        }
        return true
    }

    private func obeyWaiting() {
        // A chapter that has just opened goes there at once, without flying from where it opened.
        if let camera, let request = camera.waiting.request {
            camera.waiting.asked(request, done: obey(request, animated: false))
        }
    }

    private func fly(to target: QuestPlace, animated: Bool) {
        stopFlight()
        // Ends the momentum of a drag.
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            move(to: target)
            settle()
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(step))
        flight = (link, place, target, CACurrentMediaTime())
        link.add(to: .main, forMode: .common)
    }

    @objc private func step() {
        guard let flight else { return }
        let part = (CACurrentMediaTime() - flight.began) / Self.flightTime
        move(to: QuestViewport.between(flight.from, flight.to, part))
        if part >= 1 {
            stopFlight()
            settle()
        }
    }

    /// The display link holds the view, so it must end with the flight.
    private func stopFlight() {
        flight?.link.invalidate()
        flight = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopFlight()
            stopPainting()
        } else {
            // The window may have another scale than was assumed before.
            needsTiles = needsTiles || detail != nil
            if isPlaced { moved() }
        }
    }

    // MARK: Taps

    /// Every touch comes through here first: it takes over from a flight, and a touch that only
    /// stops the map is not a tap on a quest.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        tapCounts = flight == nil && !scroll.isDecelerating && !scroll.isZooming
        if flight != nil {
            stopFlight()
            settle()
        } else if scroll.isDecelerating {
            // UIKit may not report the end of momentum that a finger stopped without dragging.
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            settle()
        }
        return true
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard tapCounts, isPlaced, let viewport, let scene, let content else { return }
        let result = viewport.tap(tap.location(in: self), in: scene, at: place, selected: content.selected)
        if let move = result.move { fly(to: move, animated: true) }
        if result.selected != content.selected { onSelect(result.selected) }
    }

    // MARK: VoiceOver

    private func buildElements() {
        guard let scene else { return }
        elements = scene.readingOrder.map { index in
            let element = QuestMapElement(accessibilityContainer: scroll)
            element.owner = self
            element.node = index
            return element
        }
        describeElements()
        scroll.accessibilityElements = elements
    }

    /// Changed in place, so that VoiceOver keeps its focus when pictures and states arrive.
    private func describeElements() {
        guard let scene, let content else { return }
        for element in elements where element.node < scene.nodes.count {
            let quest = scene.nodes[element.node].quest
            guard let look = content.looks[quest] else { continue }
            let state =
                switch look.mark {
                case .done(let unclaimed):
                    unclaimed ? String(localized: "Rewards to claim") : String(localized: "Done")
                case .half(let percent): "\(String(localized: "Halfway")) \(percent)%"
                case .open: String(localized: "Can start")
                case .locked: String(localized: "Not ready")
                }
            element.accessibilityLabel = "\(look.title ?? String(localized: "No name")), \(state)"
            element.accessibilityTraits = quest == content.selected ? [.button, .selected] : .button
        }
    }

    fileprivate func screenFrame(of index: Int) -> CGRect {
        guard let scene, let viewport, index < scene.nodes.count else { return .zero }
        let node = scene.nodes[index]
        let center = viewport.screen(node.x, node.y, from: place)
        let r = QuestMapScene.radius(size: node.size, unit: place.unit)
        return UIAccessibility.convertToScreenCoordinates(
            CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2), in: self)
    }

    fileprivate func activate(_ index: Int) {
        guard let scene, index < scene.nodes.count else { return }
        onSelect(scene.nodes[index].quest)
    }

    fileprivate func reveal(_ index: Int) {
        guard let scene, let viewport, index < scene.nodes.count else { return }
        let node = scene.nodes[index]
        let center = viewport.screen(node.x, node.y, from: place)
        let free = CGRect(
            x: 0, y: viewport.top, width: viewport.width, height: viewport.height - viewport.top - viewport.bottom)
        guard !free.contains(center) else { return }
        var there = place
        (there.x, there.y) = (node.x, node.y)
        fly(to: viewport.clamped(there), animated: false)
    }
}

/// The tiles of one zoom, in a layer whose points are those of the level.
private final class QuestMapSheet {
    var level: QuestTileLevel
    let layer = CALayer()
    private var tiles: [QuestTile: CALayer] = [:]

    init(unit: Double) {
        level = QuestTileLevel(unit: unit)
        layer.anchorPoint = .zero
    }

    /// Without a picture the tile is only background, and is still opaque: nothing drawn for
    /// another zoom shows through it.
    func show(_ image: CGImage?, at tile: QuestTile, background: CGColor) {
        let one = tiles[tile] ?? CALayer()
        if tiles[tile] == nil {
            one.frame = QuestTiles.rect(tile)
            layer.addSublayer(one)
            tiles[tile] = one
        }
        one.contents = image
        one.contentsScale = image.map { Double($0.width) / QuestTiles.side } ?? 1
        one.backgroundColor = image == nil ? background : nil
        level.drawn(tile)
    }

    func keep(_ wanted: Set<QuestTile>) {
        for tile in level.evict(keeping: wanted) { tiles.removeValue(forKey: tile)?.removeFromSuperlayer() }
    }
}

/// One quest for VoiceOver. Its frame is worked out when asked, as the map moves under it.
private final class QuestMapElement: UIAccessibilityElement {
    weak var owner: QuestMapUIView?
    var node = 0

    override var accessibilityFrame: CGRect {
        get { owner?.screenFrame(of: node) ?? .zero }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        owner?.activate(node)
        return owner != nil
    }

    override func accessibilityElementDidBecomeFocused() {
        owner?.reveal(node)
    }
}
