#if canImport(SwiftUI)
import SwiftUI

// What the rooms are drawn with, for the app and for a widget.

/// One shape of a drawing, filled, stroked or both.
struct Layer {
    var path: Path
    var fill: Ink?
    var stroke: Ink?
    var style = StrokeStyle()
}

/// A color that follows the palette, or one the design writes out.
enum Ink {
    case themed(KeyPath<Palette, Paint>)
    case fixed(Paint)

    func color(_ palette: Palette) -> Color {
        switch self {
        case .themed(let path): palette[keyPath: path].color
        case .fixed(let paint): paint.color
        }
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, r: CGFloat = 0) -> Path {
    Path(
        roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: r, style: .circular)
}

func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
}

func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path { oval(cx, cy, r, r) }

func fill(_ path: Path, _ color: KeyPath<Palette, Paint>) -> Layer {
    Layer(path: path, fill: .themed(color))
}

/// Round ends unless the design leaves the cap out, which means flat ones.
func stroke(
    _ path: Path, _ color: KeyPath<Palette, Paint>, _ width: CGFloat, cap: CGLineCap = .round,
    dash: [CGFloat] = []
) -> Layer {
    Layer(
        path: path, stroke: .themed(color),
        style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: .round, dash: dash))
}

struct Layers: View {
    let layers: [Layer]
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layers.indices, id: \.self) { index in
                let layer = layers[index]
                if let ink = layer.fill { layer.path.fill(ink.color(palette)) }
                if let ink = layer.stroke { layer.path.stroke(ink.color(palette), style: layer.style) }
            }
        }
    }
}

/// A drawing in its own coordinates, scaled to whatever width it gets.
struct Art: View {
    let box: CGSize
    let layers: [Layer]

    var body: some View {
        GeometryReader { space in
            let scale = min(space.size.width / box.width, space.size.height / box.height)
            Layers(layers: layers)
                .frame(width: box.width, height: box.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The door of the screens that keep you out, with what hangs on it.
struct DoorArt: View {
    enum Sign {
        /// Pair again.
        case key
        /// Not allowed.
        case blocked
    }

    let sign: Sign

    var body: some View {
        Art(box: CGSize(width: 210, height: 330), layers: layers)
    }

    private var layers: [Layer] {
        let door = [
            fill(rect(12, 6, 186, 324, r: 22), \.wood2),
            fill(rect(26, 20, 158, 310, r: 12), \.sofa),
            fill(rect(46, 196, 118, 108, r: 10), \.sofa2),
            fill(circle(164, 178, 9), \.shade),
            stroke(Path(svg: "M105 38L64 74M105 38l41 36"), \.wood2, 4),
            fill(circle(105, 38, 5), \.wood2),
            fill(rect(50, 72, 110, 84, r: 16), \.paper),
        ]
        switch sign {
        case .key:
            let place = CGAffineTransform(translationX: 72, y: 81).scaledBy(x: 2.75, y: 2.75)
            let key = Path(svg: Icon.key.path).applying(place)
            return door + [stroke(key, \.paperInk, 2.2 * 2.75)]
        case .blocked:
            return door + [
                Layer(path: circle(105, 114, 28), fill: .fixed(Paint(0xC2312E))),
                Layer(
                    path: Path(svg: "M91 114h28"), stroke: .fixed(Paint(0xFFFFFF)),
                    style: StrokeStyle(lineWidth: 9, lineCap: .round)),
            ]
        }
    }
}
#endif
