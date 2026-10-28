import SwiftUI

/// Clay viewfinder corners around a camera aperture, on an ivory squircle.
struct AppIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xFDFCF8), Color(hex: 0xEEEADF)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.22), radius: 18, y: 10)
            ViewfinderCorners(arm: 132)
                .stroke(Color(hex: 0xD97757), style: StrokeStyle(lineWidth: 40, lineCap: .round, lineJoin: .round))
                .frame(width: 520, height: 520)
            ApertureShape()
                .fill(LinearGradient(colors: [Color(hex: 0xE38D6E), Color(hex: 0xC96442)], startPoint: .top, endPoint: .bottom))
                .frame(width: 240, height: 240)
        }
        .frame(width: 1024, height: 1024)
    }
}

nonisolated struct ViewfinderCorners: Shape {
    var arm: CGFloat

    func path(in rect: CGRect) -> Path {
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        var path = Path()
        for (corner, dx, dy) in corners {
            path.move(to: CGPoint(x: corner.x + arm * dx, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + arm * dy))
        }
        return path
    }
}

enum AppIcon {
    /// Writes an .iconset folder for `iconutil -c icns`.
    static func writeIconset(to folder: URL) {
        let renderer = ImageRenderer(content: AppIconView())
        renderer.scale = 1
        guard let master = renderer.cgImage else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sizes: [(String, Int)] = [
            ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
            ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
        ]
        for (name, side) in sizes {
            guard let image = resized(master, to: side), let png = ImageCodec.png(image) else { continue }
            try? png.write(to: folder.appending(path: "icon_\(name).png"))
        }
    }

    private static func resized(_ image: CGImage, to side: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
