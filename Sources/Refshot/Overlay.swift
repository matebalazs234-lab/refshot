import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Selection {
    /// In global Cocoa screen coordinates (origin bottom-left of the primary display).
    let rect: CGRect
    let screen: NSScreen
}

/// Dims every display, lets the user drag out a region, and hands back the rectangle.
/// With smart selection on, it also outlines what's under the pointer, ready to click.
final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<Selection?, Never>?

    /// The smart outline: what can be outlined where the pointer is, and which one is.
    private struct Outline {
        let screen: NSScreen
        var regions: SmartRegions
        var index: Int
        var rect: CGRect { regions.rects[index] }
    }
    private var smartSelect = false
    private var outline: Outline?
    /// The user picked the outline's size with the wheel or arrows, so hovering keeps it.
    private var stepped = false
    private var dragging = false
    private var snapshots: [CGDirectDisplayID: Bitmap] = [:]
    private var detecting = false
    private var pendingPoint: CGPoint?
    /// Bumped each time the overlay closes, so late detections from an earlier one are dropped.
    private var generation = 0
    /// A browser whose enhanced accessibility we switched on, to switch off when we close.
    private var wokenApp: AXUIElement?
    /// Esc cancels even when the overlay doesn't have the keyboard.
    private var escapeMonitors: [Any] = []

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

        smartSelect = model.smartSelect
        if smartSelect { startSmartSelect() }
        watchForEscape()

        NSApp.activate(ignoringOtherApps: true)
        if let keyWindow = windows.first(where: { $0.targetScreen == keyScreen }) ?? windows.first {
            keyWindow.makeKeyAndOrderFront(nil)
            keyWindow.makeFirstResponder(keyWindow.contentView)
        }
    }

    func selectionBegan(in active: SelectionView) {
        dragging = true
        outline = nil
        showOutline()
        for window in windows {
            guard let view = window.contentView as? SelectionView, view !== active else { continue }
            view.clear()
        }
    }

    /// A click that never became a drag.
    func dragAbandoned() {
        dragging = false
        stepped = false
        requestDetection(at: NSEvent.mouseLocation)
    }

    func finish(_ selection: Selection?) {
        guard continuation != nil else { return }
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        generation += 1
        outline = nil
        stepped = false
        dragging = false
        snapshots = [:]
        pendingPoint = nil
        if let wokenApp { SmartSelect.restoreAccessibility(wokenApp) }
        wokenApp = nil
        for monitor in escapeMonitors { NSEvent.removeMonitor(monitor) }
        escapeMonitors = []
        continuation?.resume(returning: selection)
        continuation = nil
    }

    /// The view only hears Esc while it has the keyboard. Clicking the mode pill takes the
    /// keyboard, and macOS sometimes leaves another app in front, so listen app-wide and system-wide.
    private func watchForEscape() {
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isShowing else { return false }
                self.finish(nil)
                return true
            }
            return handled ? nil : event
        }
        // Another app has the keyboard: we may watch its keys (Accessibility) but not swallow them.
        let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            MainActor.assumeIsolated {
                if let self, self.isShowing { self.finish(nil) }
            }
        }
        escapeMonitors = [local, global].compactMap { $0 }
    }

    // MARK: Smart selection

    private func startSmartSelect() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            wokenApp = SmartSelect.wakeAccessibility(pid: front.processIdentifier, bundleID: front.bundleIdentifier)
        }
        requestDetection(at: NSEvent.mouseLocation)

        let generation = generation
        Task {
            // A quiet grab of each screen, for cards a page doesn't describe. Our overlay isn't in it.
            for screen in NSScreen.screens {
                guard let id = screen.displayID,
                      let image = try? await ScreenCapturer.snapshot(of: screen),
                      let bitmap = await SmartSelect.bitmap(from: image)
                else { continue }
                guard self.generation == generation else { return }
                snapshots[id] = bitmap
            }
            guard self.generation == generation, !stepped else { return }
            requestDetection(at: NSEvent.mouseLocation)
        }
        Task {
            // Browsers describe their pages a moment after being asked; look again once they have.
            try? await Task.sleep(for: .milliseconds(700))
            guard self.generation == generation, !stepped else { return }
            requestDetection(at: NSEvent.mouseLocation)
        }
    }

    func pointerMoved(to point: CGPoint) {
        // Inside the outline, keep it: the user may be heading for the click, or chose its size.
        if let outline, outline.screen.frame.contains(point), outline.rect.contains(point),
           stepped || outline.index < outline.regions.rects.count - 1 { return }
        stepped = false
        requestDetection(at: point)
    }

    /// Bigger (+1) or smaller (−1): image, post, column, window.
    func step(by delta: Int) {
        guard var outline else { return }
        let index = min(max(outline.index + delta, 0), outline.regions.rects.count - 1)
        guard index != outline.index else { return }
        outline.index = index
        self.outline = outline
        stepped = true
        showOutline()
    }

    /// Steps through the outline's sizes and wraps around: after the largest comes the smallest.
    /// Returns false when nothing is outlined.
    @discardableResult
    func cycle(by delta: Int) -> Bool {
        guard var outline else { return false }
        let count = outline.regions.rects.count
        guard count > 1 else { return true }
        outline.index = ((outline.index + delta) % count + count) % count
        self.outline = outline
        stepped = true
        showOutline()
        return true
    }

    /// Takes the outlined area, if there is one.
    @discardableResult
    func acceptOutline() -> Bool {
        guard let outline else { return false }
        finish(Selection(rect: outline.rect, screen: outline.screen))
        return true
    }

    private func requestDetection(at point: CGPoint) {
        guard smartSelect, !dragging, continuation != nil else { return }
        pendingPoint = point
        if !detecting { runDetection() }
    }

    private func runDetection() {
        guard let point = pendingPoint else { return }
        pendingPoint = nil
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        detecting = true
        let generation = generation
        let bitmap = screen.displayID.flatMap { snapshots[$0] }
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let ownPID = ProcessInfo.processInfo.processIdentifier
        Task {
            let regions = await SmartSelect.detect(
                at: point, screenFrame: screen.frame, primaryHeight: primaryHeight, bitmap: bitmap, ownPID: ownPID
            )
            detecting = false
            if self.generation == generation, !dragging, !stepped {
                outline = regions.map { Outline(screen: screen, regions: $0, index: $0.preferred) }
                showOutline()
            }
            // Also when this result was stale: a newer capture screen may be waiting its turn.
            if pendingPoint != nil { runDetection() }
        }
    }

    private func showOutline() {
        for window in windows {
            guard let view = window.contentView as? SelectionView else { continue }
            if let outline, outline.screen.displayID == window.targetScreen.displayID {
                view.smartRect = outline.rect.offsetBy(dx: -window.targetScreen.frame.minX, dy: -window.targetScreen.frame.minY)
            } else {
                view.smartRect = nil
            }
        }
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
    /// The mouse went down and moved far enough to be a drag, not a click.
    private var dragging = false
    /// The smart outline on this screen, in view coordinates.
    var smartRect: CGRect? {
        didSet { if smartRect != oldValue { needsDisplay = true } }
    }
    private var scrollAmount: CGFloat = 0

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
        dragging = false
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        start = point
        current = point
        dragging = false
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        current = CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
        if !dragging, let start, hypot(point.x - start.x, point.y - start.y) > 3 {
            dragging = true
            toolbar?.isHidden = true
            controller?.selectionBegan(in: self)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // A click takes the smart outline; a drag takes the dragged rectangle.
        if !dragging, controller?.acceptOutline() == true { return }
        guard dragging, let rect = selectionRect, rect.width >= 4, rect.height >= 4, let screen else {
            let wasDragging = dragging
            clear()
            toolbar?.isHidden = false
            if wasDragging { controller?.dragAbandoned() }
            return
        }
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        controller?.finish(Selection(rect: global, screen: screen))
    }

    override func mouseMoved(with event: NSEvent) {
        guard !dragging, let window else { return }
        let local = event.locationInWindow
        controller?.pointerMoved(to: CGPoint(x: local.x + window.frame.minX, y: local.y + window.frame.minY))
    }

    /// Wheel or two fingers up makes the outline bigger, down makes it smaller.
    override func scrollWheel(with event: NSEvent) {
        guard !dragging else { return }
        let delta = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        if event.phase == .began || event.phase == .mayBegin { scrollAmount = 0 }
        scrollAmount += event.hasPreciseScrollingDeltas ? delta : delta * 12
        if abs(scrollAmount) >= 14 {
            controller?.step(by: scrollAmount > 0 ? 1 : -1)
            scrollAmount = 0
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            controller?.finish(nil)
            return
        }
        switch Int(event.keyCode) {
        case kVK_Tab:
            // Tab steps through the outline's sizes, Shift-Tab back. With nothing outlined it
            // switches the mode, as before.
            if controller?.cycle(by: event.modifierFlags.contains(.shift) ? -1 : 1) == true { return }
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
            if controller?.acceptOutline() == true { return }
        default: break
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

        let rect: CGRect
        let isOutline: Bool
        if dragging, let dragged = selectionRect, dragged.width > 0, dragged.height > 0 {
            rect = dragged
            isOutline = false
        } else if let smartRect {
            rect = smartRect
            isOutline = true
        } else {
            return
        }

        NSColor.clear.setFill()
        rect.fill(using: .copy)

        let border = NSBezierPath(rect: rect.insetBy(dx: -0.75, dy: -0.75))
        border.lineWidth = 1.5
        NSColor.clay.setStroke()
        border.stroke()

        // Corner handles: small ivory squares with a clay edge. A smart outline has none.
        let handle: CGFloat = 7
        for corner in isOutline ? [] : [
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
        let size = "\(Int(rect.width)) × \(Int(rect.height))"
        let text = (isOutline ? "\(size)  ·  click to take, Tab to resize" : size) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = text.size(withAttributes: attributes)
        var pill = CGRect(x: rect.minX, y: rect.minY - textSize.height - 14, width: textSize.width + 14, height: textSize.height + 6)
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
                    Text((model.smartSelect ? "Click or drag to " : "Drag to ") + (model.captureKind == .video ? "record" : "capture"))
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
