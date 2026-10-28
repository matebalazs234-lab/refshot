import AppKit

// `Refshot --render-previews <folder>` draws every screen to PNGs (light and dark) and exits.
let arguments = CommandLine.arguments
if let flag = arguments.firstIndex(of: "--render-previews") {
    let folder = flag + 1 < arguments.count ? arguments[flag + 1] : "previews"
    _ = NSApplication.shared
    PreviewRenderer.run(to: URL(fileURLWithPath: folder, isDirectory: true))
    exit(0)
}

// `Refshot --render-icon <folder.iconset>` writes the app icon for the build script.
if let flag = arguments.firstIndex(of: "--render-icon"), flag + 1 < arguments.count {
    _ = NSApplication.shared
    AppIcon.writeIconset(to: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
    exit(0)
}

RefshotApp.main()
