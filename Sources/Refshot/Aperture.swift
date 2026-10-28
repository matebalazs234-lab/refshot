import SwiftUI

/// Refshot's mark: a six-blade camera iris. Our own drawing, chosen to look nothing like Claude's spark.
nonisolated struct ApertureShape: Shape {
    /// Size of the hexagonal hole, as a share of the radius.
    var opening: CGFloat = 0.4

    var animatableData: CGFloat {
        get { opening }
        set { opening = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let hole = Self.hole(center: center, radius: radius * opening)
        var cuts = Path()
        for (start, end) in Self.bladeEdges(hole: hole, center: center, radius: radius) {
            cuts.move(to: start)
            cuts.addLine(to: end)
        }
        var holePath = Path()
        holePath.addLines(hole)
        holePath.closeSubpath()
        let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        // A gap in proportion blurs away below ~10 pt, so it never gets thinner than 1.1 pt.
        // Square caps carry each cut just past the rim, so no sliver of disc is left there.
        let gaps = cuts.strokedPath(StrokeStyle(lineWidth: max(radius * 0.1, 1.1), lineCap: .square))
        return disc.subtracting(holePath).subtracting(gaps)
    }

    /// The iris as lines (rim, then each blade edge), for stroking at menu-bar size where filled blades blur.
    static func outline(in rect: CGRect, opening: CGFloat = 0.42) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        for (start, end) in bladeEdges(hole: hole(center: center, radius: radius * opening), center: center, radius: radius) {
            path.move(to: start)
            path.addLine(to: end)
        }
        return path
    }

    /// Corners of the hexagonal hole, turned slightly so no blade edge is vertical.
    private static func hole(center: CGPoint, radius: CGFloat) -> [CGPoint] {
        (0..<6).map { index in
            let angle = CGFloat(index) * .pi / 3 - .pi / 2 + 0.26
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
    }

    /// Each blade edge starts at a corner of the hole, runs along that side and on to the rim.
    private static func bladeEdges(hole: [CGPoint], center: CGPoint, radius: CGFloat) -> [(CGPoint, CGPoint)] {
        hole.indices.map { index in
            let start = hole[index], next = hole[(index + 1) % hole.count]
            let dx = next.x - start.x, dy = next.y - start.y
            // Solve |start + t·d − center| = radius for the forward root.
            let fx = start.x - center.x, fy = start.y - center.y
            let a = dx * dx + dy * dy, b = 2 * (fx * dx + fy * dy), c = fx * fx + fy * fy - radius * radius
            let t = (-b + (b * b - 4 * a * c).squareRoot()) / (2 * a)
            return (start, CGPoint(x: start.x + dx * t, y: start.y + dy * t))
        }
    }
}

/// The mark, optionally turning while work is in progress, its iris opening and closing.
struct ApertureView: View {
    var size: CGFloat
    var color: Color
    var spinning = false

    /// A full disc looks heavier than the old open spark did, so it sits a little inside its frame.
    private var drawn: CGFloat { size * 0.88 }

    var body: some View {
        if spinning {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                ApertureShape(opening: 0.4 + 0.12 * sin(t * 3))
                    .fill(color)
                    .frame(width: drawn, height: drawn)
                    .rotationEffect(.radians(t * 0.9))
            }
            .frame(width: size, height: size)
        } else {
            ApertureShape().fill(color).frame(width: drawn, height: drawn).frame(width: size, height: size)
        }
    }
}

/// Menu-bar glyph: viewfinder corners around an outlined aperture, stroked like the corners.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            let frame = rect.insetBy(dx: 1.5, dy: 2.5)
            let arm: CGFloat = 4
            let corners: [(CGPoint, CGFloat, CGFloat)] = [
                (CGPoint(x: frame.minX, y: frame.minY), 1, 1),
                (CGPoint(x: frame.maxX, y: frame.minY), -1, 1),
                (CGPoint(x: frame.minX, y: frame.maxY), 1, -1),
                (CGPoint(x: frame.maxX, y: frame.maxY), -1, -1),
            ]
            for (point, dx, dy) in corners {
                context.move(to: CGPoint(x: point.x + arm * dx, y: point.y))
                context.addLine(to: point)
                context.addLine(to: CGPoint(x: point.x, y: point.y + arm * dy))
            }
            context.strokePath()

            let iris = ApertureShape.outline(in: CGRect(x: rect.midX - 5, y: rect.midY - 5, width: 10, height: 10))
            context.addPath(iris.cgPath)
            context.setLineWidth(1)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
