import SwiftUI

// MARK: - Isometric drawing kernel

/// A Swift port of the isometric-technical-drawing skill's kernel (scripts/isometric.js), by Smintfy:
/// https://github.com/Smintfy/skills/tree/main/skills/isometric-technical-drawing. It keeps the original's function
/// names. Only the parts the gesture drawings use are ported: `rrect`, `fit`, `iso`, `slab`,
/// `cylinder`, `ring`, `seg` and `shift`.
///
/// World axes: x runs to the lower right on screen, y to the lower left, z straight up. A box shows its
/// top, its "left" face (at its largest y) and its "right" face (at its largest x).
enum Iso {
    static let cos30 = cos(Double.pi / 6)

    struct Box {
        var x: Double, y: Double, z: Double, w: Double, d: Double, h: Double, r: Double = 0
    }

    /// The faces a viewer sees, in the order they paint: `left` and `right` filled, `edges` stroked,
    /// then `top` filled and stroked.
    struct Faces {
        var left = Path(), right = Path(), edges = Path(), top = Path()
    }

    /// The outline of a rounded rectangle on the ground plane. It starts at the point furthest left on
    /// screen and runs through the front corner, so `points[0...split]` is the half facing the viewer
    /// and `points[mid]` is the front corner itself.
    static func rrect(_ x: Double, _ y: Double, _ w: Double, _ d: Double, _ r: Double = 0, n: Int = 6)
        -> (points: [CGPoint], mid: Int, split: Int) {
        let arcs: [(Double, Double, Double, Double)] = [
            (x + r, y + d - r, 135, 90),
            (x + w - r, y + d - r, 90, 0),
            (x + w - r, y + r, 0, -45),
            (x + w - r, y + r, -45, -90),
            (x + r, y + r, -90, -180),
            (x + r, y + d - r, -180, -225),
        ]
        var points: [CGPoint] = []
        var mid = 0, split = 0
        for (arc, (cx, cy, from, to)) in arcs.enumerated() {
            var steps = r > 0 ? max(2, Int((Double(n) * abs(to - from) / 90).rounded())) : 1
            // The front corner needs a point of its own, where the left and right faces meet.
            if arc == 1 && steps % 2 == 1 { steps += 1 }
            // The third and fourth arcs share a centre, so the fourth skips the point they share.
            for step in (arc == 3 ? 1 : 0)...steps {
                let angle = (from + (to - from) * Double(step) / Double(steps)) * .pi / 180
                points.append(CGPoint(x: cx + r * cos(angle), y: cy + r * sin(angle)))
                if arc == 1 && step * 2 == steps { mid = points.count - 1 }
            }
            if arc == 2 { split = points.count - 1 }
        }
        return (points, mid, split)
    }

    private static func corners(_ b: Box) -> [(Double, Double, Double)] {
        [0, b.w].flatMap { dx in [0, b.d].flatMap { dy in [0, b.h].map { dz in (b.x + dx, b.y + dy, b.z + dz) } } }
    }

    /// The scale and origin that fit `boxes` into `width` points with `pad` around them, so strokes keep
    /// their true width. Pass every box at every place it can reach, so moving parts stay in the frame.
    static func fit(_ boxes: [Box], width: Double, pad: Double = 0)
        -> (scale: Double, origin: CGPoint, width: Double, height: Double) {
        let unit = Projection(scale: 1, origin: .zero)
        let pts = boxes.flatMap { corners($0).map { unit.iso($0.0, $0.1, $0.2) } }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let (minX, maxX, minY, maxY) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
        let scale = (width - 2 * pad) / (maxX - minX)
        return (scale, CGPoint(x: pad - minX * scale, y: pad - minY * scale), width,
                ((maxY - minY) * scale + 2 * pad).rounded(.up))
    }

    /// A projection with its scale and origin baked in (`createIso` in the kernel).
    struct Projection {
        let scale: Double
        let origin: CGPoint

        func iso(_ x: Double, _ y: Double, _ z: Double = 0) -> CGPoint {
            CGPoint(x: origin.x + (x - y) * Iso.cos30 * scale, y: origin.y + ((x + y) / 2 - z) * scale)
        }

        func pathOf(_ points: [CGPoint], close: Bool = true) -> Path {
            var p = Path()
            p.addLines(points)
            if close { p.closeSubpath() }
            return p
        }

        /// A line between two screen points.
        func seg(_ a: CGPoint, _ b: CGPoint) -> Path {
            var p = Path(); p.move(to: a); p.addLine(to: b); return p
        }

        /// A solid box, rounded or not. `frontEdge: false` leaves out the upright line at the front corner.
        func slab(_ b: Box, frontEdge: Bool = true) -> Faces {
            let (points, mid, split) = Iso.rrect(b.x, b.y, b.w, b.d, b.r)
            let front = Array(points[0...split])
            let low = front.map { iso($0.x, $0.y, b.z) }
            let high = front.map { iso($0.x, $0.y, b.z + b.h) }
            var f = Faces()
            f.left = pathOf(Array(low[0...mid]) + Array(high[0...mid]).reversed())
            f.right = pathOf(Array(low[mid...]) + Array(high[mid...]).reversed())
            f.edges = pathOf(low, close: false)
            for i in (frontEdge ? [0, mid, split] : [0, split]) { f.edges.addPath(seg(low[i], high[i])) }
            f.top = pathOf(points.map { iso($0.x, $0.y, b.z + b.h) })
            return f
        }

        /// An upright cylinder centred on (x, y).
        func cylinder(x: Double, y: Double, z: Double, radius: Double, h: Double) -> Faces {
            slab(Box(x: x - radius, y: y - radius, z: z, w: 2 * radius, d: 2 * radius, h: h, r: radius),
                 frontEdge: false)
        }

        /// A flat circle of radius r around a world point, lying on the ground plane at its height.
        func ring(_ cx: Double, _ cy: Double, _ cz: Double, _ r: Double, n: Int = 40) -> Path {
            pathOf((0..<n).map { k in
                let a = Double(k) / Double(n) * 2 * .pi
                return iso(cx + r * cos(a), cy + r * sin(a), cz)
            })
        }

        /// The screen offset that moves a part by (dx, dy, dz) world units.
        func shift(_ dx: Double = 0, _ dy: Double = 0, _ dz: Double = 0) -> CGSize {
            let a = iso(0, 0, 0), b = iso(dx, dy, dz)
            return CGSize(width: b.x - a.x, height: b.y - a.y)
        }
    }
}
