import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import ServiceManagement
import os

struct RecentItem: Identifiable {
    let id: String
    var fileURL: URL
    var thumbnail: NSImage?
    var title: String?
    var types: [String]
    var palette: [String]
    var isPrivate: Bool
    var isWorking: Bool
    /// The recording's .mp4; `fileURL` is then its contact sheet.
    var videoURL: URL? = nil
    var isVideo: Bool { videoURL != nil }
}

private struct Shot {
    let image: CGImage
    let mode: CaptureMode
    let source: SourceInfo?
    let previousApp: NSRunningApplication?
    let date: Date
    /// Where it was taken, so the note bubble can appear next to it.
    let rect: CGRect
    let screen: NSScreen
    /// Set for screen recordings; `image` is then the contact sheet.
    var video: VideoClip? = nil
}

private struct PendingRecording {
    let url: URL
    let source: SourceInfo?
    let previousApp: NSRunningApplication?
    let rect: CGRect
    let screen: NSScreen
    let mode: CaptureMode
    let date: Date
}

private enum Keys {
    static let mode = "mode"
    static let pasteTarget = "pasteTarget"
    static let libraryRoot = "libraryRoot"
    static let askForNote = "askForNote"
    static let smartSelect = "smartSelect"
    static let shortcut = "shortcut"
}

private let log = Logger(subsystem: "hu.matebalazs.refshot", category: "app")

@Observable
final class AppModel {
    static let shared = AppModel()

