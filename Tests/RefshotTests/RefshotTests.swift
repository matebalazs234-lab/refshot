import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import Refshot

@Test(arguments: [
    ("Pastel pricing cards", "pastel-pricing-cards"),
    ("Árvíztűrő tükörfúrógép!", "arvizturo-tukorfurogep"),
    ("  isometric / warehouse — illustration ", "isometric-warehouse-illustration"),
])
func `slug is lowercase ascii with dashes`(input: String, expected: String) {
    #expect(Slug.make(input) == expected)
}

@Test func `palette measures the real colors and their shares`() throws {
    let image = try #require(stripes([(0xD97757, 3), (0x1F1E1D, 1)]))
    let swatches = PaletteExtractor.swatches(from: image)
    #expect(swatches.count == 2)
    #expect(swatches.first?.hex == "#D97757")
    #expect(abs((swatches.first?.share ?? 0) - 0.75) < 0.03)
    #expect(swatches.last?.hex == "#1F1E1D")
}

@Test func `a small vivid accent is kept even under the main threshold`() throws {
    let image = try #require(stripes([(0x0B3F35, 59), (0xE0307A, 1)]))
    let swatches = PaletteExtractor.swatches(from: image)
    let families = swatches.map { ColorFamily.of(hex: $0.hex) }
    #expect(families.contains(.pink))
    #expect(families.first == .teal)
}

@Test(arguments: [
    ("#02151B", ColorFamily.black), ("#0B3F35", .teal), ("#627D5C", .green), ("#E0307A", .pink),
    ("#FAF9F5", .white), ("#9A9891", .gray), ("#D97757", .orange), ("#8A5A3B", .brown), ("#3F72C9", .blue),
])
func `hex colors fall into the expected family`(hex: String, family: ColorFamily) {
    #expect(ColorFamily.of(hex: hex) == family)
}

@Test func `gallery filters combine type, color, style and words`() {
    func record(_ id: String, types: [String], style: [String], palette: [String], app: String) -> RefRecord {
        RefRecord(
            id: id, file: "2026-10/\(id).png", createdAt: Date(), mode: .both, isPrivate: false,
            source: SourceInfo(app: app), pixelWidth: 100, pixelHeight: 100,
            palette: palette.map { Swatch(hex: $0, share: 0.5) },
            classification: Classification(title: id, types: types, style: style, mood: "", subject: "", note: "", tags: []),
            model: nil
        )
    }
    let records = [
        record("crt", types: ["Illustration", "UI element"], style: ["pixel art"], palette: ["#02151B", "#E0307A"], app: "Safari"),
        record("cards", types: ["UI element"], style: ["pastel"], palette: ["#F4E1D2"], app: "Arc"),
    ]
    let gallery = GalleryModel()
    gallery.type = "UI element"
    #expect(gallery.apply(to: records).map(\.id) == ["crt", "cards"])
    gallery.family = .pink
    #expect(gallery.apply(to: records).map(\.id) == ["crt"])
    gallery.clearFilters()
    gallery.query = "PIXEL safari"
    #expect(gallery.apply(to: records).map(\.id) == ["crt"])
    gallery.query = "pixel arc"
    #expect(gallery.apply(to: records).isEmpty)
}

@Test func `library saves, renames, indexes and reads back`() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "refshot-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = Library(root: root)
    let image = try #require(stripes([(0xFAF9F5, 1)]))
    let png = try #require(ImageCodec.png(image))

    var record = RefRecord(
        id: "2026-10-17_193512", file: "", createdAt: Date(timeIntervalSince1970: 1_792_260_912), mode: .both,
        isPrivate: false, source: SourceInfo(app: "Safari", bundleID: "com.apple.Safari", windowTitle: "Dribbble"),
        pixelWidth: image.width, pixelHeight: image.height, palette: [Swatch(hex: "#FAF9F5", share: 1)],
        classification: nil, model: nil
    )
    try library.save(png: png, record: &record)
    #expect(record.file.hasSuffix("/2026-10-17_193512.png"))
    #expect(FileManager.default.fileExists(atPath: library.sidecarURL(of: record).path))

    record.classification = Classification(
        title: "pastel pricing cards", types: ["UI element"], style: ["soft"], mood: "calm",
        subject: "pricing", note: "nice", tags: ["pricing"]
    )
    try library.rename(&record, slug: Slug.make("pastel pricing cards"))
    #expect(record.file.hasSuffix("/2026-10-17_193512_pastel-pricing-cards.png"))
    // Classifying again with the same title keeps the same file instead of making a "-2" copy.
    try library.rename(&record, slug: Slug.make("pastel pricing cards"))
    #expect(record.file.hasSuffix("/2026-10-17_193512_pastel-pricing-cards.png"))
    try library.finalize(record)

    let readBack = library.recent(limit: 5)
    #expect(readBack.count == 1)
    #expect(readBack.first?.classification?.types == ["UI element"])
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "README.md").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "2026-10/2026-10-17_193512.json").path))

    // A failed retry is recorded, and the newest index line for an id wins.
    var failed = readBack[0]
    failed.classificationError = "The API answered with HTTP 529."
    try library.finalize(failed)
    #expect(library.all().count == 1)
    #expect(library.all().first?.classificationError == "The API answered with HTTP 529.")

    // A second capture in the same second gets its own file instead of overwriting.
    var second = record
    second.file = ""
    try library.save(png: png, record: &second)
    #expect(second.file.hasSuffix("/2026-10-17_193512.png"))
    var third = second
    third.file = ""
    try library.save(png: png, record: &third)
    #expect(third.file.hasSuffix("/2026-10-17_193512-2.png"))
}

