import SwiftUI

struct RefshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanelView()
                .environment(AppModel.shared)
                .claudeThemed()
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Classifier.eraseRequestCache()
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.start()
    }

    /// Opening the app again (Finder, Spotlight, Launchpad) shows the library, since the
    /// menu-bar icon can be hidden behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.openGallery()
        return false
    }

    /// Give the mic key back to Dictation while Refshot isn't running.
    func applicationWillTerminate(_ notification: Notification) {
        MicKey.sendsF5(false)
    }
}
