import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound

    var errorDescription: String? {
        switch self {
        case .displayNotFound: "Couldn't find that display."
        }
    }
}

enum ScreenCapturer {
    /// Captures `rect` (global Cocoa coordinates) at the display's full pixel density, in sRGB.
    static func capture(rect: CGRect, on screen: NSScreen, pixelsPerPoint: CGFloat? = nil) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID })
        else { throw CaptureError.displayNotFound }

        // Leave our own overlay windows out of the picture.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        // ScreenCaptureKit wants display-local points with a top-left origin.
        let local = CGRect(
            x: rect.minX - screen.frame.minX,
            y: screen.frame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
        let scale = pixelsPerPoint ?? CGFloat(filter.pointPixelScale)

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = local
        configuration.width = Int((local.width * scale).rounded())
        configuration.height = Int((local.height * scale).rounded())
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.colorSpaceName = CGColorSpace.sRGB

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

extension ScreenCapturer {
    /// The whole display at one pixel per point, behind the capture screen, for finding cards.
    static func snapshot(of screen: NSScreen) async throws -> CGImage {
        try await capture(rect: screen.frame, on: screen, pixelsPerPoint: 1)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension SourceInfo {
    /// The app (and its front window title) the screenshot was taken from.
    static func from(_ app: NSRunningApplication?) -> SourceInfo? {
        guard let app else { return nil }
        var title: String?
        if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            title = windows.first {
                ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier
                    && ($0[kCGWindowLayer as String] as? Int) == 0
            }?[kCGWindowName as String] as? String
        }
        return SourceInfo(
            app: app.localizedName,
            bundleID: app.bundleIdentifier,
            windowTitle: (title?.isEmpty ?? true) ? nil : title
        )
    }
}
