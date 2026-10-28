import AVFoundation
import AppKit
import Observation
import SwiftUI

/// Broad color groups for filtering, derived from the measured palette.
nonisolated enum ColorFamily: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, teal, blue, purple, pink, brown, black, gray, white

    var id: String { rawValue }
    var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var swatch: Color {
        switch self {
        case .red: Color(hex: 0xD64545)
        case .orange: Color(hex: 0xE8853A)
        case .yellow: Color(hex: 0xEBC548)
        case .green: Color(hex: 0x5E9C5A)
        case .teal: Color(hex: 0x2E8C86)
        case .blue: Color(hex: 0x3F72C9)
        case .purple: Color(hex: 0x8656C2)
        case .pink: Color(hex: 0xE0619E)
        case .brown: Color(hex: 0x8A5A3B)
        case .black: Color(hex: 0x1C1B1A)
        case .gray: Color(hex: 0x9A9891)
        case .white: Color(hex: 0xF7F5EE)
        }
    }

    static func of(hex: String) -> ColorFamily {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(digits, radix: 16) ?? 0
        let r = Double((value >> 16) & 0xFF) / 255, g = Double((value >> 8) & 0xFF) / 255, b = Double(value & 0xFF) / 255
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        let lightness = (high + low) / 2
        let saturation = delta < 0.0001 ? 0 : delta / (1 - abs(2 * lightness - 1))

        if lightness < 0.12 { return .black }
        if lightness > 0.9 && saturation < 0.6 { return .white }
        if saturation < 0.14 || delta < 0.06 {
            return lightness < 0.22 ? .black : lightness > 0.85 ? .white : .gray
        }

        var hue: Double
        if high == r { hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if high == g { hue = 60 * ((b - r) / delta + 2) }
        else { hue = 60 * ((r - g) / delta + 4) }
        if hue < 0 { hue += 360 }

        switch hue {
        case 12..<45: return lightness < 0.4 || (saturation < 0.45 && lightness < 0.6) ? .brown : .orange
        case 45..<68: return lightness < 0.3 ? .brown : .yellow
        case 68..<160: return .green
        case 160..<200: return .teal
        case 200..<255: return .blue
        case 255..<290: return .purple
        case 290..<345: return .pink
        default: return lightness > 0.72 ? .pink : .red
        }
    }
}

nonisolated enum ReferenceType {
    static func symbol(_ type: String) -> String {
        switch type {
        case "UI element": "rectangle.on.rectangle"
        case "Layout": "rectangle.3.group"
        case "Product idea": "lightbulb"
        case "Illustration": "paintbrush.pointed"
        case "Typography": "textformat"
        case "Color palette": "paintpalette"
        case "Motion": "film"
        case "Copywriting": "text.quote"
        case "Photography": "camera"
        case "Branding": "seal"
        case "Data viz": "chart.bar"
        default: "square.dashed"
        }
    }
}

