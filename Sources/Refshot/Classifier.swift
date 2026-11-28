import Foundation

nonisolated struct ClassifierError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Asks Claude Haiku 5.5 what kind of reference a screenshot is. Raw HTTP: there is no Swift SDK.
nonisolated enum Classifier {
    static let model = "claude-haiku-5-5"

    /// Keeps nothing on disk. URLSession.shared would save each request, x-api-key header and
    /// all, in ~/Library/Caches. No cookies or stored credentials either.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// Deletes the request cache that builds before 2026-11-28 left behind, which held copies of
    /// the API key. Runs at every launch, before anything goes online.
    static func eraseRequestCache() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        let folder = caches.appending(path: bundleID, directoryHint: .isDirectory)
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    static let types = [
        "UI element", "Layout", "Product idea", "Illustration", "Typography", "Color palette",
        "Motion", "Copywriting", "Photography", "Branding", "Data viz", "Other",
    ]

    /// `images` is one screenshot, or several frames in order when `recordingLength` is set.
    static func classify(
        images: [Data], recordingLength: Double?, source: SourceInfo?, palette: [Swatch], note: String?, apiKey: String
    ) async throws -> Classification {
        let pictures: [[String: Any]] = images.map {
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
        }
        let text: [String: Any] = [
            "type": "text",
            "text": context(source: source, palette: palette, note: note, frames: images.count, recordingLength: recordingLength),
        ]
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2048,
            "system": systemPrompt,
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": schema],
            ],
            "messages": [["role": "user", "content": pictures + [text]]],
        ]

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = (try? JSONDecoder().decode(APIError.self, from: data))?.error.message
            throw ClassifierError(message: detail ?? "The API answered with HTTP \(status).")
        }

        let message = try JSONDecoder().decode(APIMessage.self, from: data)
        switch message.stop_reason {
        case "refusal": throw ClassifierError(message: "Claude declined to classify this one.")
        case "max_tokens": throw ClassifierError(message: "The answer was cut off.")
        default: break
        }
        // Content can start with thinking blocks; the answer is the text block.
        guard let text = message.content.first(where: { $0.type == "text" })?.text else {
            throw ClassifierError(message: "The answer had no text.")
        }
        return try JSONDecoder().decode(Classification.self, from: Data(text.utf8))
    }

    private static let systemPrompt = """
    You file screenshots into a designer's personal reference library. The person saves them as \
    inspiration for products, interfaces and illustrations, and later asks for them by type, style or color.

    For each screenshot:
    - types: every category that fits, most important first.
    - title: 2 to 5 lowercase words naming the reference, e.g. "pastel pricing cards" or "isometric warehouse illustration".
    - style: 3 to 6 concrete style words a designer would search for (e.g. "editorial serif", "soft gradient", \
    "brutalist", "hand-drawn", "glassmorphism", "flat isometric", "dense dashboard").
    - mood: a few words on the feeling.
    - subject: what is shown, plainly.
    - note: one sentence on what is worth borrowing from it.
    - tags: 3 to 8 extra search words (product names, techniques, components).
    Describe only what is visible. Write in English.

    Sometimes the person says what they like about the screenshot, such as one chart on a dashboard, \
    the colors or the overall vibe. Then that part is the reference: build the title, style, mood, note and \
    tags around it, and list the types that fit it first. Mention the rest of the screenshot only as context.

    Sometimes you get several frames, in order, from a short screen recording instead of one screenshot. \
    Then the reference is the motion: describe what moves and how it moves (transitions, easing, timing, \
    staggering, scroll or hover effects) in the title, style, note and tags, and include Motion in types.
    """

    private static func context(source: SourceInfo?, palette: [Swatch], note: String?, frames: Int, recordingLength: Double?) -> String {
        var lines: [String] = []
        if let recordingLength {
            lines.append("These are \(frames) frames, in order and evenly spaced, from a \(String(format: "%.1f", recordingLength))-second screen recording.")
        }
        if let note, !note.isEmpty { lines.append("What the person likes about it, so focus on this: “\(note)”") }
        if let app = source?.app { lines.append("Captured from: \(app)") }
        if let title = source?.windowTitle { lines.append("Window title: \(title)") }
        if !palette.isEmpty {
            let colors = palette.map { "\($0.hex) (\(Int($0.share * 100))%)" }.joined(separator: ", ")
            lines.append("Dominant colors measured from the pixels: \(colors)")
        }
        lines.append(recordingLength == nil ? "Classify this screenshot." : "Classify this recording.")
        return lines.joined(separator: "\n")
    }

    private static var schema: [String: Any] {
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["title", "types", "style", "mood", "subject", "note", "tags"],
            "properties": [
                "title": ["type": "string"],
                "types": ["type": "array", "items": ["type": "string", "enum": types]],
                "style": strings,
                "mood": ["type": "string"],
                "subject": ["type": "string"],
                "note": ["type": "string"],
                "tags": strings,
            ],
        ]
    }

    private struct APIMessage: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        let content: [Block]
        let stop_reason: String?
    }

    private struct APIError: Decodable {
        struct Detail: Decodable { let message: String }
        let error: Detail
    }
}
