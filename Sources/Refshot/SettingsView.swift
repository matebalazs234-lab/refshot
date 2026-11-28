import SwiftUI

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        model.refreshPermissions()
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView().environment(model).claudeThemed())
            let window = NSWindow(contentViewController: controller)
            window.title = "Refshot Settings"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .claudeBackground
            window.isReleasedWhenClosed = false
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var keyDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ApertureView(size: 22, color: theme.mark)
                Text("Settings").font(.serif(25)).foregroundStyle(theme.text)
            }
            .padding(.bottom, 4)

            Section("Classification", caption: "Library and Both shots go to Claude Haiku 5.5, which names the type, style and mood. About $0.0005 a shot. Private shots never leave this Mac.") {
                if model.hasAPIKey {
                    HStack(spacing: 8) {
                        StatusDot(ok: true)
                        Text("API key saved in your Keychain").font(.system(size: 13)).foregroundStyle(theme.text)
                        Spacer()
                        Button("Remove") { model.removeAPIKey() }.buttonStyle(QuietButtonStyle())
                    }
                } else {
                    HStack(spacing: 8) {
                        SecureField("sk-ant-…", text: $keyDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(theme.text)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.bg))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                            .onSubmit(save)
                        Button("Save", action: save)
                            .buttonStyle(ClayButtonStyle())
                            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }

            Section("Paste into", caption: "Where Claude and Both shots land. Refshot pastes into the message box and never presses send.") {
                HStack(spacing: 6) {
                    ForEach(PasteTarget.allCases) { target in
                        Choice(label: target.label, selected: model.pasteTarget == target) { model.pasteTarget = target }
                    }
                    Spacer()
                }
            }

            Section("Library folder") {
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(theme.text2)
                    Text(model.libraryRoot.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Change…") { model.chooseLibraryFolder() }.buttonStyle(QuietButtonStyle())
                    Button("Show") { model.openLibrary() }.buttonStyle(QuietButtonStyle())
                }
            }

            Section("Permissions", caption: "macOS asks once, and remembers it as long as Refshot stays signed with your certificate.") {
                PermissionRow(title: "Screen Recording", detail: "To take the screenshot", granted: model.screenRecordingGranted) {
                    model.openScreenRecordingSettings()
                }
                PermissionRow(title: "Accessibility", detail: "To paste into Claude for you", granted: model.accessibilityGranted) {
                    model.requestAccessibility()
                }
                HStack {
                    Spacer()
                    Button("Check again") { model.refreshPermissions() }.buttonStyle(LinkButtonStyle())
                }
            }

            Section("Capture") {
                HStack(spacing: 4) {
                    Text("Shortcut").font(.system(size: 13)).foregroundStyle(theme.text)
                    Spacer()
                    if model.isRecordingShortcut {
                        Text("Press the new shortcut…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.accentText)
                            .padding(.trailing, 6)
                        Button("Cancel") { model.cancelRecordingShortcut() }.buttonStyle(QuietButtonStyle())
                    } else {
                        ForEach(Array(model.shortcut.glyphs.enumerated()), id: \.offset) { _, glyph in KeyCap(glyph) }
                        Button("Change") { model.startRecordingShortcut() }
                            .buttonStyle(QuietButtonStyle())
                            .padding(.leading, 6)
                    }
                }
                if let message = model.shortcutMessage {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.accentText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("A key that doesn't type anything, like F5 or F13, works on its own. Letters and numbers need ⌘, ⌃ or ⌥. If you pick F5, the mic key on your Mac's keyboard works as F5 while Refshot is running, instead of starting Dictation.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.text2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ask what you like after each capture").font(.system(size: 13)).foregroundStyle(theme.text)
                        Text("A note like “the donut chart” or “the colors”. Claude describes that part.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.text2)
                    }
                    Spacer()
                    ClaySwitch(isOn: model.askForNote) { model.askForNote.toggle() }
                }
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Outline what's under the pointer").font(.system(size: 13)).foregroundStyle(theme.text)
                        Text("The post, card or image you point at is outlined. Click to take it, or scroll to make the outline bigger or smaller. Dragging still works.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    ClaySwitch(isOn: model.smartSelect) { model.smartSelect.toggle() }
                }
                Text("On the capture screen, press 1–4 to switch mode and Esc to cancel.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.text2)
                HStack {
                    Text("Open Refshot at login").font(.system(size: 13)).foregroundStyle(theme.text)
                    Spacer()
                    ClaySwitch(isOn: model.launchAtLogin) { model.setLaunchAtLogin(!model.launchAtLogin) }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 34)
        .padding(.bottom, 24)
        .frame(width: 500)
        .background(theme.bg)
    }

    private func save() {
        model.saveAPIKey(keyDraft)
        keyDraft = ""
    }
}

private struct Section<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let caption: String?
    @ViewBuilder let content: Content

    init(_ title: String, caption: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.caption = caption
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.serif(15, .semibold)).foregroundStyle(theme.text)
                if let caption {
                    Text(caption)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(theme, radius: 12)
    }
}

private struct Choice: View {
    @Environment(\.theme) private var theme
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(selected ? theme.accentText : theme.text2)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? theme.accentSoft : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ClaySwitch: View {
    @Environment(\.theme) private var theme
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Capsule()
                .fill(isOn ? theme.accent : theme.sunken)
                .overlay(Capsule().strokeBorder(isOn ? Color.clear : theme.border, lineWidth: 1))
                .frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.15), radius: 1, y: 1).padding(2)
                }
                .animation(.snappy(duration: 0.18), value: isOn)
        }
        .buttonStyle(.plain)
    }
}

private struct PermissionRow: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(ok: granted)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(theme.text2)
            }
            Spacer()
            if granted {
                Text("Allowed").font(.system(size: 12)).foregroundStyle(theme.text2)
            } else {
                Button("Allow…", action: action).buttonStyle(ClayButtonStyle())
            }
        }
    }
}