nonisolated extension RefRecord {
    var displayTitle: String {
        guard let title = classification?.title, !title.isEmpty else { return isPrivate ? "Private shot" : "Unsorted shot" }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    var primaryType: String? { classification?.types.first }

    var families: Set<ColorFamily> { Set(palette.map { ColorFamily.of(hex: $0.hex) }) }

    var aspect: CGFloat { pixelHeight > 0 ? CGFloat(pixelWidth) / CGFloat(pixelHeight) : 1.5 }

    var isVideo: Bool { video != nil }

    /// Everything a search can match, folded to lowercase ASCII.
    var searchText: String {
        var parts = [displayTitle, userNote ?? "", source?.app ?? "", source?.windowTitle ?? ""]
        if let c = classification { parts += c.types + c.style + c.tags + [c.mood, c.subject, c.note] }
        parts += palette.map(\.hex) + families.map(\.rawValue)
        if isVideo { parts.append("video recording clip motion") }
        return Self.fold(parts.joined(separator: " "))
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }
}

extension Library {
    /// Every reference, newest first. A later index line for the same id wins (it's the reclassified one).
    func all() -> [RefRecord] {
        guard let text = try? String(contentsOf: root.appending(path: "index.jsonl"), encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var byID: [String: RefRecord] = [:]
        for line in text.split(separator: "\n") {
            guard let record = try? decoder.decode(RefRecord.self, from: Data(line.utf8)) else { continue }
            byID[record.id] = record
        }
        return byID.values
            .filter { FileManager.default.fileExists(atPath: url(of: $0).path) }
            .sorted { $0.createdAt > $1.createdAt }
    }
}

/// What the gallery is currently showing.
@Observable
final class GalleryModel {
    enum Scope: Hashable { case all, week, privateOnly, videos }
    enum Sort { case newest, oldest }
    enum Density { case comfortable, compact }

    var query = ""
    var scope: Scope = .all
    var type: String?
    var family: ColorFamily?
    var styles: Set<String> = []
    var source: String?
    var sort: Sort = .newest
    var density: Density = .comfortable
    var selectedID: String?
    /// The reference shown full size, if any.
    var lightboxID: String?

    func openLightbox(_ id: String) {
        selectedID = id
        lightboxID = id
    }

    /// Moves the full-size view (and the selection) to the previous or next reference in `records`.
    func step(_ delta: Int, in records: [RefRecord]) {
        guard let current = lightboxID ?? selectedID,
              let index = records.firstIndex(where: { $0.id == current })
        else { return }
        let next = index + delta
        guard records.indices.contains(next) else { return }
        selectedID = records[next].id
        if lightboxID != nil { lightboxID = records[next].id }
    }

    var hasFilters: Bool {
        !query.isEmpty || scope != .all || type != nil || family != nil || !styles.isEmpty || source != nil
    }

    func clearFilters() {
        query = ""
        scope = .all
        type = nil
        family = nil
        styles = []
        source = nil
    }

    func apply(to records: [RefRecord], now: Date = Date()) -> [RefRecord] {
        let tokens = RefRecord.fold(query).split(separator: " ").map(String.init)
        let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)
        let filtered = records.filter { record in
            switch scope {
            case .all: break
            case .week: if record.createdAt < weekAgo { return false }
            case .privateOnly: if !record.isPrivate { return false }
            case .videos: if !record.isVideo { return false }
            }
            if let type, !(record.classification?.types.contains(type) ?? false) { return false }
            if let family, !record.families.contains(family) { return false }
            if !styles.isEmpty, !styles.isSubset(of: Set(record.classification?.style ?? [])) { return false }
            if let source, record.source?.app != source { return false }
            if !tokens.isEmpty {
                let haystack = record.searchText
                if !tokens.allSatisfy({ haystack.contains($0) }) { return false }
            }
            return true
        }
        return sort == .newest ? filtered : filtered.reversed()
    }
}

/// Thumbnails decoded off the main thread and kept in memory.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    /// Kept for good; only the preview renderer uses it, since NSCache may drop entries at any time.
    private var pinned: [NSString: NSImage] = [:]

    func cached(_ url: URL, maxSide: Int) -> NSImage? { pinned[key(url, maxSide)] ?? cache.object(forKey: key(url, maxSide)) }

    func pin(_ image: NSImage, for url: URL, maxSide: Int) { pinned[key(url, maxSide)] = image }

    func store(_ image: NSImage, for url: URL, maxSide: Int) { cache.setObject(image, forKey: key(url, maxSide)) }

    func image(for url: URL, maxSide: Int) async -> NSImage? {
        if let hit = cached(url, maxSide: maxSide) { return hit }
        guard let image = await Self.decode(url, maxSide: maxSide) else { return nil }
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        store(nsImage, for: url, maxSide: maxSide)
        return nsImage
    }

    private func key(_ url: URL, _ maxSide: Int) -> NSString { "\(maxSide)|\(url.path)" as NSString }

    @concurrent
    private nonisolated static func decode(_ url: URL, maxSide: Int) async -> CGImage? {
        // For a recording, the poster is its middle frame.
        if url.pathExtension.lowercased() == "mp4" {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxSide, height: maxSide)
            return try? await generator.image(at: CMTime(seconds: duration / 2, preferredTimescale: 600)).image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
