import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// What goes on the clipboard: a still image, or a recording as its .mp4 file.
enum Clipping {
    case image(CGImage)
    case file(URL)
}

/// Puts the screenshot on the clipboard, brings the target app forward and presses ⌘V.
/// It never presses Return: the user adds their message and sends it.
enum ClaudePaster {
    static let claudeBundleID = "com.anthropic.claudefordesktop"

    static func copy(_ clipping: Clipping) {
        switch clipping {
        case .image(let image): copy(image)
        case .file(let url): copy(file: url)
        }
    }

    static func copy(_ image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
    }

    /// Copies the file itself, as Finder does, so Claude gets the whole video rather than a still.
    static func copy(file url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    static func paste(_ clipping: Clipping, target: PasteTarget, previous: NSRunningApplication?) async -> PasteResult {
        copy(clipping)

        let app: NSRunningApplication?
        switch target {
        case .claudeApp:
            app = await runningClaude()
            if app == nil { return .copied(reason: "Claude isn't installed.") }
        case .previousApp:
            app = previous
            if app == nil { return .copied(reason: "There was no app to paste into.") }
        }
        guard let app else { return .copied(reason: "") }

        app.activate()
        guard AXIsProcessTrusted() else {
            return .copied(reason: "Allow Accessibility for Refshot in Settings so it can paste for you.")
        }

        // Wait for the app to come forward before pressing ⌘V.
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .milliseconds(140))
        pressCommandV()
        return .pasted(appName: app.localizedName ?? "Claude")
    }

    private static func runningClaude() async -> NSRunningApplication? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleID).first {
            return running
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundleID) else { return nil }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleID).first,
               running.isFinishedLaunching {
                try? await Task.sleep(for: .milliseconds(1200)) // let the window and composer appear
                return running
            }
        }
        return nil
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
