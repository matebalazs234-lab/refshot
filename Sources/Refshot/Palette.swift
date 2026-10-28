import CoreGraphics
import Foundation

/// Dominant colors measured from the pixels (k-means on a small sRGB copy), so hex values are exact.
nonisolated enum PaletteExtractor {
    static func swatches(from image: CGImage, count: Int = 5) -> [Swatch] {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }

        var points: [SIMD3<Float>] = []
        points.reserveCapacity(side * side)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 127 {
            points.append(SIMD3(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2])))
        }
        guard !points.isEmpty else { return [] }

        // Deterministic seeds: spread across the image sorted by brightness.
        let k = min(8, points.count)
        let byLuma = points.sorted { luma($0) < luma($1) }
        var centers = (0..<k).map { byLuma[($0 * (byLuma.count - 1)) / max(k - 1, 1)] }
        var assignment = [Int](repeating: 0, count: points.count)

        for _ in 0..<12 {
            for (index, point) in points.enumerated() {
                var best = 0
                var bestDistance = Float.greatestFiniteMagnitude
                for (c, center) in centers.enumerated() {
                    let d = distanceSquared(point, center)
                    if d < bestDistance { bestDistance = d; best = c }
                }
                assignment[index] = best
            }
            var sums = [SIMD3<Float>](repeating: .zero, count: k)
            var counts = [Int](repeating: 0, count: k)
            for (index, point) in points.enumerated() {
                sums[assignment[index]] += point
                counts[assignment[index]] += 1
            }
            for c in 0..<k where counts[c] > 0 { centers[c] = sums[c] / Float(counts[c]) }
        }

        var counts = [Int](repeating: 0, count: k)
        for a in assignment { counts[a] += 1 }

        // Merge near-identical clusters into the bigger one, then keep what matters.
        var clusters = zip(centers, counts).map { (color: $0, count: $1) }.sorted { $0.count > $1.count }
        var merged: [(color: SIMD3<Float>, count: Int)] = []
        for cluster in clusters where cluster.count > 0 {
            if let index = merged.firstIndex(where: { distanceSquared($0.color, cluster.color) < 18 * 18 }) {
                merged[index].count += cluster.count
            } else {
                merged.append(cluster)
            }
        }
        clusters = merged.sorted { $0.count > $1.count }

        let total = Float(points.count)
        let main = clusters.filter { Float($0.count) / total >= 0.02 }.prefix(count)
        var swatches = main.map { Swatch(hex: hex($0.color), share: share($0.count, of: total)) }

        // A small vivid accent (a pink screen on a dark page) is often what a designer is after.
        // k-means averages it away, so look for it separately among the saturated pixels.
        var bins = [(sum: SIMD3<Float>, count: Int)](repeating: (.zero, 0), count: 12)
        for point in points {
            let (hue, saturation, value) = hsv(point)
            guard saturation > 0.45, value > 0.35 else { continue }
            let bin = Int(hue / 30) % 12
            bins[bin].sum += point
            bins[bin].count += 1
        }
        if let accent = bins.filter({ Float($0.count) / total >= 0.004 }).max(by: { $0.count < $1.count }) {
            let color = accent.sum / Float(accent.count)
            if !main.contains(where: { distanceSquared($0.color, color) < 60 * 60 }) {
                swatches.append(Swatch(hex: hex(color), share: share(accent.count, of: total)))
            }
        }
        return swatches
    }

    private static func share(_ count: Int, of total: Float) -> Double {
        max((Double(count) / Double(total) * 100).rounded() / 100, 0.01)
    }

    /// Hue in degrees, saturation and value in 0...1.
    private static func hsv(_ c: SIMD3<Float>) -> (Float, Float, Float) {
        let r = c.x / 255, g = c.y / 255, b = c.z / 255
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        guard delta > 0.0001 else { return (0, 0, high) }
        var hue: Float
        if high == r { hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if high == g { hue = 60 * ((b - r) / delta + 2) }
        else { hue = 60 * ((r - g) / delta + 4) }
        if hue < 0 { hue += 360 }
        return (hue, delta / high, high)
    }

    private static func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    private static func distanceSquared(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return (d * d).sum()
    }

    private static func hex(_ c: SIMD3<Float>) -> String {
        let r = Int(c.x.rounded()).clamped(to: 0...255)
        let g = Int(c.y.rounded()).clamped(to: 0...255)
        let b = Int(c.z.rounded()).clamped(to: 0...255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