@Test func `trashed references drop out of the library and come back on restore`() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "refshot-trash-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = Library(root: root)
    let image = try #require(stripes([(0x3F72C9, 1)]))
    var record = RefRecord(
        id: "2026-10-18_101010", file: "", createdAt: Date(), mode: .library, isPrivate: false, source: nil,
        pixelWidth: image.width, pixelHeight: image.height, palette: [], classification: nil, model: nil
    )
    try library.save(png: try #require(ImageCodec.png(image)), record: &record)
    try library.finalize(record)
    #expect(library.all().count == 1)

    let trashed = try library.trash(record)
    defer {
        try? FileManager.default.removeItem(at: trashed.image)
        if let sidecar = trashed.sidecar { try? FileManager.default.removeItem(at: sidecar) }
    }
    #expect(library.all().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: library.url(of: record).path))

    try library.restore(record, from: trashed)
    #expect(library.all().map(\.id) == ["2026-10-18_101010"])
    #expect(FileManager.default.fileExists(atPath: library.sidecarURL(of: record).path))
}

/// Vertical stripes; weights set how much of the width each color takes.
private func stripes(_ colors: [(UInt32, Int)]) -> CGImage? {
    let total = colors.reduce(0) { $0 + $1.1 }
    let width = 40 * total
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    var x = 0
    for (hex, weight) in colors {
        context.setFillColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                             blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: 40 * weight, height: 40))
        x += 40 * weight
    }
    return context.makeImage()
}

@Test func `the note combines picked focus chips with what was typed`() {
    let bubble = NoteBubbleModel()
    #expect(bubble.note == nil)
    bubble.focus = ["Layout", "Colors"]
    #expect(bubble.note == "Colors, Layout")
    bubble.text = "  the donut chart  "
    #expect(bubble.note == "Colors, Layout: the donut chart")
    bubble.focus = []
    #expect(bubble.note == "the donut chart")
}

@Test func `function keys stand alone, letters need a modifier`() {
    #expect(Shortcut(keyCode: 96, modifiers: 0, keyLabel: "F5").isAllowed)          // kVK_F5
    #expect(Shortcut(keyCode: 105, modifiers: 0, keyLabel: "F13").isAllowed)        // kVK_F13
    #expect(Shortcut(keyCode: 176, modifiers: 0, keyLabel: "🎤").isAllowed)         // Dictation key
    #expect(!Shortcut(keyCode: 1, modifiers: 0, keyLabel: "S").isAllowed)            // plain S
    #expect(!Shortcut(keyCode: 1, modifiers: 512, keyLabel: "S").isAllowed)          // ⇧S still types
    #expect(Shortcut.standard.isAllowed)
    #expect(Shortcut.standard.display == "⌃⌥S")
}


@Test func `a real recording gives six frames and a three-by-two contact sheet`() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "refshot-test-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await writeTestVideo(to: url, seconds: 2, size: CGSize(width: 320, height: 200))

    let clip = try await VideoFrames.load(url)
    #expect(clip.frames.count == 6)
    #expect(abs(clip.duration - 2) < 0.2)
    #expect(clip.size == CGSize(width: 320, height: 200))
    #expect(clip.frames.map(\.time) == clip.frames.map(\.time).sorted())

    let sheet = try #require(VideoFrames.contactSheet(clip.frames))
    #expect(sheet.width == 3 * 640 + 4 * 8)
    #expect(sheet.height == 2 * 400 + 3 * 8)
    #expect(VideoFrames.clock(7.46, tenths: true) == "0:07.5")
    #expect(VideoFrames.clock(65) == "1:05")
}

