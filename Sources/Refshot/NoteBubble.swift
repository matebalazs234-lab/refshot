import AppKit
import Observation
import SwiftUI

@Observable
final class NoteBubbleModel {
    static let focusOptions = ["Overall vibe", "Colors", "Layout", "Typography", "One element"]
    static let waitWithoutTyping: TimeInterval = 8

    var text = ""
    var focus: Set<String> = []
    var mode: CaptureMode = .both
    var thumbnail: NSImage?
    /// Set while the bubble will move on by itself; cleared as soon as the user starts answering.
    var countdownStart: Date?

    /// "Colors, Layout: the gradient in the header", or nil when nothing was said.
    var note: String? {
        let chips = Self.focusOptions.filter { focus.contains($0) }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (chips.isEmpty, typed.isEmpty) {
        case (true, true): return nil
        case (false, true): return chips.joined(separator: ", ")
        case (true, false): return typed
        case (false, false): return chips.joined(separator: ", ") + ": " + typed
        }
    }
}

enum BubbleResult {
    /// Keep the shot; the note is nil when skipped or timed out.
    case keep(note: String?)
    /// Throw the shot away: nothing is saved, pasted or sent.
    case discard
}

/// Right after a capture: "What do you like about it?" The answer steers the classification.
final class NoteBubbleController {
    private let model = NoteBubbleModel()
    private var panel: NSPanel?
    private var continuation: CheckedContinuation<BubbleResult, Never>?
    private var timeout: Task<Void, Never>?
    private var resignObserver: NSObjectProtocol?

    func ask(thumbnail: NSImage, mode: CaptureMode, near rect: CGRect, on screen: NSScreen) async -> BubbleResult {
        // A new capture while the last bubble is still open: keep what was typed there and move on.
        if continuation != nil { finish(.keep(note: model.note)) }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            show(thumbnail: thumbnail, mode: mode, near: rect, on: screen)
        }
    }

    private func show(thumbnail: NSImage, mode: CaptureMode, near rect: CGRect, on screen: NSScreen) {
        model.text = ""
        model.focus = []
        model.mode = mode
        model.thumbnail = thumbnail
        model.countdownStart = Date()

        let panel = BubblePanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = NoteBubbleView(
            model: model,
            onSubmit: { [weak self] in self?.finish(.keep(note: self?.model.note)) },
            onSkip: { [weak self] in self?.finish(.keep(note: nil)) },
            onDiscard: { [weak self] in self?.finish(.discard) },
            onActivity: { [weak self] in self?.stopCountdown() }
        )
        let hosting = NSHostingView(rootView: view.claudeThemed())
        panel.contentView = hosting
        let size = hosting.fittingSize
        panel.setFrame(placement(for: size, near: rect, on: screen), display: true)
        self.panel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        // Clicking away keeps whatever was typed and moves on.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.keep(note: self?.model.note)) }
        }

        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NoteBubbleModel.waitWithoutTyping))
            guard !Task.isCancelled, let self, self.model.countdownStart != nil else { return }
            self.finish(.keep(note: nil))
        }
    }

    private func stopCountdown() {
        guard model.countdownStart != nil else { return }
        model.countdownStart = nil
        timeout?.cancel()
    }

    private func finish(_ result: BubbleResult) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        continuation.resume(returning: result)
    }

    /// Just below the captured area, like the macOS screenshot thumbnail; above or inside when there's no room.
    private func placement(for size: CGSize, near rect: CGRect, on screen: NSScreen) -> CGRect {
        let area = screen.visibleFrame
        let x = min(max(rect.minX - 16, area.minX + 8), area.maxX - size.width - 8)
        var y = rect.minY - size.height + 4
        if y < area.minY + 8 { y = rect.maxY - 4 }
        if y + size.height > area.maxY - 8 { y = max(rect.minY + 8, area.minY + 8) }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct NoteBubbleView: View {
    @Environment(\.theme) private var theme
    let model: NoteBubbleModel
    let onSubmit: () -> Void
    let onSkip: () -> Void
    let onDiscard: () -> Void
    let onActivity: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Group {
                    if let thumbnail = model.thumbnail {
                        Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        theme.sunken
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                VStack(alignment: .leading, spacing: 2) {
                    Text("What do you like about it?")
                        .font(.serif(15, .semibold))
                        .foregroundStyle(theme.text)
                    Text(model.mode == .privately
                         ? "Saved with the shot. Stays on this Mac."
                         : "Claude will focus its description on this.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.text2)
                }
                Spacer(minLength: 0)
                ApertureView(size: 14, color: theme.mark)
            }

            TextField("e.g. the donut chart, the soft colors, the overall vibe", text: $model.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(theme.text)
                .lineLimit(1...3)
                .focused($focused)
                .onSubmit(onSubmit)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.bg))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(focused ? theme.accent.opacity(0.5) : theme.border, lineWidth: 1)
                )

            FlowLayout(spacing: 5) {
                ForEach(NoteBubbleModel.focusOptions, id: \.self) { option in
                    FilterChip(label: option, selected: model.focus.contains(option)) {
                        if model.focus.contains(option) { model.focus.remove(option) } else { model.focus.insert(option) }
                        onActivity()
                    }
                }
            }

            HStack(spacing: 6) {
                KeyCap("↩", compact: true)
                Text("Save").font(.system(size: 11.5)).foregroundStyle(theme.text2)
                KeyCap("esc", compact: true).padding(.leading, 6)
                Text("Skip").font(.system(size: 11.5)).foregroundStyle(theme.text2)
                if let start = model.countdownStart {
                    TimelineView(.animation) { context in
                        let left = max(0, NoteBubbleModel.waitWithoutTyping - context.date.timeIntervalSince(start))
                        HStack(spacing: 5) {
                            Capsule()
                                .fill(theme.border)
                                .frame(width: 30, height: 3)
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(theme.accent.opacity(0.7))
                                        .frame(width: 30 * left / NoteBubbleModel.waitWithoutTyping, height: 3)
                                }
                            Text("\(Int(left.rounded(.up)))s")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(theme.text3)
                        }
                    }
                    .padding(.leading, 8)
                    .help("Saves without a note when the time runs out")
                }
                Spacer(minLength: 0)
                Button(action: onDiscard) {
                    Label("Discard", systemImage: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(LinkButtonStyle(muted: true))
                .help("Throw this screenshot away. Nothing is saved or sent.")
            }
        }
        .padding(14)
        .frame(width: 400)
        .card(theme, radius: 16)
        .padding(16)
        .onAppear { focused = true }
        .onChange(of: model.text) { onActivity() }
        .onExitCommand(perform: onSkip)
    }
}
