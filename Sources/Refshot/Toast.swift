import AppKit
import Observation
import SwiftUI

enum ToastAction: Equatable {
    /// Move this saved shot to the Trash.
    case discard(String)
    /// Bring back a shot that was just moved to the Trash.
    case undoTrash(String)
}

struct ToastContent {
    var title: String
    var subtitle: String
    var thumbnail: NSImage?
    var chips: [String] = []
    var palette: [String] = []
    var working = false
    var isError = false
    var fileURL: URL?
    /// Set for saved shots: clicking the toast opens the library on this reference.
    var recordID: String?
    var action: ToastAction?
}

@Observable
final class ToastModel {
    var content = ToastContent(title: "", subtitle: "")
}

/// Small card in the top-right corner that reports what happened to a capture.
final class ToastController {
    let model = ToastModel()
    var onOpen: ((String) -> Void)?
    var onAction: ((ToastAction) -> Void)?
    private var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var hideTask: Task<Void, Never>?
    private var token = UUID()

    @discardableResult
    func present(_ content: ToastContent) -> UUID {
        token = UUID()
        apply(content)
        return token
    }

    /// Updates the toast only if it still belongs to the same capture.
    func update(_ token: UUID, _ content: ToastContent) {
        guard token == self.token else { return }
        apply(content)
    }

    private func apply(_ content: ToastContent) {
        model.content = content
        let panel = panel ?? makePanel()
        hideTask?.cancel()

        Task {
            try? await Task.sleep(for: .milliseconds(16)) // let SwiftUI lay out the new content
            layout(panel)
            if !panel.isVisible || panel.alphaValue < 1 {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    panel.animator().alphaValue = 1
                }
            }
        }

        guard !content.working else { return }
        let delay: Duration = content.isError ? .seconds(7) : .seconds(4.5)
        hideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }
        Task {
            try? await Task.sleep(for: .milliseconds(240))
            if panel.alphaValue == 0 { panel.orderOut(nil) }
        }
    }

    private func clicked() {
        if let id = model.content.recordID, let onOpen {
            onOpen(id)
        } else if let url = model.content.fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        hide()
    }

    private func makePanel() -> NSPanel {
        let panel = ToastPanel(
            contentRect: CGRect(x: 0, y: 0, width: 360, height: 110),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = ToastView(
            model: model,
            onTap: { [weak self] in self?.clicked() },
            onAction: { [weak self] action in self?.onAction?(action) }
        )
        .claudeThemed()
        let hosting = NSHostingView(rootView: AnyView(view))
        panel.contentView = hosting
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    private func layout(_ panel: NSPanel) {
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        panel.setFrame(CGRect(x: area.maxX - size.width - 4, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
    }
}

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

struct ToastView: View {
    @Environment(\.theme) private var theme
    let model: ToastModel
    var onTap: () -> Void = {}
    var onAction: (ToastAction) -> Void = { _ in }

    var body: some View {
        let content = model.content
        HStack(alignment: .center, spacing: 12) {
            Group {
                if let thumbnail = content.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    theme.sunken.overlay(ApertureView(size: 18, color: theme.mark))
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(content.title)
                        .font(.serif(14.5, .semibold))
                        .foregroundStyle(content.isError ? theme.accentText : theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if content.working { ApertureView(size: 13, color: theme.mark, spinning: true) }
                    switch content.action {
                    case .discard(let id):
                        Button { onAction(.discard(id)) } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.text2)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(theme.text.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("Move to Trash. Anything already pasted into Claude stays there.")
                    case .undoTrash(let id):
                        Button("Undo") { onAction(.undoTrash(id)) }
                            .buttonStyle(LinkButtonStyle())
                    case nil:
                        EmptyView()
                    }
                }
                if !content.subtitle.isEmpty {
                    Text(content.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !content.chips.isEmpty || !content.palette.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(content.chips, id: \.self) { TypeChip($0) }
                        Spacer(minLength: 4)
                        PaletteDots(hexes: content.palette)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(width: 336, alignment: .leading)
        .card(theme, radius: 14)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .padding(12)
    }
}
