import AVFoundation
import AppKit
import ScreenCaptureKit
import SwiftUI

/// A finished recording, still in a temporary file until it's saved.
struct VideoClip {
    let url: URL
    let duration: Double
    /// Size of the recorded video in pixels.
    let size: CGSize
    /// Evenly spaced frames, with the second each was taken at.
    let frames: [(image: CGImage, time: Double)]

    var middleFrame: CGImage? { frames.isEmpty ? nil : frames[frames.count / 2].image }
}

/// Records a region of one display straight to an .mp4 (ScreenCaptureKit's recording output, macOS 15+).
final class ScreenRecorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    private var stream: SCStream?
    private var finished: CheckedContinuation<Void, Error>?

    func start(rect: CGRect, on screen: NSScreen, to url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID })
        else { throw CaptureError.displayNotFound }

        // Our own recording frame and controls stay out of the video.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(
            display: display, excludingApplications: content.applications.filter { $0.processID == ownPID }, exceptingWindows: []
        )
        let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let scale = CGFloat(filter.pointPixelScale)

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = local
        configuration.width = Self.even(local.width * scale)   // H.264 needs even dimensions
        configuration.height = Self.even(local.height * scale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = true
        configuration.capturesAudio = false
        configuration.colorSpaceName = CGColorSpace.sRGB

        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = url
        recording.outputFileType = .mp4
        recording.videoCodecType = .h264

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addRecordingOutput(SCRecordingOutput(configuration: recording, delegate: self))
        try await stream.startCapture()
        self.stream = stream
    }

    /// Stops and waits until the file has been written.
    func stop() async throws {
        guard let stream else { return }
        self.stream = nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finished = continuation
            stream.stopCapture { [weak self] error in
                Task { @MainActor in
                    if let error {
                        self?.finish(error)
                    } else {
                        // The "finished recording" callback normally follows; don't wait forever for it.
                        try? await Task.sleep(for: .seconds(3))
                        self?.finish(nil)
                    }
                }
            }
        }
    }

    private func finish(_ error: Error?) {
        guard let finished else { return }
        self.finished = nil
        if let error { finished.resume(throwing: error) } else { finished.resume() }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(nil) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in self.finish(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in self.finish(error) }
    }

    private static func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded()) & ~1) }
}

enum VideoFrames {
    /// Reads a recording and pulls `count` evenly spaced frames from it.
    static func load(_ url: URL, count: Int = 6) async throws -> VideoClip {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        var size = CGSize(width: 1280, height: 720)
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let natural = try await track.load(.naturalSize)
            size = CGSize(width: abs(natural.width), height: abs(natural.height))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)

