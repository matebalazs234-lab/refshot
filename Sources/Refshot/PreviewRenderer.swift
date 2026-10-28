import SwiftUI

/// Renders the app's surfaces with sample data, for checking the design without touching the screen.
enum PreviewRenderer {
    static func run(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = AppModel(preview: true)
        model.recents = sampleRecents

        render(MenuPanelView().environment(model), name: "menu", to: folder)
        model.recents = []
        model.hasAPIKey = false
        render(MenuPanelView().environment(model), name: "menu-empty", to: folder)
        model.hasAPIKey = true
        render(OverlayToolbar().environment(model).background(Color(white: 0.3)), name: "overlay-toolbar", to: folder)
        model.captureKind = .video
        render(OverlayToolbar().environment(model).background(Color(white: 0.3)), name: "overlay-toolbar-video", to: folder)
        model.captureKind = .photo
        render(
            RecordingControlsView(startedAt: Date().addingTimeInterval(-7), limit: 30, shortcut: "F5", onStop: {}, onCancel: {}),
            name: "recording-controls", to: folder
        )
        render(SettingsView().environment(model), name: "settings", to: folder)

        let toast = ToastModel()
        toast.content = ToastContent(
            title: "Sent to Claude", subtitle: "Filing it by type, style and color…",
            thumbnail: sampleImage([0xF4E1D2, 0xE8A87C, 0x2B2D42]), palette: ["#F4E1D2", "#E8A87C", "#2B2D42"], working: true
        )
        render(ToastView(model: toast), name: "toast-working", to: folder)
        let done = ToastModel()
        done.content = ToastContent(
            title: "Sent to Claude", subtitle: "Pastel pricing cards · soft gradient, editorial serif",
            thumbnail: sampleImage([0xF4E1D2, 0xE8A87C, 0x2B2D42]), chips: ["UI element", "Layout"],
            palette: ["#F4E1D2", "#E8A87C", "#2B2D42", "#FFFFFF"], action: .discard("sample")
        )
        render(ToastView(model: done), name: "toast-done", to: folder)

        // Gallery, with thumbnails put straight into the cache so nothing is read from disk.
        let library = AppModel(preview: true)
        let records = sampleRecords
        for (record, colors) in zip(records, sampleColors) {
            let url = Library(root: library.libraryRoot).videoURL(of: record) ?? Library(root: library.libraryRoot).url(of: record)
            let image = sampleImage(colors, size: NSSize(width: record.pixelWidth / 4, height: record.pixelHeight / 4))
            ThumbnailCache.shared.pin(image, for: url, maxSide: 900)
            ThumbnailCache.shared.pin(image, for: url, maxSide: 1400)
        }
        library.references = records
        library.references[0].userNote = "Colors, One element: the pink CRT screen against the dark green"
        let size = (width: CGFloat(1240), height: CGFloat(800))
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "gallery", to: folder)
        library.gallery.selectedID = records[0].id
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "gallery-selected", to: folder)
        library.gallery.openLightbox(records[1].id)
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "lightbox", to: folder)
        library.gallery.lightboxID = nil
        library.gallery.selectedID = records[0].id
        library.gallery.selectedID = "sample-9"
        library.references[9].classificationError = "macOS didn't let Refshot read the API key from the Keychain (code -25293). Try again and choose Always Allow."
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "gallery-unclassified", to: folder)
        library.gallery.selectedID = nil
        library.gallery.type = "Illustration"
        library.gallery.styles = ["pastel"]
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "gallery-filtered", to: folder)
        library.gallery.clearFilters()
        library.references = []
        render(GalleryView().environment(library).frame(width: size.width, height: size.height), name: "gallery-empty", to: folder)

        let bubble = NoteBubbleModel()
        bubble.thumbnail = sampleImage(sampleColors[4], size: NSSize(width: 400, height: 250))
        bubble.focus = ["Colors"]
        bubble.countdownStart = Date()
        render(NoteBubbleView(model: bubble, onSubmit: {}, onSkip: {}, onDiscard: {}, onActivity: {}), name: "note-bubble", to: folder)

        let icon = ImageRenderer(content: AppIconView())
        icon.scale = 0.25
        if let image = icon.cgImage, let png = ImageCodec.png(image) { try? png.write(to: folder.appending(path: "icon.png")) }
        print("Wrote previews to \(folder.path)")
    }

    private static let sampleColors: [[UInt32]] = [
        [0x02151B, 0x0B3F35, 0x627D5C, 0xE0307A],
        [0xF4E1D2, 0xE8A87C, 0x2B2D42],
        [0xE9EDC9, 0xCCD5AE, 0x6B705C],
        [0x111111, 0xF5F5F5, 0xFF4D00],
        [0x0F1115, 0x3A86FF, 0xFFBE0B],
        [0xFFF8E7, 0xD97757, 0x3D3929],
        [0xDDE5F0, 0x8FA7C7, 0x1E2A3A],
        [0xCFE3F5, 0xF7C59F, 0x2A4D69],
        [0xEDEDF2, 0xB7B7C9, 0x5B5BD6],
        [0x27292B, 0x1B1D1F, 0x4E4F51],
    ]

    private static var sampleRecords: [RefRecord] {
        let specs: [(String, [String], [String], String, Int, Int, String, Bool)] = [
            ("pixel crt footer", ["Illustration", "UI element"], ["pixel art", "retro CRT", "dark monospace"], "nostalgic, calm", 1793, 1132, "Safari", false),
            ("pastel pricing cards", ["UI element", "Layout"], ["soft gradient", "editorial serif", "pastel"], "gentle, premium", 1400, 1000, "Arc", false),
            ("botanical line illustration", ["Illustration"], ["hand-drawn", "line art", "pastel"], "quiet, organic", 900, 1200, "Safari", false),
            ("brutalist type poster", ["Typography", "Branding"], ["brutalist", "bold grotesk", "high contrast"], "loud", 1000, 1400, "Figma", false),
            ("dense analytics dashboard", ["Data viz", "Layout"], ["dense dashboard", "dark mode", "neon accents"], "focused", 1600, 1000, "Chrome", false),
            ("onboarding checklist idea", ["Product idea", "UI element"], ["friendly", "rounded", "warm"], "encouraging", 1200, 900, "Claude", false),
            ("", [], [], "", 1200, 800, "Mail", true),
            ("isometric warehouse scene", ["Illustration"], ["flat isometric", "soft shadows", "pastel"], "cheerful", 1400, 1050, "Safari", false),
            ("glass navigation bar", ["UI element"], ["glassmorphism", "blur", "minimal"], "airy", 1600, 700, "Safari", false),
            ("", [], [], "", 828, 582, "Safari", false),
        ]
        let records: [RefRecord] = specs.enumerated().map { index, spec in
            let colors = sampleColors[index]
            let classification = spec.0.isEmpty ? nil : Classification(
                title: spec.0, types: spec.1, style: spec.2, mood: spec.3,
                subject: "Sample reference \(index + 1)", note: "The way the accent color carries the whole composition is worth borrowing.",
                tags: ["sample", spec.6.lowercased()]
            )
            return RefRecord(
                id: "sample-\(index)", file: "2026-10/sample-\(index).png",
                createdAt: Date().addingTimeInterval(Double(-index) * 9 * 3600), mode: spec.7 ? .privately : .both,
                isPrivate: spec.7, source: SourceInfo(app: spec.6, bundleID: nil, windowTitle: nil),
                pixelWidth: spec.4, pixelHeight: spec.5,
                palette: colors.enumerated().map { Swatch(hex: String(format: "#%06X", $1), share: $0 == 0 ? 0.6 : 0.4 / Double(colors.count - 1)) },
                classification: classification, model: classification == nil ? nil : Classifier.model
            )
        }
        // One screen recording among them.
        var withVideo = records
        withVideo[4].video = "2026-10/sample-4.mp4"
        withVideo[4].durationSeconds = 12.4
        return withVideo
    }

    private static func render(_ view: some View, name: String, to folder: URL) {
        for (scheme, suffix) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            let renderer = ImageRenderer(content: view.claudeThemed().environment(\.colorScheme, scheme).environment(\.isPreviewRendering, true))
            renderer.scale = 2
            guard let image = renderer.cgImage, let png = ImageCodec.png(image) else { continue }
            try? png.write(to: folder.appending(path: "\(name)-\(suffix).png"))
        }
    }

    private static var sampleRecents: [RecentItem] {
        let samples: [([UInt32], String?, [String], Bool, Bool)] = [
            ([0xF4E1D2, 0xE8A87C, 0x2B2D42], "pastel pricing cards", ["UI element"], false, false),
            ([0x0F1115, 0x3A86FF, 0xFFBE0B], nil, [], false, true),
            ([0xE9EDC9, 0xCCD5AE, 0x6B705C], "botanical line illustration", ["Illustration"], false, false),
            ([0x111111, 0xF5F5F5, 0xFF4D00], "brutalist type poster", ["Typography"], false, false),
            ([0xDDE5F0, 0x8FA7C7, 0x1E2A3A], nil, [], true, false),
            ([0xFFF8E7, 0xD97757, 0x3D3929], "onboarding checklist idea", ["Product idea"], false, false),
        ]
        return samples.enumerated().map { index, sample in
            RecentItem(
                id: "\(index)", fileURL: URL(fileURLWithPath: "/tmp/\(index).png"), thumbnail: sampleImage(sample.0, size: index == 0 ? NSSize(width: 900, height: 140) : NSSize(width: 240, height: 160)),
                title: sample.1, types: sample.2, palette: sample.0.map { String(format: "#%06X", $0) },
                isPrivate: sample.3, isWorking: sample.4
            )
        }
    }

    /// A fake "screenshot": a gradient ground, a few cards, an accent dot.
    private static func sampleImage(_ colors: [UInt32], size: NSSize = NSSize(width: 240, height: 160)) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
                NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
            }
            NSGradient(starting: color(colors[0]), ending: color(colors[min(1, colors.count - 1)]))?.draw(in: rect, angle: -70)
            let unit = min(rect.width, rect.height)
            color(colors[min(2, colors.count - 1)], 0.9).setFill()
            NSBezierPath(roundedRect: CGRect(x: unit * 0.1, y: rect.height - unit * 0.22, width: rect.width * 0.45, height: unit * 0.07),
                         xRadius: unit * 0.02, yRadius: unit * 0.02).fill()
            NSColor.white.withAlphaComponent(0.8).setFill()
            for column in 0..<3 {
                let width = (rect.width - unit * 0.2 - unit * 0.08) / 3
                let card = CGRect(x: unit * 0.1 + CGFloat(column) * (width + unit * 0.04), y: unit * 0.12, width: width, height: rect.height * 0.5)
                NSBezierPath(roundedRect: card, xRadius: unit * 0.03, yRadius: unit * 0.03).fill()
            }
            color(colors[colors.count - 1]).setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.width - unit * 0.22, y: rect.height - unit * 0.24, width: unit * 0.12, height: unit * 0.12)).fill()
            return true
        }
    }
}
