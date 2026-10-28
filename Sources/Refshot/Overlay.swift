import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Selection {
    /// In global Cocoa screen coordinates (origin bottom-left of the primary display).
    let rect: CGRect
    let screen: NSScreen
}

/// Dims every display, lets the user drag out a region, and hands back the rectangle.
final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<Selection?, Never>?

    var isShowing: Bool { continuation != nil }

    func select(model: AppModel) async -> Selection? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            show(model: model)
        }
    }

    private func show(model: AppModel) {
        let mouse = NSEvent.mouseLocation
        let keyScreen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main

        for screen in NSScreen.screens {
            let window = OverlayWindow(screen: screen)
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.screen = screen
            view.controller = self
            window.contentView = view

            if screen == keyScreen {
                let toolbar = NSHostingView(rootView: OverlayToolbar().environment(model).claudeThemed())
                let size = toolbar.fittingSize
                toolbar.frame = CGRect(
                    x: (screen.frame.width - size.width) / 2,
                    y: screen.frame.height - size.height - 28,
                    width: size.width,
                    height: size.height
                )
                view.addSubview(toolbar)
                view.toolbar = toolbar
            }
            window.orderFrontRegardless()
            windows.append(window)
        }

        NSApp.activate(ignoringOtherApps: true)
        if let keyWindow = windows.first(where: { $0.targetScreen == keyScreen }) ?? windows.first {
            keyWindow.makeKeyAndOrderFront(nil)
            keyWindow.makeFirstResponder(keyWindow.contentView)
        }
    }

    func selectionBegan(in active: SelectionView) {
        for window in windows {
            guard let view = window.contentView as? SelectionView, view !== active else { continue }
            view.clear()
        }
    }

    func finish(_ selection: Selection?) {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        continuation?.resume(returning: selection)
        continuation = nil
    }
}

final class OverlayWindow: NSWindow {
    let targetScreen: NSScreen

    init(screen: NSScreen) {
        targetScreen = screen
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    weak var controller: OverlayController?
    var screen: NSScreen?
    weak var toolbar: NSView?

    private var start: CGPoint?
    private var current: CGPoint?

    private var selectionRect: CGRect? {
        guard let start, let current else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        ).integral
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func clear() {
        start = nil
        current = nil
        needsDisplay = true
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        start = point
        current = point
        toolbar?.isHidden = true
        controller?.selectionBegan(in: self)
        window?.makeKey()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        current = CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let rect = selectionRect, rect.width >= 4, rect.height >= 4, let screen else {
            clear()
            toolbar?.isHidden = false
            return
        }
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        controller?.finish(Selection(rect: global, screen: screen))
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            controller?.finish(nil)
            return
        }
        let model = AppModel.shared
        if event.charactersIgnoringModifiers?.lowercased() == "v" {
            model.captureKind = model.captureKind == .video ? .photo : .video
            return
        }
        if event.keyCode == UInt16(kVK_Tab) {
            let all = CaptureMode.allCases
            let index = all.firstIndex(of: model.mode) ?? 0
            model.mode = all[(index + 1) % all.count]
            return
        }
        if let key = event.charactersIgnoringModifiers, let mode = CaptureMode.allCases.first(where: { $0.key == key }) {
            model.mode = mode
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.08, green: 0.078, blue: 0.07, alpha: 0.36).setFill()
        bounds.fill()

        guard let rect = selectionRect, rect.width > 0, rect.height > 0 else { return }

        NSColor.clear.setFill()
        rect.fill(using: .copy)

        let border = NSBezierPath(rect: rect.insetBy(dx: -0.75, dy: -0.75))
        border.lineWidth = 1.5
        NSColor.clay.setStroke()
        border.stroke()

        // Corner handles: small ivory squares with a clay edge.
        let handle: CGFloat = 7
        for corner in [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ] {
            let square = NSBezierPath(
                roundedRect: CGRect(x: corner.x - handle / 2, y: corner.y - handle / 2, width: handle, height: handle),
                xRadius: 1.5, yRadius: 1.5
            )
            NSColor(srgbRed: 0xFA / 255, green: 0xF9 / 255, blue: 0xF5 / 255, alpha: 1).setFill()
            square.fill()
            square.lineWidth = 1.25
            square.stroke()
        }

        // Size label in a clay pill below the selection (inside it when there is no room).
        let text = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        var pill = CGRect(x: rect.minX, y: rect.minY - size.height - 14, width: size.width + 14, height: size.height + 6)
        if pill.minY < 6 { pill.origin.y = rect.minY + 8; pill.origin.x = rect.minX + 8 }
        NSColor.clay.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        text.draw(at: CGPoint(x: pill.minX + 7, y: pill.minY + 3), withAttributes: attributes)
    }
}

/// Floating pill at the top of the capture screen: what to do with the shot, switchable with 1–4.
struct OverlayToolbar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    ApertureView(size: 15, color: theme.mark)
                    Text(model.captureKind == .video ? "Drag to record" : "Drag to capture")
                        .font(.serif(14.5))
                        .foregroundStyle(theme.text)
                }
                Rectangle().fill(theme.border).frame(width: 1, height: 20)
                HStack(spacing: 0) {
                    kindButton(.photo, symbol: "camera", label: "Shot")
                    kindButton(.video, symbol: "video", label: "Video")
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(theme.sunken))
                KeyCap("V", compact: true)
                Rectangle().fill(theme.border).frame(width: 1, height: 20)
                HStack(spacing: 5) {
                    ForEach(CaptureMode.allCases) { mode in
                        ModeChip(mode: mode, selected: model.mode == mode, keyHint: mode.key) {
                            model.mode = mode
                        }
                    }
                }
                Rectangle().fill(theme.border).frame(width: 1, height: 20)
                KeyCap("esc")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 18, y: 6)

            Text(model.captureKind == .video
                 ? "\(model.mode.hint) · up to \(Int(AppModel.recordingLimit)) seconds, press \(model.shortcut.display) to stop"
                 : model.mode.hint)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        }
        .padding(24)
    }

    private func kindButton(_ kind: CaptureKind, symbol: String, label: String) -> some View {
        let selected = model.captureKind == kind
        return Button { model.captureKind = kind } label: {
            Label(label, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? theme.text : theme.text2)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? theme.surface : Color.clear))
                .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
