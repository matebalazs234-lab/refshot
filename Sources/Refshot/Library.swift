import AppKit

/// The references folder: images by month, a JSON note beside each, and index.jsonl at the root.
struct Library {
    let root: URL

    private var indexURL: URL { root.appending(path: "index.jsonl") }

    func url(of record: RefRecord) -> URL { root.appending(path: record.file) }

    func sidecarURL(of record: RefRecord) -> URL { url(of: record).deletingPathExtension().appendingPathExtension("json") }

    func videoURL(of record: RefRecord) -> URL? { record.video.map { root.appending(path: $0) } }

    /// Moves a finished recording next to its contact sheet, under the same name.
    func attachVideo(from temporary: URL, record: inout RefRecord) throws {
        let target = url(of: record).deletingPathExtension().appendingPathExtension("mp4")
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: temporary, to: target)
        record.video = (record.file as NSString).deletingPathExtension + ".mp4"
        try writeSidecar(record)
    }

    func ensure() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let readme = root.appending(path: "README.md")
        let existing = try? String(contentsOf: readme, encoding: .utf8)
        // Keep our own README current; leave it alone if it was rewritten by hand.
        if existing == nil || (existing != Self.readme && existing?.hasPrefix("# References\n\nScreenshots filed by Refshot") == true) {
            try Self.readme.write(to: readme, atomically: true, encoding: .utf8)
        }
    }

    /// Writes the PNG under a timestamp name and a first sidecar. `record.file` is set here.
    func save(png: Data, record: inout RefRecord) throws {
        try ensure()
        let month = Self.monthFormatter.string(from: record.createdAt)
        try FileManager.default.createDirectory(at: root.appending(path: month), withIntermediateDirectories: true)
        record.file = uniquePath(folder: month, base: record.id)
        try png.write(to: url(of: record), options: .atomic)
        try writeSidecar(record)
    }

    /// Adds the descriptive slug to the file name once Claude has named the reference.
    func rename(_ record: inout RefRecord, slug: String) throws {
        guard !slug.isEmpty else { return }
        let base = "\(record.id)_\(slug)"
        guard (record.file as NSString).lastPathComponent != "\(base).png" else { return } // re-classified, same name
        let oldImage = url(of: record)
        let oldSidecar = sidecarURL(of: record)
        let folder = (record.file as NSString).deletingLastPathComponent
        let newFile = uniquePath(folder: folder, base: base)
        try FileManager.default.moveItem(at: oldImage, to: root.appending(path: newFile))
        try? FileManager.default.removeItem(at: oldSidecar)
        if let video = record.video {
            let newVideo = (newFile as NSString).deletingPathExtension + ".mp4"
            try? FileManager.default.moveItem(at: root.appending(path: video), to: root.appending(path: newVideo))
            record.video = newVideo
        }
        record.file = newFile
    }

    /// Final sidecar, one line in index.jsonl, and Finder tags for the types.
    func finalize(_ record: RefRecord) throws {
        try writeSidecar(record)

        let line = try Self.lineEncoder.encode(record) + Data("\n".utf8)
        if FileManager.default.fileExists(atPath: indexURL.path) {
            let handle = try FileHandle(forWritingTo: indexURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: indexURL, options: .atomic)
        }

        var tags = record.classification?.types ?? []
        if record.isPrivate { tags.append("Private") }
        if !tags.isEmpty {
            try? (url(of: record) as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            if let video = videoURL(of: record) { try? (video as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }
        }
    }

    struct TrashedFiles {
        let image: URL
        let sidecar: URL?
        var video: URL? = nil
    }

    /// Moves the image, its note and any recording to the Trash. index.jsonl keeps its line, but a
    /// reference whose image is gone is skipped everywhere, so restoring the files brings it back.
    func trash(_ record: RefRecord) throws -> TrashedFiles {
        var imageInTrash: NSURL?
        try FileManager.default.trashItem(at: url(of: record), resultingItemURL: &imageInTrash)
        var sidecarInTrash: NSURL?
        if FileManager.default.fileExists(atPath: sidecarURL(of: record).path) {
            try? FileManager.default.trashItem(at: sidecarURL(of: record), resultingItemURL: &sidecarInTrash)
        }
        var videoInTrash: NSURL?
        if let video = videoURL(of: record), FileManager.default.fileExists(atPath: video.path) {
            try? FileManager.default.trashItem(at: video, resultingItemURL: &videoInTrash)
        }
        return TrashedFiles(
            image: (imageInTrash as URL?) ?? url(of: record), sidecar: sidecarInTrash as URL?, video: videoInTrash as URL?
        )
    }

    func restore(_ record: RefRecord, from trashed: TrashedFiles) throws {
        try FileManager.default.moveItem(at: trashed.image, to: url(of: record))
        if let sidecar = trashed.sidecar { try? FileManager.default.moveItem(at: sidecar, to: sidecarURL(of: record)) }
        if let video = trashed.video, let target = videoURL(of: record) { try? FileManager.default.moveItem(at: video, to: target) }
    }

    /// Newest first, skipping entries whose image has been moved or deleted.
    func recent(limit: Int) -> [RefRecord] {
        guard let text = try? String(contentsOf: indexURL, encoding: .utf8) else { return [] }
        var seen = Set<String>()
        var records: [RefRecord] = []
        for line in text.split(separator: "\n").suffix(limit * 3).reversed() {
            guard let record = try? Self.decoder.decode(RefRecord.self, from: Data(line.utf8)),
                  !seen.contains(record.id),
                  FileManager.default.fileExists(atPath: url(of: record).path)
            else { continue }
            seen.insert(record.id)
            records.append(record)
            if records.count == limit { break }
        }
        return records
    }

    // MARK: Private

    private func writeSidecar(_ record: RefRecord) throws {
        try Self.sidecarEncoder.encode(record).write(to: sidecarURL(of: record), options: .atomic)
    }

    private func uniquePath(folder: String, base: String) -> String {
        var candidate = "\(folder)/\(base).png"
        var counter = 2
        while FileManager.default.fileExists(atPath: root.appending(path: candidate).path) {
            candidate = "\(folder)/\(base)-\(counter).png"
            counter += 1
        }
        return candidate
    }

    static let idFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter
    }()

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    private static let sidecarEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let readme = """
    # References

    Screenshots filed by Refshot. Safe to read, search and reorganise by hand.

    - `YYYY-MM/` holds the images. A file is named `date_time_short-title.png` once Claude has classified it.
    - Next to every image is a `.json` note with the same name: source app and window, image size,
      measured colors (`palette`, hex + share of the image), and Claude's `classification`:
      `title`, `types`, `style`, `mood`, `subject`, `note`, `tags`.
    - `index.jsonl` has one line per reference, oldest first. It's the fastest thing to search.
    - Private shots have `"isPrivate": true` and no classification. Nothing about them left this Mac.
    - Screen recordings have `"video"`: the `.mp4` sits next to a `.png` contact sheet of six frames
      (with timestamps), which is what `file` points to. `durationSeconds` gives the length.
    - `userNote` is what was typed at capture time about the part worth keeping.

    Types: UI element, Layout, Product idea, Illustration, Typography, Color palette, Motion,
    Copywriting, Photography, Branding, Data viz, Other. They are also set as Finder tags.

    For Claude: to find references, search `index.jsonl` for a type, a style word or a hex color,
    then open the matching images.
    """
}
