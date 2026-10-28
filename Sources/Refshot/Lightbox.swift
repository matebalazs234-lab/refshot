import AVKit
import SwiftUI

/// One reference at full size over the library, on a dark ground. Arrow keys step through the current filter.
struct Lightbox: View {
    @Environment(AppModel.self) private var model
    let record: RefRecord
    /// What the library currently shows, in order, for stepping back and forth.
    let records: [RefRecord]

    private let ink = Color(hex: 0xF5F4EE)
    private let muted = Color(hex: 0xA8A59C)

    var body: some View {
        let gallery = model.gallery
        let library = Library(root: model.libraryRoot)
        let url = library.url(of: record)
        let video = library.videoURL(of: record)
        let index = records.firstIndex(where: { $0.id == record.id })

        ZStack {
            Color(hex: 0x141413).opacity(0.985)
                .contentShape(Rectangle())
                .onTapGesture { close() }

            VStack(spacing: 14) {
                topBar(url: url, video: video)

                Group {
                    if let video {
                        PlayerWithControls(url: video)
                    } else {
                        FullImage(url: url)
                    }
                }
                .aspectRatio(record.aspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 64)

                bottomBar(index: index)
            }
            .padding(.top, 34)
            .padding(.bottom, 18)

            HStack {
                arrow("chevron.left", enabled: (index ?? 0) > 0) { gallery.step(-1, in: records) }
                Spacer()
                arrow("chevron.right", enabled: (index ?? records.count) < records.count - 1) { gallery.step(1, in: records) }
            }
            .padding(.horizontal, 14)
        }
        .environment(\.colorScheme, .dark)
    }

    private func topBar(url: URL, video: URL?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ApertureView(size: 16, color: Color(hex: 0xD97757))
            VStack(alignment: .leading, spacing: 2) {
                Text(record.displayTitle)
                    .font(.serif(19))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Text(meta)
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Button { model.sendToClaude(url: url) } label: {
                Label("Send to Claude", systemImage: "arrow.up")
            }
            .buttonStyle(ClayButtonStyle())
            Button { NSWorkspace.shared.open(video ?? url) } label: {
                Label(video == nil ? "Open in Preview" : "Open in QuickTime", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(QuietButtonStyle())
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                .buttonStyle(QuietButtonStyle())
                .help("Show in Finder")
            Button(action: close) {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    KeyCap("esc", compact: true)
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help("Close (Esc)")
        }
        .padding(.horizontal, 24)
        .claudeThemed()
    }

    private func bottomBar(index: Int?) -> some View {
        HStack(spacing: 14) {
            if let index {
                Text("\(index + 1) of \(records.count)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(muted)
            }
            if let note = record.userNote {
                Text("You liked “\(note)”")
                    .font(.serif(13.5))
                    .foregroundStyle(ink.opacity(0.85))
                    .lineLimit(1)
            } else if let note = record.classification?.note {
                Text(note)
                    .font(.serif(13.5))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text("← → to browse · esc to close")
                .font(.system(size: 11.5))
                .foregroundStyle(muted.opacity(0.8))
        }
        .padding(.horizontal, 24)
    }

    private func arrow(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }

    private var meta: String {
        var parts: [String] = []
        if let type = record.primaryType { parts.append(type) }
        if let app = record.source?.app { parts.append(app) }
        parts.append(record.createdAt.formatted(date: .abbreviated, time: .shortened))
        if let duration = record.durationSeconds { parts.append(VideoFrames.clock(duration, tenths: true)) }
        parts.append("\(record.pixelWidth) × \(record.pixelHeight)")
        return parts.joined(separator: " · ")
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.15)) { model.gallery.lightboxID = nil }
    }
}

/// The image at full resolution, starting from whatever smaller copy is already in memory.
private struct FullImage: View {
    let url: URL
    @State private var image: NSImage?

    init(url: URL) {
        self.url = url
        _image = State(initialValue: ThumbnailCache.shared.cached(url, maxSide: 4096)
            ?? ThumbnailCache.shared.cached(url, maxSide: 1400)
            ?? ThumbnailCache.shared.cached(url, maxSide: 900))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Color.white.opacity(0.04)
            }
        }
        .task(id: url) {
            if let full = await ThumbnailCache.shared.image(for: url, maxSide: 4096) { image = full }
        }
    }
}

/// A looping player with a scrubber, for looking at motion frame by frame.
struct PlayerWithControls: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var looper: AVPlayerLooper?
        var url: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        load(url, into: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if context.coordinator.url != url { load(url, into: view, coordinator: context.coordinator) }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player = nil
        coordinator.looper = nil
    }

    private func load(_ url: URL, into view: AVPlayerView, coordinator: Coordinator) {
        let player = AVQueuePlayer()
        player.isMuted = true
        coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        coordinator.url = url
        view.player = player
        player.play()
    }
}