        var frames: [(image: CGImage, time: Double)] = []
        for index in 0..<count {
            let seconds = max(0, duration * (Double(index) + 0.5) / Double(count))
            let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            frames.append((image, seconds))
        }
        return VideoClip(url: url, duration: duration, size: size, frames: frames)
    }

    /// The frames in a 3-column grid with timestamps: what Claude and the library see of a clip.
    static func contactSheet(_ frames: [(image: CGImage, time: Double)]) -> CGImage? {
        guard let first = frames.first?.image else { return nil }
        let columns = min(3, frames.count)
        let rows = Int((Double(frames.count) / Double(columns)).rounded(.up))
        let cellWidth = 640
        let cellHeight = Int((Double(cellWidth) * Double(first.height) / Double(max(first.width, 1))).rounded())
        let gap = 8
        let width = columns * cellWidth + (columns + 1) * gap
        let height = rows * cellHeight + (rows + 1) * gap
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.setFillColor(CGColor(srgbRed: 0x1F / 255, green: 0x1E / 255, blue: 0x1D / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        for (index, frame) in frames.enumerated() {
            let column = index % columns
            let row = index / columns
            // Core Graphics counts from the bottom; the first row goes on top.
            let cell = CGRect(
                x: gap + column * (cellWidth + gap),
                y: height - (row + 1) * (cellHeight + gap),
                width: cellWidth,
                height: cellHeight
            )
            context.draw(frame.image, in: cell)
            let label = clock(frame.time, tenths: true) as NSString
            let size = label.size(withAttributes: attributes)
            let pill = CGRect(x: cell.minX + 10, y: cell.minY + 10, width: size.width + 16, height: size.height + 6)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            label.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// "0:07", or "0:07.5" with tenths.
    static func clock(_ seconds: Double, tenths: Bool = false) -> String {
        let minutes = Int(seconds) / 60
        let rest = seconds - Double(minutes * 60)
        return tenths ? String(format: "%d:%04.1f", minutes, rest) : String(format: "%d:%02d", minutes, Int(rest))
    }
}

// MARK: - While recording

/// A dashed clay frame around the recorded area and a small control bar beside it.
final class RecordingHUD {
    private var border: NSWindow?
    private var controls: NSPanel?

    func show(
        around rect: CGRect, on screen: NSScreen, startedAt: Date, limit: TimeInterval, shortcut: String,
        onStop: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        hide()

        let border = NSWindow(contentRect: rect.insetBy(dx: -4, dy: -4), styleMask: .borderless, backing: .buffered, defer: false)
        border.level = .statusBar
        border.isOpaque = false
        border.backgroundColor = .clear
        border.hasShadow = false
        border.ignoresMouseEvents = true
        border.isReleasedWhenClosed = false
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        border.contentView = DashedBorderView()
        border.orderFrontRegardless()
        self.border = border

        let panel = HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let hosting = NSHostingView(rootView: RecordingControlsView(
            startedAt: startedAt, limit: limit, shortcut: shortcut, onStop: onStop, onCancel: onCancel
        ).claudeThemed())
        panel.contentView = hosting
        let size = hosting.fittingSize
        let area = screen.visibleFrame
        var origin = CGPoint(x: rect.maxX - size.width + 14, y: rect.maxY + 2)
        if origin.y + size.height > area.maxY { origin.y = rect.minY - size.height - 2 }
        if origin.y < area.minY { origin.y = rect.maxY - size.height - 10 }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        controls = panel
    }

    func hide() {
        border?.orderOut(nil)
        controls?.orderOut(nil)
        border = nil
        controls = nil
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

private final class DashedBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        NSColor.clay.setStroke()
        path.stroke()
    }
}

struct RecordingControlsView: View {
    @Environment(\.theme) private var theme
    let startedAt: Date
    let limit: TimeInterval
    let shortcut: String
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation) { context in
                let elapsed = min(context.date.timeIntervalSince(startedAt), limit)
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color(hex: 0xE5484D))
                        .frame(width: 9, height: 9)
                        .opacity(0.5 + 0.5 * abs(sin(elapsed * 2.6)))
                    Text(VideoFrames.clock(elapsed))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.text)
                    Text("/ \(VideoFrames.clock(limit))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(theme.text3)
                }
            }
            Button(action: onStop) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).frame(width: 8, height: 8)
                    Text("Stop")
                }
            }
            .buttonStyle(ClayButtonStyle())
            .help("Stop recording (or press \(shortcut))")
            KeyCap(shortcut, compact: true)
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(QuietButtonStyle())
            .help("Cancel. Nothing is kept.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(theme.bg))
        .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(14)
    }
}

// MARK: - Playback

/// A silent, looping video, used for hover previews and the library's detail panel.
struct LoopingVideoView: NSViewRepresentable {
    let url: URL
    var fill = true

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.play(url, fill: fill)
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        if view.url != url { view.play(url, fill: fill) }
    }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.stop()
    }

    final class PlayerView: NSView {
        private let playerLayer = AVPlayerLayer()
        private var looper: AVPlayerLooper?
        private(set) var url: URL?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }

        func play(_ url: URL, fill: Bool) {
            self.url = url
            let player = AVQueuePlayer()
            player.isMuted = true
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
            playerLayer.player = player
            player.play()
        }

        func stop() {
            playerLayer.player?.pause()
            playerLayer.player = nil
            looper = nil
        }
    }
}