    var mode: CaptureMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Keys.mode) }
    }
    var pasteTarget: PasteTarget {
        didSet { UserDefaults.standard.set(pasteTarget.rawValue, forKey: Keys.pasteTarget) }
    }
    var libraryRoot: URL {
        didSet {
            UserDefaults.standard.set(libraryRoot, forKey: Keys.libraryRoot)
            reloadLibrary()
        }
    }
    /// Every reference in the library, newest first. Feeds the gallery.
    var references: [RefRecord] = []
    var recents: [RecentItem] = []
    let gallery = GalleryModel()
    var hasAPIKey: Bool
    var screenRecordingGranted = false
    var accessibilityGranted = false
    var launchAtLogin = false
    /// Show "What do you like about it?" after each saved capture.
    var askForNote: Bool {
        didSet { UserDefaults.standard.set(askForNote, forKey: Keys.askForNote) }
    }
    /// Outline the post, card or image under the pointer on the capture screen, ready to click.
    var smartSelect: Bool {
        didSet { UserDefaults.standard.set(smartSelect, forKey: Keys.smartSelect) }
    }
    var shortcut: Shortcut {
        didSet {
            if let data = try? JSONEncoder().encode(shortcut) { UserDefaults.standard.set(data, forKey: Keys.shortcut) }
        }
    }
    var isRecordingShortcut = false
    var shortcutMessage: String?
    /// Screenshot or screen recording; switched with V on the capture screen, back to screenshot each time.
    var captureKind: CaptureKind = .photo
    var isRecording = false
    static let recordingLimit: TimeInterval = 30

    @ObservationIgnored private let recorder = ScreenRecorder()
    @ObservationIgnored private let recordingHUD = RecordingHUD()
    @ObservationIgnored private var activeRecording: PendingRecording?
    @ObservationIgnored private var autoStop: Task<Void, Never>?

    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var shortcutMonitor: Any?
    @ObservationIgnored private let noteBubble = NoteBubbleController()
    @ObservationIgnored private var isCapturing = false
    @ObservationIgnored private var lastExternalApp: NSRunningApplication?
    /// Saved but still being classified, so not in index.jsonl yet.
    @ObservationIgnored private var pending: [String: RefRecord] = [:]
    /// Shots moved to the Trash this session; an in-flight classification must not write them back.
    @ObservationIgnored private var discarded: Set<String> = []
    /// What Undo needs to put a trashed shot back.
    @ObservationIgnored private var trashed: [String: (record: RefRecord, files: Library.TrashedFiles, interrupted: Bool)] = [:]
    @ObservationIgnored weak var menuWindow: NSWindow?
    @ObservationIgnored private let overlay = OverlayController()
    @ObservationIgnored let toast = ToastController()

    init(preview: Bool = false) {
        let defaults = UserDefaults.standard
        mode = CaptureMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .both
        pasteTarget = PasteTarget(rawValue: defaults.string(forKey: Keys.pasteTarget) ?? "") ?? .claudeApp
        libraryRoot = defaults.url(forKey: Keys.libraryRoot)
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "References", directoryHint: .isDirectory)
        hasAPIKey = preview ? true : Keychain.hasAPIKey
        askForNote = defaults.object(forKey: Keys.askForNote) as? Bool ?? true
        smartSelect = defaults.object(forKey: Keys.smartSelect) as? Bool ?? true
        shortcut = defaults.data(forKey: Keys.shortcut).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
    }

    /// Called once at launch.
    func start() {
        try? Library(root: libraryRoot).ensure()
        reloadLibrary()
        refreshPermissions()
        if !registerHotKey(shortcut) {
            shortcutMessage = "\(shortcut.display) is taken by macOS or another app. Pick another shortcut."
        }
        toast.onOpen = { [weak self] id in self?.openGallery(focus: id) }
        toast.onAction = { [weak self] action in
            switch action {
            case .discard(let id): self?.moveToTrash(id: id)
            case .undoTrash(let id): self?.undoTrash(id)
            }
        }

        // Remember the last app the user was in, so captures started from our menu paste back there.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    self?.lastExternalApp = app
                }
            }
        }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    // MARK: Capture

    func startCapture(fromMenu: Bool = false) {
        // The same shortcut stops a recording in progress.
        if isRecording {
            stopRecording()
            return
        }
        // Pressing it again on the capture screen cancels, like Esc.
        if overlay.isShowing {
            overlay.finish(nil)
            return
        }
        guard !isCapturing else { return }
        isCapturing = true
        if fromMenu { closeMenuPanel() }
        Task {
            let shot = await takeShot(delay: fromMenu)
            isCapturing = false
            if let shot { await process(shot) }
        }
    }

    private func takeShot(delay: Bool) async -> Shot? {
        if delay { try? await Task.sleep(for: .milliseconds(180)) }
        let front = NSWorkspace.shared.frontmostApplication
        let previous = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? lastExternalApp : front
        let source = SourceInfo.from(previous)

        captureKind = .photo
        guard let selection = await overlay.select(model: self) else {
            previous?.activate()
            return nil
        }
        try? await Task.sleep(for: .milliseconds(60)) // let the overlay leave the screen

        if captureKind == .video {
            await beginRecording(selection, source: source, previous: previous)
            return nil
        }

        do {
            let image = try await ScreenCapturer.capture(rect: selection.rect, on: selection.screen)
            return Shot(
                image: image, mode: mode, source: source, previousApp: previous, date: Date(),
                rect: selection.rect, screen: selection.screen
            )
        } catch {
            log.error("Capture failed: \(error.localizedDescription, privacy: .public)")
            refreshPermissions()
            toast.present(ToastContent(
                title: "Couldn't capture the screen",
                subtitle: "Allow Refshot under Screen Recording in System Settings, then try again.",
                isError: true
            ))
            previous?.activate()
            return nil
        }
    }

    // MARK: Recording

    private func beginRecording(_ selection: Selection, source: SourceInfo?, previous: NSRunningApplication?) async {
        let url = FileManager.default.temporaryDirectory.appending(path: "refshot-\(UUID().uuidString).mp4")
        do {
            try await recorder.start(rect: selection.rect, on: selection.screen, to: url)
        } catch {
            log.error("Recording failed to start: \(error.localizedDescription, privacy: .public)")
            toast.present(ToastContent(title: "Couldn't start recording", subtitle: error.localizedDescription, isError: true))
            previous?.activate()
            return
        }
        activeRecording = PendingRecording(
            url: url, source: source, previousApp: previous, rect: selection.rect, screen: selection.screen, mode: mode, date: Date()
        )
        isRecording = true
        // Hand the keyboard and mouse back to the app being recorded, so its animations can be triggered.
        previous?.activate()
        recordingHUD.show(
            around: selection.rect, on: selection.screen, startedAt: Date(), limit: Self.recordingLimit,
            shortcut: shortcut.display,
            onStop: { [weak self] in self?.stopRecording() },
            onCancel: { [weak self] in self?.cancelRecording() }
        )
        autoStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.recordingLimit))
            guard !Task.isCancelled else { return }
            self?.stopRecording()
        }
    }

    func stopRecording() {
        guard isRecording, let pending = activeRecording else { return }
        isRecording = false
        activeRecording = nil
        autoStop?.cancel()
        recordingHUD.hide()
        Task {
            do { try await recorder.stop() } catch {
                log.error("Recording stopped with an error: \(error.localizedDescription, privacy: .public)")
            }
            guard let clip = try? await VideoFrames.load(pending.url), clip.duration > 0.2,
                  let sheet = VideoFrames.contactSheet(clip.frames)
            else {
                try? FileManager.default.removeItem(at: pending.url)
                toast.present(ToastContent(
                    title: "Couldn't finish the recording",
                    subtitle: "The video came out empty. Try again, and check Screen Recording in Settings.", isError: true
                ))
                return
            }
            await process(Shot(
                image: sheet, mode: pending.mode, source: pending.source, previousApp: pending.previousApp,
                date: pending.date, rect: pending.rect, screen: pending.screen, video: clip
            ))
        }
    }

    func cancelRecording() {
        guard isRecording, let pending = activeRecording else { return }
        isRecording = false
        activeRecording = nil
        autoStop?.cancel()
        recordingHUD.hide()
        Task {
            try? await recorder.stop()
            try? FileManager.default.removeItem(at: pending.url)
            toast.present(ToastContent(title: "Recording discarded", subtitle: "Nothing was kept."))
        }
    }

    private func process(_ shot: Shot) async {
        let mode = shot.mode
        let thumbnail = ImageCodec.thumbnail(shot.video?.middleFrame ?? shot.image)
        // A recording that isn't saved shouldn't linger in the temporary folder.
        defer {
            if let video = shot.video, FileManager.default.fileExists(atPath: video.url.path) {
                try? FileManager.default.removeItem(at: video.url)
            }
        }

        // Ask first, while Refshot still has the keyboard; pasting hands focus to Claude.
        var userNote: String?
        if mode.saves && askForNote {
            switch await noteBubble.ask(thumbnail: thumbnail, mode: mode, near: shot.rect, on: shot.screen) {
            case .discard:
                shot.previousApp?.activate()
                toast.present(ToastContent(title: "Discarded", subtitle: "Nothing was saved or sent.", thumbnail: thumbnail))
                return
            case .keep(let note):
                userNote = note
            }
        }

        var paste = PasteResult.notRequested
        if mode.pastes {
            // A recording goes over as the video itself; its contact sheet only if that fails.
            let clipping = shot.video.flatMap { Self.clipForPasting($0, date: shot.date) }.map(Clipping.file)
            paste = await ClaudePaster.paste(clipping ?? .image(shot.image), target: pasteTarget, previous: shot.previousApp)
        } else {
            shot.previousApp?.activate()
        }

        guard mode.saves else {
            toast.present(Self.pasteOnlyToast(paste, thumbnail: thumbnail))
            return
        }

        var record = RefRecord(
            id: Library.idFormatter.string(from: shot.date),
            file: "",
            createdAt: shot.date,
            mode: mode,
            isPrivate: mode == .privately,
            source: shot.source,
            pixelWidth: shot.video.map { Int($0.size.width) } ?? shot.image.width,
            pixelHeight: shot.video.map { Int($0.size.height) } ?? shot.image.height,
            palette: PaletteExtractor.swatches(from: shot.video?.middleFrame ?? shot.image),
            classification: nil,
            model: nil,
            userNote: userNote,
            durationSeconds: shot.video?.duration
        )
        let library = Library(root: libraryRoot)
        do {
            guard let png = ImageCodec.png(shot.image) else { throw ClassifierError(message: "Couldn't encode the image.") }
            try library.save(png: png, record: &record)
            if let video = shot.video { try library.attachVideo(from: video.url, record: &record) }
        } catch {
            toast.present(ToastContent(title: "Couldn't save the screenshot", subtitle: error.localizedDescription, thumbnail: thumbnail, isError: true))
            return
        }

        var apiKey: String?
        if mode.classifies {
            let read = Keychain.readAPIKey()
            if case .key(let key) = read { apiKey = key }
            record.classificationError = Keychain.problem(for: read)
        }
        let hexes = record.palette.map(\.hex)
        pending[record.id] = record
        references.insert(record, at: 0)
        recents.insert(RecentItem(
            id: record.id, fileURL: library.url(of: record), thumbnail: thumbnail, title: nil, types: [],
            palette: hexes, isPrivate: record.isPrivate, isWorking: apiKey != nil, videoURL: library.videoURL(of: record)
        ), at: 0)
        if recents.count > 12 { recents.removeLast(recents.count - 12) }

        let headline = Self.headline(mode: mode, paste: paste)
        let token = toast.present(ToastContent(
            title: headline,
            subtitle: Self.savingSubtitle(
                mode: mode, classifying: apiKey != nil, problem: record.classificationError, paste: paste, isVideo: shot.video != nil
            ),
            thumbnail: thumbnail,
            palette: hexes,
            working: apiKey != nil,
            isError: record.classificationError != nil,
            fileURL: library.url(of: record),
            recordID: record.id,
            action: .discard(record.id)
        ))

        var problem: String?
        // A recording is classified from its separate frames, which show more detail than the contact sheet.
        let jpegs = (shot.video?.frames.map(\.image) ?? [shot.image])
            .compactMap { ImageCodec.jpegForModel($0, maxSide: shot.video == nil ? 1568 : 1024) }
        if let apiKey, !jpegs.isEmpty {
            do {
                let classification = try await Classifier.classify(
                    images: jpegs, recordingLength: shot.video?.duration, source: shot.source,
                    palette: record.palette, note: record.userNote, apiKey: apiKey
                )
                record.classification = classification
                record.model = Classifier.model
                record.classificationError = nil
                try? library.rename(&record, slug: Slug.make(classification.title))
            } catch {
                log.error("Classification failed: \(error.localizedDescription, privacy: .public)")
                record.classificationError = error.localizedDescription
                problem = "Saved, but classifying failed: \(error.localizedDescription)"
            }
        }
        // Thrown away while Claude was looking at it: its files are already in the Trash.
        guard !discarded.contains(record.id) else {
            pending[record.id] = nil
            return
        }
        do {
            try library.finalize(record)
        } catch {
            problem = "Saved the image, but couldn't update the index: \(error.localizedDescription)"
        }

        pending[record.id] = nil
        if let index = references.firstIndex(where: { $0.id == record.id }) { references[index] = record }
        if let index = recents.firstIndex(where: { $0.id == record.id }) {
            recents[index].fileURL = library.url(of: record)
            recents[index].title = record.classification?.title
            recents[index].types = record.classification?.types ?? []
            recents[index].isWorking = false
        }

        guard apiKey != nil || problem != nil else { return } // nothing new to say
        var final = ToastContent(
            title: headline, subtitle: problem ?? "", thumbnail: thumbnail, palette: hexes,
            fileURL: library.url(of: record), recordID: record.id, action: .discard(record.id)
        )
        if let classification = record.classification, problem == nil {
            let style = classification.style.prefix(2).joined(separator: ", ")
            final.subtitle = classification.title.prefix(1).uppercased() + classification.title.dropFirst() + (style.isEmpty ? "" : " · \(style)")
            final.chips = Array(classification.types.prefix(3))
        }
        final.isError = problem != nil
        toast.update(token, final)
    }

    private static func headline(mode: CaptureMode, paste: PasteResult) -> String {
        switch (mode, paste) {
        case (.both, .pasted): "Sent to Claude"
        case (.both, .copied): "Copied and saved"
        case (.privately, _): "Saved privately"
        default: "Saved to References"
        }
    }

    private static func savingSubtitle(mode: CaptureMode, classifying: Bool, problem: String?, paste: PasteResult, isVideo: Bool) -> String {
        if case .copied(let reason) = paste, !reason.isEmpty { return "\(reason) Press ⌘V to paste." }
        if mode == .privately { return "Kept on this Mac. Nothing was sent anywhere." }
        if classifying { return isVideo ? "Filing it by type, style and motion…" : "Filing it by type, style and color…" }
        return "Saved, not classified. \(problem ?? "")"
    }

    // MARK: Classify again

    /// What Claude looks at: the image, or six frames pulled from a recording.
    private static func classificationImages(_ record: RefRecord, library: Library) async -> [Data]? {
        if let video = library.videoURL(of: record) {
            guard let clip = try? await VideoFrames.load(video) else { return nil }
            return clip.frames.compactMap { ImageCodec.jpegForModel($0.image, maxSide: 1024) }
        }
        guard let image = ImageCodec.load(library.url(of: record)) else { return nil }
        return ImageCodec.jpegForModel(image).map { [$0] }
    }

    /// References being re-classified right now, so the library can show progress.
    var reclassifying: Set<String> = []

    func classifyAgain(_ record: RefRecord) {
        guard !record.isPrivate, !reclassifying.contains(record.id) else { return }
        reclassifying.insert(record.id)
        if let index = recents.firstIndex(where: { $0.id == record.id }) { recents[index].isWorking = true }

        Task {
            let library = Library(root: libraryRoot)
            var updated = record
            let read = Keychain.readAPIKey()
            if case .key(let apiKey) = read {
                if let jpegs = await Self.classificationImages(record, library: library), !jpegs.isEmpty {
                    do {
                        let classification = try await Classifier.classify(
                            images: jpegs, recordingLength: record.durationSeconds, source: record.source,
                            palette: record.palette, note: record.userNote, apiKey: apiKey
                        )
                        updated.classification = classification
                        updated.model = Classifier.model
                        updated.classificationError = nil
                        try? library.rename(&updated, slug: Slug.make(classification.title))
                    } catch {
                        log.error("Classification failed: \(error.localizedDescription, privacy: .public)")
                        updated.classificationError = error.localizedDescription
                    }
                } else {
                    updated.classificationError = "Couldn't open the image file."
                }
            } else {
                updated.classificationError = Keychain.problem(for: read)
            }
            guard !discarded.contains(record.id) else {
                reclassifying.remove(record.id)
                return
            }
            try? library.finalize(updated)

            if let index = references.firstIndex(where: { $0.id == record.id }) { references[index] = updated }
            if let index = recents.firstIndex(where: { $0.id == record.id }) {
                recents[index].fileURL = library.url(of: updated)
                recents[index].title = updated.classification?.title
                recents[index].types = updated.classification?.types ?? []
                recents[index].isWorking = false
            }
            reclassifying.remove(record.id)

            let thumbnail = ImageCodec.thumbnail(at: library.url(of: updated))
            if let classification = updated.classification, updated.classificationError == nil {
                toast.present(ToastContent(
                    title: "Classified", subtitle: updated.displayTitle, thumbnail: thumbnail,
                    chips: Array(classification.types.prefix(3)), palette: updated.palette.map(\.hex), recordID: updated.id
                ))
            } else {
                toast.present(ToastContent(
                    title: "Couldn't classify", subtitle: updated.classificationError ?? "", thumbnail: thumbnail,
                    isError: true, recordID: updated.id
                ))
            }
        }
    }

    /// A copy of a fresh recording for the clipboard. The original moves into the library, or is
    /// deleted when nothing is saved, and Claude may read the file after that. macOS clears out
    /// the temporary folder on its own.
    private static func clipForPasting(_ video: VideoClip, date: Date) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Refshot Clips", directoryHint: .isDirectory)
        let target = folder.appending(path: "Refshot \(Library.idFormatter.string(from: date)).mp4")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: video.url, to: target)
            return target
        } catch {
            return nil
        }
    }

    private static func pasteOnlyToast(_ paste: PasteResult, thumbnail: NSImage?) -> ToastContent {
        switch paste {
        case .pasted(let app):
            ToastContent(title: "Sent to Claude", subtitle: "Pasted into \(app). Add your message and send.", thumbnail: thumbnail)
        case .copied(let reason):
            ToastContent(title: "Copied to clipboard", subtitle: "\(reason) Press ⌘V to paste.".trimmingCharacters(in: .whitespaces), thumbnail: thumbnail)
        case .notRequested:
            ToastContent(title: "Captured", subtitle: "", thumbnail: thumbnail)
        }
    }

    /// Saves an edited note and, when the shot may go to Claude, classifies it again around it.
    func updateNote(_ record: RefRecord, to note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = record
        updated.userNote = trimmed.isEmpty ? nil : trimmed
        try? Library(root: libraryRoot).finalize(updated)
        if let index = references.firstIndex(where: { $0.id == record.id }) { references[index] = updated }
        if !updated.isPrivate && hasAPIKey { classifyAgain(updated) }
    }

    // MARK: Trash

    func moveToTrash(id: String) {
        guard let record = references.first(where: { $0.id == id }) ?? pending[id] else { return }
        moveToTrash(record)
    }

    /// Moves the image and its note to the Trash, with Undo on the card that confirms it.
    func moveToTrash(_ record: RefRecord) {
        let library = Library(root: libraryRoot)
        let thumbnail = ImageCodec.thumbnail(at: library.url(of: record))
        let interrupted = pending[record.id] != nil
        discarded.insert(record.id)
        do {
            trashed[record.id] = (record, try library.trash(record), interrupted)
        } catch {
            discarded.remove(record.id)
            toast.present(ToastContent(title: "Couldn't move it to the Trash", subtitle: error.localizedDescription, thumbnail: thumbnail, isError: true))
            return
        }
        references.removeAll { $0.id == record.id }
        recents.removeAll { $0.id == record.id }
        if gallery.selectedID == record.id { gallery.selectedID = nil }
        toast.present(ToastContent(
            title: "Moved to Trash", subtitle: record.displayTitle, thumbnail: thumbnail, action: .undoTrash(record.id)
        ))
    }

    func undoTrash(_ id: String) {
        guard let entry = trashed.removeValue(forKey: id) else { return }
        let library = Library(root: libraryRoot)
        do {
            try library.restore(entry.record, from: entry.files)
        } catch {
            toast.present(ToastContent(title: "Couldn't restore it", subtitle: "It's still in the Trash. \(error.localizedDescription)", isError: true))
            return
        }
        discarded.remove(id)
        pending[id] = nil
        // A shot trashed mid-classification never reached the index; write it now and say why it has no tags.
        var record = entry.record
        if entry.interrupted && record.classification == nil && !record.isPrivate {
            record.classificationError = "Classifying stopped when it went to the Trash. Click Classify again to finish."
        }
        try? library.finalize(record)
        reloadLibrary()
        toast.present(ToastContent(
            title: "Restored", subtitle: entry.record.displayTitle,
            thumbnail: ImageCodec.thumbnail(at: library.url(of: entry.record)), recordID: id
        ))
    }

    // MARK: Shortcut

    @discardableResult
    private func registerHotKey(_ shortcut: Shortcut) -> Bool {
        hotKey?.unregister()
        hotKey = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in self?.startCapture() }
        MicKey.sendsF5(hotKey != nil && shortcut.keyCode == UInt32(kVK_F5))
        return hotKey != nil
    }

    /// Listens for the next key press in Settings and makes it the capture shortcut.
    func startRecordingShortcut() {
        guard !isRecordingShortcut else { return }
        isRecordingShortcut = true
        shortcutMessage = nil
        hotKey?.unregister()
        hotKey = nil
        // So pressing the mic key records F5 instead of opening Dictation.
        MicKey.sendsF5(true)
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.recordShortcut(from: event) }
            return nil
        }
    }

    func cancelRecordingShortcut() {
        endRecording()
        registerHotKey(shortcut)
    }

    private func endRecording() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        isRecordingShortcut = false
    }

    private func recordShortcut(from event: NSEvent) {
        let candidate = Shortcut(event: event)
        if event.keyCode == UInt16(kVK_Escape) && !candidate.hasCommandModifier {
            cancelRecordingShortcut()
            return
        }
        guard candidate.isAllowed else {
            shortcutMessage = "Add ⌘, ⌃ or ⌥ to \(candidate.keyLabel). On its own it would fire every time you type it."
            return
        }
        endRecording()
        if registerHotKey(candidate) {
            shortcut = candidate
            shortcutMessage = nil
        } else {
            registerHotKey(shortcut)
            shortcutMessage = "\(candidate.display) is already used by macOS or another app. Kept \(shortcut.display)."
        }
    }

    // MARK: Recents

    func reloadLibrary() {
        let library = Library(root: libraryRoot)
        let saved = library.all()
        let savedIDs = Set(saved.map(\.id))
        references = (pending.values.filter { !savedIDs.contains($0.id) } + saved).sorted { $0.createdAt > $1.createdAt }
        recents = saved.prefix(12).map { record in
            RecentItem(
                id: record.id,
                fileURL: library.url(of: record),
                thumbnail: ImageCodec.thumbnail(at: library.url(of: record)),
                title: record.classification?.title,
                types: record.classification?.types ?? [],
                palette: record.palette.map(\.hex),
                isPrivate: record.isPrivate,
                isWorking: false,
                videoURL: library.videoURL(of: record)
            )
        }
    }

    func open(_ item: RecentItem) {
        openGallery(focus: item.id)
    }

    /// Opens the library window, optionally with one reference selected.
    func openGallery(focus id: String? = nil) {
        closeMenuPanel()
        reloadLibrary()
        if let id {
            gallery.clearFilters()
            gallery.selectedID = id
        }
        GalleryWindowController.shared.show(model: self)
    }

    func sendToClaude(_ record: RefRecord) {
        let library = Library(root: libraryRoot)
        send(image: library.url(of: record), video: library.videoURL(of: record), thumbnail: nil)
    }

    /// Copies the image, or for a recording the .mp4 itself.
    func copy(_ record: RefRecord) {
        let library = Library(root: libraryRoot)
        let url = library.url(of: record)
        guard let clipping = Self.clipping(image: url, video: library.videoURL(of: record)) else { return }
        ClaudePaster.copy(clipping)
        let what = switch clipping {
        case .file: "The video"
        case .image: "The image"
        }
        toast.present(ToastContent(title: "Copied", subtitle: "\(what) is on your clipboard.", thumbnail: ImageCodec.thumbnail(at: url)))
    }

    /// What a saved reference puts on the clipboard: the .mp4 for a recording, the image otherwise.
    private static func clipping(image url: URL, video: URL?) -> Clipping? {
        if let video, FileManager.default.fileExists(atPath: video.path) { return .file(video) }
        return ImageCodec.load(url).map(Clipping.image)
    }

    private func send(image url: URL, video: URL?, thumbnail: NSImage?) {
        guard let clipping = Self.clipping(image: url, video: video) else { return }
        let thumbnail = thumbnail ?? ImageCodec.thumbnail(at: url)
        let previous = lastExternalApp
        Task {
            let paste = await ClaudePaster.paste(clipping, target: pasteTarget, previous: previous)
            toast.present(Self.pasteOnlyToast(paste, thumbnail: thumbnail))
        }
    }

    func reveal(_ item: RecentItem) {
        closeMenuPanel()
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }

    func sendToClaude(_ item: RecentItem) {
        closeMenuPanel()
        send(image: item.fileURL, video: item.videoURL, thumbnail: item.thumbnail)
    }

    // MARK: Settings & housekeeping

    func openLibrary() {
        closeMenuPanel()
        try? Library(root: libraryRoot).ensure()
        NSWorkspace.shared.open(libraryRoot)
    }

    func openSettings() {
        closeMenuPanel()
        SettingsWindowController.shared.show(model: self)
    }

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Keychain.setAPIKey(trimmed)
        hasAPIKey = Keychain.hasAPIKey
    }

    func removeAPIKey() {
        Keychain.setAPIKey(nil)
        hasAPIKey = false
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        panel.directoryURL = libraryRoot
        if panel.runModal() == .OK, let url = panel.url { libraryRoot = url }
    }

    func refreshPermissions() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        accessibilityGranted = AXIsProcessTrusted()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
    }

    func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func quit() { NSApp.terminate(nil) }

    /// Closes the menu-bar panel only; the gallery and Settings windows stay put.
    private func closeMenuPanel() {
        if let menuWindow, menuWindow.isVisible { menuWindow.close() }
    }
}
