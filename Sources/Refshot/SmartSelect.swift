import AppKit
import ApplicationServices
import os

/// Debug only, never stored: `log stream --level debug --predicate 'category == "smart-select"'`.
nonisolated private let trace = Logger(subsystem: "hu.matebalazs.refshot", category: "smart-select")

/// What the capture screen can outline at one spot, smallest first: say the image, the post
/// around it, the timeline, the window. `preferred` is the one outlined before the user steps.
nonisolated struct SmartRegions: Sendable, Equatable {
    var rects: [CGRect]
    var preferred: Int
}

/// A screen grab at one pixel per point, top-left origin, for finding cards by their colour.
nonisolated struct Bitmap: Sendable {
    let width: Int
    let height: Int
    /// RGBA, one UInt32 per pixel, rows top to bottom.
    let pixels: [UInt32]

    init(width: Int, height: Int, pixels: [UInt32]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        var pixels = [UInt32](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, pixels: pixels)
    }

    func pixel(_ x: Int, _ y: Int) -> UInt32 { pixels[y * width + x] }
}

/// Finds the thing under the pointer worth capturing: a post, a component tile, an image.
/// Two sources: the layout apps describe to macOS for screen readers (Accessibility), and the
/// pixels, for cards a web page doesn't describe. Nothing leaves the Mac.
nonisolated enum SmartSelect {
    /// Smallest side an outline may have, in points.
    static let minimumSide: CGFloat = 48
    /// An outline bigger than this share of its window is the page, not a card.
    static let maximumShare: CGFloat = 0.6

    @concurrent
    static func bitmap(from image: CGImage) async -> Bitmap? { Bitmap(image) }

    /// Rectangles are global Cocoa coordinates (origin bottom-left of the primary display).
    @concurrent
    static func detect(
        at point: CGPoint, screenFrame: CGRect, primaryHeight: CGFloat, bitmap: Bitmap?, ownPID: pid_t
    ) async -> SmartRegions? {
        let topLeftPoint = CGPoint(x: point.x, y: primaryHeight - point.y)
        let window = windowUnder(topLeftPoint, ownPID: ownPID)
        let windowRect = window.map { flip($0.frame, primaryHeight: primaryHeight) }
        let limit = (windowRect ?? screenFrame).intersection(screenFrame)
        guard !limit.isNull, limit.contains(point) else { return nil }

        var nodes: [Node] = []
        if let window, AXIsProcessTrusted() {
            nodes = accessibilityChain(pid: window.pid, at: topLeftPoint, primaryHeight: primaryHeight, limit: limit)
        }

        var card: CGRect?
        if let bitmap {
            // The bitmap covers this screen with a top-left origin, one pixel per point.
            let local = CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
            let bounds = CGRect(
                x: limit.minX - screenFrame.minX, y: screenFrame.maxY - limit.maxY, width: limit.width, height: limit.height
            )
            if let found = Self.card(in: bitmap, at: local, within: bounds) {
                card = CGRect(
                    x: screenFrame.minX + found.minX, y: screenFrame.maxY - found.maxY, width: found.width, height: found.height
                )
            }
        }
        let regions = choose(nodes: nodes, card: card, window: windowRect.map { $0.intersection(screenFrame) }, limit: limit)
        for node in nodes {
            let flags = (node.isMedia ? " media" : "") + (node.isArticle ? " post" : "") + (node.isRepeated ? " repeated" : "")
            trace.debug("node \(node.kind, privacy: .public) \(Int(node.rect.width))x\(Int(node.rect.height))\(flags, privacy: .public)")
        }
        if let card { trace.debug("card \(Int(card.width))x\(Int(card.height))") }
        if let regions {
            let rect = regions.rects[regions.preferred]
            trace.debug("chose \(Int(rect.width))x\(Int(rect.height)), \(regions.preferred + 1) of \(regions.rects.count)")
        }
        return regions
    }

    // MARK: Choosing

    /// One element from the accessibility tree, already clipped to its window.
    struct Node: Sendable {
        var rect: CGRect
        /// A web `<article>`: a post on X, a result, a card the page marks as one item.
        var isArticle = false
        /// One of several same-shaped siblings: a tile in a grid, an item in a feed.
        var isRepeated = false
        /// The photos or video of a post, as one block: a single photo, a video, or a grid of photos.
        var isMedia = false
        /// Role and subrole, for the debug trace. Never page text.
        var kind = ""
    }

    /// Smallest photo or video worth outlining; avatars and emoji are smaller.
    static let minimumMedia = CGSize(width: 100, height: 80)

    /// The candidates a post's media adds: the whole media block, plus any single photo the
    /// pointer is on, so a grid steps photo → grid → post.
    static func mediaNodes(_ media: [CGRect], in article: CGRect, at point: CGPoint) -> [Node] {
        let visible = media.map { $0.intersection(article) }.filter {
            !$0.isNull && $0.width >= minimumMedia.width && $0.height >= minimumMedia.height
        }
        guard let first = visible.first else { return [] }
        var nodes = [Node(rect: visible.dropFirst().reduce(first) { $0.union($1) }, isMedia: true)]
        nodes += visible.filter { $0.contains(point) }.map { Node(rect: $0) }
        return nodes
    }

    /// Orders the candidates by size and picks the one to outline first: the photo or video
    /// under the pointer or in the post, then the post, then a card
    /// found by colour, then a repeated tile, then the smallest sensible element, then the window.
    static func choose(nodes: [Node], card: CGRect?, window: CGRect?, limit: CGRect) -> SmartRegions? {
        let largest = limit.width * limit.height * maximumShare
        func fits(_ rect: CGRect) -> Bool {
            rect.width >= minimumSide && rect.height >= minimumSide && rect.width * rect.height <= largest
        }
        func usable(_ rect: CGRect) -> Bool { !rect.isNull && rect.width >= 8 && rect.height >= 8 }

        var clipped: [Node] = []
        for node in nodes {
            // Safari reports some elements, such as posts on X, as hundreds of screens tall.
            // Such a frame says nothing about where the thing is, so it's left out.
            if node.rect.height > limit.height * 10 || node.rect.width > limit.width * 10 { continue }
            var node = node
            node.rect = node.rect.intersection(limit).integral
            if usable(node.rect) { clipped.append(node) }
        }
        // The frame a photo or video sits in: the biggest one, not a button or overlay inside it.
        let media: [CGRect] = clipped.filter { (node: Node) in node.isMedia && fits(node.rect) }.map { (node: Node) in node.rect }
        let outermost: CGRect? = media.max { (a: CGRect, b: CGRect) in a.width * a.height < b.width * b.height }
        func insideMedia(_ rect: CGRect) -> Bool {
            media.contains { (frame: CGRect) in frame.insetBy(dx: -2, dy: -2).contains(rect) && !same(frame, rect) }
        }

        // A "card" found inside a photo or video is part of its picture, not a card.
        var cardRect: CGRect? = card.map { $0.intersection(limit).integral }.flatMap { usable($0) ? $0 : nil }
        if let found = cardRect, insideMedia(found) { cardRect = nil }
        // Same inside a post: on X a colour patch there is a picture's content, never a card.
        let post: CGRect? = clipped.first(where: { (node: Node) in node.isArticle })?.rect
        if let found = cardRect, let post, post.insetBy(dx: -2, dy: -2).contains(found), !same(post, found) { cardRect = nil }

        var preferred: CGRect? = outermost
        if preferred == nil { preferred = clipped.first(where: { (node: Node) in node.isArticle && fits(node.rect) })?.rect }
        if preferred == nil, let cardRect, fits(cardRect) { preferred = cardRect }
        if preferred == nil { preferred = clipped.first(where: { (node: Node) in node.isRepeated && fits(node.rect) })?.rect }
        // Last resort: the smallest element big enough not to be a button or an icon.
        if preferred == nil {
            preferred = clipped.first(where: { (node: Node) in
                fits(node.rect) && node.rect.width >= 120 && node.rect.height >= 90
            })?.rect
        }
        if preferred == nil { preferred = clipped.first(where: { (node: Node) in fits(node.rect) })?.rect }
        if preferred == nil { preferred = window?.integral }

        var rects: [CGRect] = clipped.map { (node: Node) in node.rect }
        if let cardRect { rects.append(cardRect) }
        if let window, usable(window.integral) { rects.append(window.integral) }
        rects.sort { (a: CGRect, b: CGRect) in a.width * a.height < b.width * b.height }

        // Drop near-duplicates: nested wrappers often share their child's edges.
        var unique: [CGRect] = []
        for rect in rects where !unique.contains(where: { (kept: CGRect) in same(kept, rect) }) { unique.append(rect) }
        guard !unique.isEmpty else { return nil }
        var index = unique.count - 1
        if let preferred, let found = unique.firstIndex(where: { (kept: CGRect) in same(kept, preferred) }) { index = found }
        return SmartRegions(rects: unique, preferred: index)
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.maxX - b.maxX) <= 3 && abs(a.maxY - b.maxY) <= 3
    }

    /// True when at least two siblings share `rect`'s shape: tiles in a grid, posts in a feed.
    static func isRepeated(_ rect: CGRect, among siblings: [CGRect]) -> Bool {
        let similar = siblings.filter { other in
            !same(other, rect)
                && other.width >= minimumSide && other.height >= minimumSide
                && abs(other.width - rect.width) <= max(4, rect.width * 0.03)
                && abs(other.height - rect.height) <= rect.height * 0.35
        }
        return similar.count >= 2
    }

    // MARK: Cards by colour

    /// Finds a card around `point` by flood-filling its background colour, as the eye does on a
    /// grid of tiles. A fill that spreads across the window is the page itself and doesn't count.
    /// All in bitmap coordinates.
    static func card(in bitmap: Bitmap, at point: CGPoint, within bounds: CGRect) -> CGRect? {
        let area = bounds.intersection(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)).integral
        guard !area.isNull, area.contains(point) else { return nil }
        let minX = Int(area.minX), minY = Int(area.minY), maxX = Int(area.maxX) - 1, maxY = Int(area.maxY) - 1
        let px = Int(point.x), py = Int(point.y)

        // The commonest colours near the pointer are the candidates for a card's background.
        let radius = 90
        var counts: [UInt32: Int] = [:]
        var nearest: [UInt32: (x: Int, y: Int, distance: Int)] = [:]
        for y in stride(from: max(minY, py - radius), through: min(maxY, py + radius), by: 2) {
            for x in stride(from: max(minX, px - radius), through: min(maxX, px + radius), by: 2) {
                let colour = bitmap.pixel(x, y)
                let bin = quantize(colour)
                counts[bin, default: 0] += 1
                let distance = (x - px) * (x - px) + (y - py) * (y - py)
                if distance < nearest[bin]?.distance ?? .max { nearest[bin] = (x, y, distance) }
            }
        }
        let seeds = counts.sorted { $0.value > $1.value }.prefix(3).compactMap { nearest[$0.key] }

        var best: CGRect?
        for seed in seeds {
            guard let fill = flood(bitmap, from: (seed.x, seed.y), minX: minX, minY: minY, maxX: maxX, maxY: maxY) else {
                continue
            }
            let box = fill.box
            // A card's background runs right round its edge; a flat patch inside a photo
            // (sky, a wall) has a ragged one.
            guard edgeShare(bitmap, box: box, colour: bitmap.pixel(seed.x, seed.y)) >= 0.75 else { continue }
            let touches = [box.minX <= area.minX + 4, box.minY <= area.minY + 4, box.maxX >= area.maxX - 4, box.maxY >= area.maxY - 4]
            let density = Double(fill.count) / Double(box.width * box.height)
            guard box.insetBy(dx: -1, dy: -1).contains(point),
                  box.width >= minimumSide, box.height >= minimumSide,
                  touches.filter({ $0 }).count < 3,
                  box.width * box.height <= area.width * area.height * maximumShare,
                  density >= 0.3
            else { continue }
            if box.width * box.height > (best.map { $0.width * $0.height } ?? 0) { best = box }
        }
        return best
    }

    /// How much of the box's outline, one pixel in, has the colour. Corners are skipped,
    /// since cards are often rounded.
    private static func edgeShare(_ bitmap: Bitmap, box: CGRect, colour: UInt32) -> Double {
        let minX = Int(box.minX) + 1, maxX = Int(box.maxX) - 2, minY = Int(box.minY) + 1, maxY = Int(box.maxY) - 2
        guard maxX - minX > 40, maxY - minY > 40 else { return 0 }
        let corner = min(24, (maxX - minX) / 4, (maxY - minY) / 4)
        var hits = 0, total = 0
        for x in stride(from: minX + corner, through: maxX - corner, by: 2) {
            for y in [minY, maxY] {
                total += 1
                if close(bitmap.pixel(x, y), colour) { hits += 1 }
            }
        }
        for y in stride(from: minY + corner, through: maxY - corner, by: 2) {
            for x in [minX, maxX] {
                total += 1
                if close(bitmap.pixel(x, y), colour) { hits += 1 }
            }
        }
        return total == 0 ? 0 : Double(hits) / Double(total)
    }

    private static func quantize(_ colour: UInt32) -> UInt32 {
        let r = colour & 0xFF, g = (colour >> 8) & 0xFF, b = (colour >> 16) & 0xFF
        return (r >> 4) | ((g >> 4) << 4) | ((b >> 4) << 8)
    }

    private static func close(_ a: UInt32, _ b: UInt32) -> Bool {
        let tolerance: Int32 = 10
        return abs(Int32(a & 0xFF) - Int32(b & 0xFF)) <= tolerance
            && abs(Int32((a >> 8) & 0xFF) - Int32((b >> 8) & 0xFF)) <= tolerance
            && abs(Int32((a >> 16) & 0xFF) - Int32((b >> 16) & 0xFF)) <= tolerance
    }

    /// Fills the connected area whose colour stays close to the seed's.
    private static func flood(
        _ bitmap: Bitmap, from seed: (x: Int, y: Int), minX: Int, minY: Int, maxX: Int, maxY: Int
    ) -> (box: CGRect, count: Int)? {
        let target = bitmap.pixel(seed.x, seed.y)
        let width = maxX - minX + 1, height = maxY - minY + 1
        var visited = [Bool](repeating: false, count: width * height)
        var stack = [(seed.x, seed.y)]
        visited[(seed.y - minY) * width + (seed.x - minX)] = true
        var count = 0
        var low = (x: seed.x, y: seed.y), high = (x: seed.x, y: seed.y)
        func visit(_ nx: Int, _ ny: Int) {
            guard nx >= minX, nx <= maxX, ny >= minY, ny <= maxY else { return }
            let index = (ny - minY) * width + (nx - minX)
            guard !visited[index] else { return }
            visited[index] = true
            if close(bitmap.pixel(nx, ny), target) { stack.append((nx, ny)) }
        }
        while let (x, y) = stack.popLast() {
            count += 1
            low = (min(low.x, x), min(low.y, y))
            high = (max(high.x, x), max(high.y, y))
            visit(x - 1, y)
            visit(x + 1, y)
            visit(x, y - 1)
            visit(x, y + 1)
        }
        guard count > 1 else { return nil }
        return (CGRect(x: low.x, y: low.y, width: high.x - low.x + 1, height: high.y - low.y + 1), count)
    }

    // MARK: Accessibility

    private struct WindowHit {
        let pid: pid_t
        /// Top-left origin, like the accessibility API.
        let frame: CGRect
    }

    /// The frontmost ordinary window under `point` that isn't Refshot's own overlay.
    private static func windowUnder(_ point: CGPoint, ownPID: pid_t) -> WindowHit? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(point)
            else { continue }
            return WindowHit(pid: pid, frame: frame)
        }
        return nil
    }

    /// Chrome, Arc, Edge and Electron apps such as Claude only describe their pages once asked.
    /// The first capture in such an app may outline less until the description is built.
    /// Returns the app when its "enhanced interface" was switched on here, to switch off again
    /// with `restoreAccessibility` once the capture screen closes: while it's on, Chrome animates
    /// window moves, which makes window managers like Magnet feel slow.
    static func wakeAccessibility(pid: pid_t, bundleID: String?) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let chromium = ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
                        "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
        guard let bundleID, chromium.contains(where: { bundleID.hasPrefix($0) }) else { return nil }
        var value: CFTypeRef?
        let enhanced = "AXEnhancedUserInterface" as CFString
        if AXUIElementCopyAttributeValue(app, enhanced, &value) == .success, (value as? Bool) == true { return nil }
        return AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) == .success ? app : nil
    }

    static func restoreAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
    }

    /// The element under the point and each element containing it, up to its window.
    private static func accessibilityChain(pid: pid_t, at point: CGPoint, primaryHeight: CGFloat, limit: CGRect) -> [Node] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var element = hit else {
            return []
        }

        var nodes: [Node] = []
        var elements: [AXUIElement] = []
        var foundRepeated = false
        var article: (element: AXUIElement, rect: CGRect)?
        for _ in 0..<30 {
            let role = string(element, kAXRoleAttribute)
            if let frame = frame(of: element) {
                let rect = flip(frame, primaryHeight: primaryHeight)
                var node = Node(rect: rect)
                let subrole = string(element, kAXSubroleAttribute)
                node.kind = [role, subrole].compactMap { $0 }.joined(separator: "/")
                node.isArticle = subrole == "AXDocumentArticle"
                if node.isArticle, article == nil { article = (element, rect) }
                node.isMedia = article == nil && rect.width >= minimumMedia.width && rect.height >= minimumMedia.height
                    && isMedia(element)
                // Asking for siblings is the slow part, so only for plausible tiles, and only until one is found.
                let visible = rect.intersection(limit)
                if !foundRepeated, !visible.isNull, visible.width >= minimumSide, visible.height >= minimumSide,
                   visible.width * visible.height <= limit.width * limit.height * maximumShare,
                   let parent = parent(of: element) {
                    let siblings = children(of: parent).compactMap(frame(of:)).map { flip($0, primaryHeight: primaryHeight) }
                    node.isRepeated = isRepeated(rect, among: siblings)
                    foundRepeated = node.isRepeated
                }
                nodes.append(node)
                elements.append(element)
            }
            if role == kAXWindowRole as String { break }
            guard let next = parent(of: element) else { break }
            element = next
        }
        let cocoaPoint = CGPoint(x: point.x, y: primaryHeight - point.y)

        // Pinterest, Instagram and the like lay a hover layer (Save, Share) over the image, so the
        // pointer hits the layer and the image is its sibling. Look a few levels up for it.
        if !nodes.contains(where: \.isMedia) {
            for (node, element) in zip(nodes, elements).prefix(8) {
                guard node.rect.width * node.rect.height <= limit.width * limit.height * maximumShare else { break }
                let under = mediaRects(in: element, primaryHeight: primaryHeight, budget: 120)
                    .filter { $0.contains(cocoaPoint) }
                    .map { $0.intersection(node.rect) }
                    .filter { $0.width >= minimumMedia.width && $0.height >= minimumMedia.height }
                guard !under.isEmpty else { continue }
                nodes += under.map { Node(rect: $0, isMedia: true, kind: "media under the pointer") }
                break
            }
        }

        if let article {
            // X crops photos: the image element can be bigger than what the post shows.
            for index in nodes.indices where nodes[index].isMedia {
                nodes[index].rect = nodes[index].rect.intersection(article.rect)
            }
            let media = mediaRects(in: article.element, primaryHeight: primaryHeight, budget: 300)
            nodes += mediaNodes(media, in: article.rect, at: cocoaPoint)
        }
        return nodes
    }

    /// Photos and videos inside a post. Avatars and emoji are images too, but too small to count.
    private static func mediaRects(in root: AXUIElement, primaryHeight: CGFloat, budget: Int) -> [CGRect] {
        var found: [CGRect] = []
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < budget {
            let (element, depth) = queue.removeFirst()
            visited += 1
            if isMedia(element), let frame = frame(of: element) {
                let rect = flip(frame, primaryHeight: primaryHeight)
                if rect.width >= minimumMedia.width, rect.height >= minimumMedia.height {
                    found.append(rect)
                    continue // its insides are the same picture
                }
            }
            if depth < 16 { queue += children(of: element).map { ($0, depth + 1) } }
        }
        return found
    }

    /// An image, or something a page labels as a video or GIF (X's player says "Embedded video").
    private static func isMedia(_ element: AXUIElement) -> Bool {
        var values: CFArray?
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
              let words = (values as? [AnyObject])?.compactMap({ ($0 as? String)?.lowercased() }), !words.isEmpty
        else { return false }
        if words.first == (kAXImageRole as String).lowercased() { return true }
        return words.contains { $0.contains("video") || $0.contains("videó") || $0 == "gif" }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 80, &value) == .success,
              let array = value as? [AnyObject] else { return [] }
        return array.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    /// Position and size in one round trip. Top-left origin.
    private static func frame(of element: AXUIElement) -> CGRect? {
        var values: CFArray?
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
              let pair = values as? [AnyObject], pair.count == 2,
              CFGetTypeID(pair[0]) == AXValueGetTypeID(), CFGetTypeID(pair[1]) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pair[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(pair[1] as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Converts between top-left (Accessibility, window list) and bottom-left (Cocoa) coordinates.
    static func flip(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
