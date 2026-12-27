import Foundation
import WaypostKit

/// The ten outlines of a quest, as the design draws them, around (0, 0).
enum QuestOutline {
    /// `radius` is that of the circle, which the other shapes are about as large as. `none` has the
    /// circle too: it is drawn as a small dot when zoomed out.
    static func commands(_ shape: QuestShape, radius: Double) -> [SVGPath.Command] {
        switch shape {
        case .circle, .none: SVGPath.commands(circle(radius)) ?? []
        case .square: box(radius * 0.9, corner: 0)
        case .rsquare: box(radius * 0.92, corner: radius * 0.36)
        case .diamond: polygon(4, turned: 0, radius: radius * 1.08)
        case .pentagon: polygon(5, turned: -.pi / 2, radius: radius * 1.05)
        case .hexagon: polygon(6, turned: -.pi / 2, radius: radius * 1.03)
        case .octagon: polygon(8, turned: .pi / 8, radius: radius * 1.02)
        case .heart: heart(radius)
        case .gear: gear(radius)
        }
    }

    private static func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    private static func circle(_ r: Double) -> String {
        "M\(-r) 0A\(r) \(r) 0 1 0 \(r) 0A\(r) \(r) 0 1 0 \(-r) 0Z"
    }

    private static func closed(_ points: [CGPoint]) -> [SVGPath.Command] {
        [.move(points[0])] + points.dropFirst().map { .line($0) } + [.close]
    }

    private static func polygon(_ count: Int, turned: Double, radius: Double) -> [SVGPath.Command] {
        closed(
            (0..<count).map { index in
                let angle = turned + Double(index) * 2 * .pi / Double(count)
                return point(cos(angle) * radius, sin(angle) * radius)
            })
    }

    /// Eight teeth.
    private static func gear(_ r: Double) -> [SVGPath.Command] {
        let tooth: [(Double, Double)] = [(-0.25, 0.83), (-0.17, 1.04), (0.17, 1.04), (0.25, 0.83)]
        return closed(
            (0..<8).flatMap { index in
                let angle = Double(index) * .pi / 4 - .pi / 2
                return tooth.map { turn, far in
                    point(cos(angle + turn) * r * far, sin(angle + turn) * r * far)
                }
            })
    }

    /// Half the side is `half`. The corners are the quadratic curves of the design, written as the
    /// cubic ones that are the same.
    private static func box(_ half: Double, corner: Double) -> [SVGPath.Command] {
        let s = half, c = corner
        if c == 0 {
            return closed([point(-s, -s), point(s, -s), point(s, s), point(-s, s)])
        }
        func turn(_ from: CGPoint, _ at: CGPoint, _ to: CGPoint) -> SVGPath.Command {
            func toward(_ end: CGPoint) -> CGPoint {
                point(end.x + (at.x - end.x) * 2 / 3, end.y + (at.y - end.y) * 2 / 3)
            }
            return .curve(to: to, toward(from), toward(to))
        }
        return [
            .move(point(-s + c, -s)),
            .line(point(s - c, -s)),
            turn(point(s - c, -s), point(s, -s), point(s, -s + c)),
            .line(point(s, s - c)),
            turn(point(s, s - c), point(s, s), point(s - c, s)),
            .line(point(-s + c, s)),
            turn(point(-s + c, s), point(-s, s), point(-s, s - c)),
            .line(point(-s, -s + c)),
            turn(point(-s, -s + c), point(-s, -s), point(-s + c, -s)),
            .close,
        ]
    }

    private static func heart(_ r: Double) -> [SVGPath.Command] {
        [
            .move(point(0, r * 0.98)),
            .curve(to: point(0, -r * 0.5), point(-r * 1.5, r * 0.05), point(-r * 1.02, -r * 1.05)),
            .curve(to: point(0, r * 0.98), point(r * 1.02, -r * 1.05), point(r * 1.5, r * 0.05)),
            .close,
        ]
    }
}
