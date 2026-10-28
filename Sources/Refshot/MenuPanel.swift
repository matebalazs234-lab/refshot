import SwiftUI

/// The menu-bar panel, laid out like Claude's home screen: greeting, composer, recent items.
struct MenuPanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Text("What caught your eye?")
                .font(.serif(23))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 14)
            composer
            Text("\(model.shortcut.display) from anywhere · \(model.mode.hint)")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.text3)
                .padding(.horizontal, 20)
                .padding(.top, 8)
            recents
            footer
        }
        .frame(width: 396)
        .background(theme.bg)
        .background(WindowReader { model.menuWindow = $0 })
    }

    private var header: some View {
        HStack(spacing: 8) {
            ApertureView(size: 16, color: theme.mark)
            Text("Refshot")
                .font(.serif(15, .semibold))
                .foregroundStyle(theme.text)
            Spacer()
            Button { model.openSettings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.text2)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { model.startCapture(fromMenu: true) } label: {
                HStack {
                    Text("Drag over anything on screen…")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.text3)
                    Spacer()
                }
                .padding(.top, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 5) {
                ForEach(CaptureMode.allCases) { mode in
                    ModeChip(mode: mode, selected: model.mode == mode) { model.mode = mode }
                }
                Spacer(minLength: 6)
                SendButton { model.startCapture(fromMenu: true) }
            }
        }
        .padding(12)
        .card(theme, radius: 16)
        .padding(.horizontal, 14)
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.text2)
                Spacer()
                Button("Open library") { model.openGallery() }
                    .buttonStyle(LinkButtonStyle())
            }
            if model.recents.isEmpty {
                Text("Your references will show up here, filed by type, style and color.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
                    ForEach(model.recents.prefix(6)) { item in
                        RecentTile(item: item)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(theme.border).frame(height: 1)
            HStack(spacing: 7) {
                StatusDot(ok: model.hasAPIKey)
                if model.hasAPIKey {
                    Text("Haiku 5.5 classifies new shots")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.text2)
                } else {
                    Button("Add an API key to classify") { model.openSettings() }
                        .buttonStyle(LinkButtonStyle())
                }
                Spacer()
                Button("Quit") { model.quit() }
                    .buttonStyle(LinkButtonStyle(muted: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

private struct RecentTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: RecentItem

    var body: some View {
        Button { model.open(item) } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    // The grid sets the tile's size; the image only fills it. Sizing from the image
                    // let wide screenshots push the tile into its neighbours.
                    Color.clear
                        .frame(height: 70)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            if let thumbnail = item.thumbnail {
                                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                theme.sunken
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if item.isVideo {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 7, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 16, height: 16)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                                    .padding(5)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                    if item.isWorking {
                        badge { ApertureView(size: 10, color: theme.mark, spinning: true) }
                    } else if item.isPrivate {
                        badge { Image(systemName: "lock.fill").font(.system(size: 8, weight: .semibold)).foregroundStyle(theme.text2) }
                    }
                }
                HStack(spacing: 5) {
                    PaletteDots(hexes: Array(item.palette.prefix(3)), size: 7)
                    Text(item.types.first ?? (item.isWorking ? "Filing…" : item.isPrivate ? "Private" : "Unsorted"))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.text2)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title ?? item.fileURL.lastPathComponent)
        .contextMenu {
            Button("Send to Claude") { model.sendToClaude(item) }
            Button("Open in Library") { model.open(item) }
            Button("Show in Finder") { model.reveal(item) }
            Divider()
            Button("Move to Trash", role: .destructive) { model.moveToTrash(id: item.id) }
        }
    }

    private func badge(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(width: 18, height: 18)
            .background(Circle().fill(theme.bg))
            .overlay(Circle().strokeBorder(theme.border, lineWidth: 1))
            .padding(5)
    }
}
