import Foundation

nonisolated enum CaptureMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude
    case library
    case both
    case privately = "private"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claude: "Claude"
        case .library: "Library"
        case .both: "Both"
        case .privately: "Private"
        }
    }

    /// SF Symbol for the chip.
    var symbol: String {
        switch self {
        case .claude: "bubble.left"
        case .library: "books.vertical"
        case .both: "square.on.square"
        case .privately: "lock"
        }
    }

    var key: String {
        switch self {
        case .claude: "1"
        case .library: "2"
        case .both: "3"
        case .privately: "4"
        }
    }

    var hint: String {
        switch self {
        case .claude: "Paste into Claude, don't save"
        case .library: "Save to your library and classify"
        case .both: "Paste into Claude, save and classify"
        case .privately: "Save on this Mac only, no AI"
        }
    }

    var pastes: Bool { self == .claude || self == .both }
    var saves: Bool { self != .claude }
    var classifies: Bool { self == .library || self == .both }
}

nonisolated enum PasteTarget: String, CaseIterable, Identifiable, Sendable {
    case claudeApp
    case previousApp

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claudeApp: "Claude app"
        case .previousApp: "The app you were in"
        }
    }
}

nonisolated struct SourceInfo: Codable, Sendable {
    var app: String?
    var bundleID: String?
    var windowTitle: String?
}

nonisolated struct Swatch: Codable, Sendable, Equatable {
    var hex: String
    var share: Double
}

/// What Claude Haiku says about a screenshot. Field names match the JSON schema sent to the API.
nonisolated struct Classification: Codable, Sendable {
    var title: String
    var types: [String]
    var style: [String]
    var mood: String
    var subject: String
    var note: String
    var tags: [String]
}

/// One reference in the library: the sidecar JSON next to each image, and one line of index.jsonl.
nonisolated struct RefRecord: Codable, Sendable {
    var id: String
    /// Image path relative to the library root, e.g. "2026-10/2026-10-17_193512_pastel-pricing-cards.png".
    var file: String
    var createdAt: Date
    var mode: CaptureMode
    var isPrivate: Bool
    var source: SourceInfo?
    var pixelWidth: Int
    var pixelHeight: Int
    var palette: [Swatch]
    var classification: Classification?
    var model: String?
    /// Why the last classification attempt didn't happen or failed. Cleared once it succeeds.
    var classificationError: String? = nil
    /// What the user said they like about it ("Colors: the gradient header"). Steers the classification.
    var userNote: String? = nil
    /// For screen recordings: the .mp4 next to the image, relative to the library root.
    /// The image (`file`) is then a contact sheet of frames, so everything that reads images still works.
    var video: String? = nil
    var durationSeconds: Double? = nil
}

nonisolated enum CaptureKind: Sendable {
    case photo
    case video
}

nonisolated enum PasteResult: Sendable {
    case notRequested
    case pasted(appName: String)
    case copied(reason: String)
}

nonisolated enum Slug {
    static func make(_ text: String, maxLength: Int = 48) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var slug = ""
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        return String(slug.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