@Test func `a recording moves, renames and trashes together with its contact sheet`() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "refshot-video-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = Library(root: root)
    let temporary = FileManager.default.temporaryDirectory.appending(path: "refshot-take-\(UUID().uuidString).mp4")
    try await writeTestVideo(to: temporary, seconds: 1, size: CGSize(width: 160, height: 100))
    let sheet = try #require(stripes([(0x202020, 1)]))

    var record = RefRecord(
        id: "2026-10-18_120000", file: "", createdAt: try #require(Library.idFormatter.date(from: "2026-10-18_120000")),
        mode: .library, isPrivate: false, source: nil,
        pixelWidth: 160, pixelHeight: 100, palette: [], classification: nil, model: nil, durationSeconds: 1
    )
    try library.save(png: try #require(ImageCodec.png(sheet)), record: &record)
    try library.attachVideo(from: temporary, record: &record)
    #expect(record.video == "2026-10/2026-10-18_120000.mp4")
    #expect(!FileManager.default.fileExists(atPath: temporary.path))

    try library.rename(&record, slug: "card-stack-transition")
    #expect(record.video == "2026-10/2026-10-18_120000_card-stack-transition.mp4")
    #expect(FileManager.default.fileExists(atPath: try #require(library.videoURL(of: record)).path))
    try library.finalize(record)

    let trashed = try library.trash(record)
    defer { for url in [trashed.image, trashed.sidecar, trashed.video].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) } }
    #expect(!FileManager.default.fileExists(atPath: try #require(library.videoURL(of: record)).path))
    try library.restore(record, from: trashed)
    #expect(FileManager.default.fileExists(atPath: try #require(library.videoURL(of: record)).path))
    #expect(library.all().first?.durationSeconds == 1)
}

/// Writes a short H.264 clip whose color changes over time.
private func writeTestVideo(to url: URL, seconds: Int, size: CGSize) async throws {
    let fps: Int32 = 15
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let total = Int(fps) * seconds
    for index in 0..<total {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        let shade = UInt8(40 + 200 * index / max(total - 1, 1))
        for row in 0..<Int(size.height) {
            for column in 0..<Int(size.width) {
                let offset = row * bytesPerRow + column * 4
                base[offset] = 255 - shade; base[offset + 1] = 80; base[offset + 2] = shade; base[offset + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps))
    }
    input.markAsFinished()
    await writer.finishWriting()
}

@Test func `mic key mappings are read from hidutil output`() {
    let output = """
    (
            {
            HIDKeyboardModifierMappingDst = 30064771134;
            HIDKeyboardModifierMappingSrc = 51539607759;
        },
            {
            HIDKeyboardModifierMappingDst = 30064771300;
            HIDKeyboardModifierMappingSrc = 30064771129;
        }
    )
    """
    let mappings = MicKey.parse(output)
    #expect(mappings.count == 2)
    #expect(mappings[0].src == MicKey.dictation && mappings[0].dst == MicKey.f5)
    #expect(mappings[1].src == 0x7_0000_0039)
    #expect(MicKey.parse("(null)\n").isEmpty)
}

@Test func `the classifier keeps no copy of its requests, so the API key never lands on disk`() {
    let configuration = Classifier.session.configuration
    #expect(configuration.urlCache == nil)
    #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(configuration.httpCookieStorage == nil)
    #expect(configuration.urlCredentialStorage == nil)
}

// MARK: Smart selection

/// A synthetic screen: `background` everywhere, then each box painted in order.
private func screen(width: Int, height: Int, background: UInt32, boxes: [(CGRect, UInt32)]) -> Bitmap {
    var pixels = [UInt32](repeating: background, count: width * height)
    for (box, colour) in boxes {
        for y in Int(box.minY)..<Int(box.maxY) {
            for x in Int(box.minX)..<Int(box.maxX) { pixels[y * width + x] = colour }
        }
    }
    return Bitmap(width: width, height: height, pixels: pixels)
}

@Test func `a component tile is found by its background, even with the pointer on its content`() {
    let tile = CGRect(x: 20, y: 20, width: 160, height: 120)
    let bitmap = screen(width: 400, height: 300, background: 0x0A0A0A, boxes: [
        (tile, 0x1C1C1C), (CGRect(x: 220, y: 20, width: 160, height: 120), 0x1C1C1C),
        (CGRect(x: 80, y: 60, width: 40, height: 40), 0x4FA36B), // the butterfly
    ])
    let found = SmartSelect.card(in: bitmap, at: CGPoint(x: 100, y: 80), within: CGRect(x: 0, y: 0, width: 400, height: 300))
    #expect(found == tile)
}

@Test func `a page with no cards, like the X timeline, gives no card`() {
    let bitmap = screen(width: 400, height: 300, background: 0x000000, boxes: [
        (CGRect(x: 40, y: 40, width: 300, height: 6), 0xFFFFFF), (CGRect(x: 40, y: 60, width: 260, height: 6), 0xFFFFFF),
    ])
    let found = SmartSelect.card(in: bitmap, at: CGPoint(x: 120, y: 52), within: CGRect(x: 0, y: 0, width: 400, height: 300))
    #expect(found == nil)
}

@Test func `tiles in a grid and posts in a feed count as repeated, a lone panel doesn't`() {
    let tile = CGRect(x: 0, y: 0, width: 300, height: 250)
    let grid = [tile, CGRect(x: 320, y: 0, width: 300, height: 250), CGRect(x: 640, y: 0, width: 300, height: 250)]
    #expect(SmartSelect.isRepeated(tile, among: grid))
    let post = CGRect(x: 0, y: 0, width: 600, height: 400)
    let feed = [post, CGRect(x: 0, y: 400, width: 600, height: 320), CGRect(x: 0, y: 720, width: 600, height: 480)]
    #expect(SmartSelect.isRepeated(post, among: feed))
    #expect(!SmartSelect.isRepeated(tile, among: [tile, CGRect(x: 320, y: 0, width: 120, height: 40)]))
}

@Test func `the outline prefers a post, then a card, then a tile, and lists every size smallest first`() {
    let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
    let image = SmartSelect.Node(rect: CGRect(x: 100, y: 300, width: 500, height: 300))
    var post = SmartSelect.Node(rect: CGRect(x: 80, y: 200, width: 560, height: 500))
    post.isArticle = true
    let column = SmartSelect.Node(rect: CGRect(x: 60, y: 0, width: 600, height: 900))

    let feed = SmartSelect.choose(nodes: [image, post, column], card: nil, window: window, limit: window)
    #expect(feed?.rects.count == 4)
    #expect(feed.map { $0.rects[$0.preferred] } == post.rect)

    var tile = SmartSelect.Node(rect: CGRect(x: 100, y: 100, width: 400, height: 300))
    tile.isRepeated = true
    let card = CGRect(x: 90, y: 90, width: 420, height: 320)
    let grid = SmartSelect.choose(nodes: [image, tile], card: card, window: window, limit: window)
    #expect(grid.map { $0.rects[$0.preferred] } == card)
    let noCard = SmartSelect.choose(nodes: [image, tile], card: nil, window: window, limit: window)
    #expect(noCard.map { $0.rects[$0.preferred] } == tile.rect)

    let nothing = SmartSelect.choose(nodes: [], card: nil, window: window, limit: window)
    #expect(nothing == SmartRegions(rects: [window], preferred: 0))
}

@Test func `in a post with a photo or video, the media is outlined before the whole post`() {
    let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
    var post = SmartSelect.Node(rect: CGRect(x: 80, y: 100, width: 600, height: 700))
    post.isArticle = true
    let text = SmartSelect.Node(rect: CGRect(x: 140, y: 600, width: 520, height: 120))

    // One photo, pointer on the post's text: the photo still comes first.
    let photo = CGRect(x: 140, y: 150, width: 520, height: 400)
    let single = SmartSelect.mediaNodes([photo], in: post.rect, at: CGPoint(x: 300, y: 650))
    let chosen = SmartSelect.choose(nodes: [text, post] + single, card: nil, window: window, limit: window)
    #expect(chosen.map { $0.rects[$0.preferred] } == photo)

    // A grid of four, pointer on one photo: the grid first, that photo one step smaller.
    let grid = [
        CGRect(x: 140, y: 350, width: 258, height: 198), CGRect(x: 402, y: 350, width: 258, height: 198),
        CGRect(x: 140, y: 150, width: 258, height: 198), CGRect(x: 402, y: 150, width: 258, height: 198),
    ]
    let four = SmartSelect.mediaNodes(grid, in: post.rect, at: CGPoint(x: 200, y: 400))
    let picked = SmartSelect.choose(nodes: [post] + four, card: nil, window: window, limit: window)
    let block = CGRect(x: 140, y: 150, width: 520, height: 398)
    #expect(picked.map { $0.rects[$0.preferred] } == block)
    #expect(picked.map { $0.rects[$0.preferred - 1] } == grid[0])

    // Avatars are images too, but too small to count as media.
    let avatar = CGRect(x: 90, y: 740, width: 40, height: 40)
    #expect(SmartSelect.mediaNodes([avatar], in: post.rect, at: CGPoint(x: 100, y: 750)).isEmpty)
}

@Test func `on a video, the outline takes its whole frame, not a button or a card shown inside it`() {
    let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
    let playButton = SmartSelect.Node(rect: CGRect(x: 370, y: 330, width: 60, height: 60))
    var video = SmartSelect.Node(rect: CGRect(x: 140, y: 150, width: 520, height: 400))
    video.isMedia = true
    var player = SmartSelect.Node(rect: CGRect(x: 136, y: 146, width: 528, height: 408))
    player.isMedia = true
    var post = SmartSelect.Node(rect: CGRect(x: 80, y: 100, width: 600, height: 700))
    post.isArticle = true
    // The video happens to show a UI, and its panel looks like a card to the colour finder.
    let cardInVideo = CGRect(x: 200, y: 200, width: 200, height: 150)

    let chosen = SmartSelect.choose(nodes: [playButton, video, player, post], card: cardInVideo, window: window, limit: window)
    #expect(chosen.map { $0.rects[$0.preferred] } == player.rect)
    #expect(chosen.map { !$0.rects.contains(cardInVideo) } == true)
}

@Test func `an unlabelled video in a post still doesn't get a card or a button outlined`() {
    let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
    let playButton = SmartSelect.Node(rect: CGRect(x: 370, y: 330, width: 60, height: 60))
    let player = SmartSelect.Node(rect: CGRect(x: 140, y: 150, width: 520, height: 400))
    var post = SmartSelect.Node(rect: CGRect(x: 80, y: 100, width: 600, height: 700))
    post.isArticle = true
    let cardInVideo = CGRect(x: 200, y: 200, width: 200, height: 150)

    let chosen = SmartSelect.choose(nodes: [playButton, player, post], card: cardInVideo, window: window, limit: window)
    #expect(chosen.map { $0.rects[$0.preferred] } == post.rect)
    #expect(chosen.map { !$0.rects.contains(cardInVideo) } == true)

    let bare = SmartSelect.choose(nodes: [playButton, player], card: nil, window: window, limit: window)
    #expect(bare.map { $0.rects[$0.preferred] } == player.rect)
}

@Test func `a flat patch inside a photo, like sky, isn't taken for a card`() {
    // A "photo" on a white page: stripes of colour, with a round flat patch in it.
    var pixels = [UInt32](repeating: 0xFFFFFF, count: 400 * 300)
    for y in 40..<260 {
        for x in 60..<340 { pixels[y * 400 + x] = UInt32(0x203040 + ((x / 6 + y / 9) % 7) * 0x0A0B0C) }
    }
    for y in 80..<200 {
        for x in 120..<260 where (x - 190) * (x - 190) + (y - 140) * (y - 140) < 55 * 55 { pixels[y * 400 + x] = 0x88B0D8 }
    }
    let bitmap = Bitmap(width: 400, height: 300, pixels: pixels)
    let found = SmartSelect.card(in: bitmap, at: CGPoint(x: 190, y: 140), within: CGRect(x: 0, y: 0, width: 400, height: 300))
    #expect(found == nil)
}

@Test func `a post Safari reports as hundreds of screens tall is ignored, so the card stands for it`() {
    // Measured on X in Safari: the photo 518×306, the post 574×240589, the real card 598×555.
    let window = CGRect(x: 0, y: 0, width: 1512, height: 884)
    var photo = SmartSelect.Node(rect: CGRect(x: 480, y: 300, width: 518, height: 306))
    photo.isMedia = true
    var post = SmartSelect.Node(rect: CGRect(x: 456, y: -120_000, width: 574, height: 240_589))
    post.isArticle = true
    let card = CGRect(x: 456, y: 160, width: 598, height: 555)

    let chosen = SmartSelect.choose(nodes: [photo, post], card: card, window: window, limit: window)
    #expect(chosen?.rects == [photo.rect, card, window])
    #expect(chosen?.preferred == 0)
}
