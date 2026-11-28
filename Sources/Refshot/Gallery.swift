import AppKit
import Carbon.HIToolbox
import SwiftUI

final class GalleryWindowController: NSObject, NSWindowDelegate {
    static let shared = GalleryWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let controller = NSHostingController(rootView: GalleryView().environment(model).claudeThemed())
            controller.sizingOptions = []
            let window = NSWindow(contentViewController: controller)
            window.title = "Refshot Library"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .claudeBackground
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 900, height: 580)
            window.setContentSize(NSSize(width: 1240, height: 800))
            window.center()
            window.setFrameAutosaveName("RefshotLibrary")
            window.delegate = self
            self.window = window
            installKeys(model: model)
        }
        // A real window deserves a Dock icon and ⌘-Tab while it's open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // Don't start with the cursor in the search box, or Space and the arrow keys would type there.
        let shown = window
        Task { @MainActor in
            await Task.yield()
            shown?.makeFirstResponder(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private var keyMonitor: Any?

    /// Space opens and closes the full-size view, arrows step through, Esc closes.
    /// Keys typed into a text field (the search box, a note) are left alone.
    private func installKeys(model: AppModel) {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = Int(event.keyCode)
            let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            let fromWindow = event.window
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window = self.window, fromWindow === window, window.isKeyWindow, plain
                else { return false }
                // Typing in the search box or a note keeps its keys, unless the full-size view covers it.
                if window.firstResponder is NSTextView && model.gallery.lightboxID == nil { return false }
                return Self.handleKey(keyCode, model: model)
            }
            return handled ? nil : event
        }
    }

    private static func handleKey(_ keyCode: Int, model: AppModel) -> Bool {
        let gallery = model.gallery
        let visible = gallery.apply(to: model.references)
        switch keyCode {
        case kVK_Space:
            if gallery.lightboxID != nil {
                withAnimation(.easeOut(duration: 0.15)) { gallery.lightboxID = nil }
            } else if let id = gallery.selectedID {
                withAnimation(.easeOut(duration: 0.15)) { gallery.openLightbox(id) }
            } else {
                return false
            }
        case kVK_Escape:
            if gallery.lightboxID != nil {
                withAnimation(.easeOut(duration: 0.15)) { gallery.lightboxID = nil }
            } else if gallery.selectedID != nil {
                withAnimation(.snappy(duration: 0.22)) { gallery.selectedID = nil }
            } else {
                return false
            }
        case kVK_LeftArrow, kVK_UpArrow:
            guard gallery.lightboxID != nil || gallery.selectedID != nil else { return false }
            gallery.step(-1, in: visible)
        case kVK_RightArrow, kVK_DownArrow:
            guard gallery.lightboxID != nil || gallery.selectedID != nil else { return false }
            gallery.step(1, in: visible)
        default:
            return false
        }
        return true
    }
}

/// The library as a browsable board: filters on the left, a masonry wall in the middle, details on the right.
struct GalleryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let gallery = model.gallery
        let records = gallery.apply(to: model.references)
        let selected = model.references.first { $0.id == gallery.selectedID }

        ZStack {
            HStack(spacing: 0) {
                GallerySidebar()
                    .frame(width: 236)
                    .background(theme.sidebar)
                Rectangle().fill(theme.border).frame(width: 1)
                GalleryMain(records: records)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let selected {
                    Rectangle().fill(theme.border).frame(width: 1)
                    GalleryInspector(record: selected)
                        .frame(width: 348)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            if let id = gallery.lightboxID, let record = model.references.first(where: { $0.id == id }) {
                Lightbox(record: record, records: records)
                    .transition(.opacity)
            }
        }
        .background(theme.bg)
        .frame(minWidth: 900, minHeight: 580)
    }
}

// MARK: - Sidebar

private struct GallerySidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var gallery = model.gallery
        let records = model.references
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let privateCount = records.filter(\.isPrivate).count

        Scrollable {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    ApertureView(size: 17, color: theme.mark)
                    Text("Library").font(.serif(21)).foregroundStyle(theme.text)
                }

                SearchField(text: $gallery.query)

                SidebarSection("Browse") {
                    SidebarRow(icon: "square.grid.2x2", label: "All references", count: records.count, selected: !gallery.hasFilters) {
                        gallery.clearFilters()
                    }
                    SidebarRow(icon: "clock", label: "This week", count: records.filter { $0.createdAt >= weekAgo }.count, selected: gallery.scope == .week) {
                        gallery.scope = gallery.scope == .week ? .all : .week
                    }
                    let videoCount = records.filter(\.isVideo).count
                    if videoCount > 0 {
                        SidebarRow(icon: "play.rectangle", label: "Videos", count: videoCount, selected: gallery.scope == .videos) {
                            gallery.scope = gallery.scope == .videos ? .all : .videos
                        }
                    }
                    if privateCount > 0 {
                        SidebarRow(icon: "lock", label: "Private", count: privateCount, selected: gallery.scope == .privateOnly) {
                            gallery.scope = gallery.scope == .privateOnly ? .all : .privateOnly
                        }
                    }
                }

                let types = typeCounts(records)
                if !types.isEmpty {
                    SidebarSection("Types") {
                        ForEach(types, id: \.name) { type in
                            SidebarRow(icon: ReferenceType.symbol(type.name), label: type.name, count: type.count, selected: gallery.type == type.name) {
                                gallery.type = gallery.type == type.name ? nil : type.name
                            }
                        }
                    }
                }

                SidebarSection("Colors") {
                    let present = Set(records.flatMap(\.families))
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
                        ForEach(ColorFamily.allCases) { family in
                            FamilyDot(family: family, selected: gallery.family == family, available: present.contains(family)) {
                                gallery.family = gallery.family == family ? nil : family
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }

                let styles = styleCounts(records)
                if !styles.isEmpty {
                    SidebarSection("Styles") {
                        FlowLayout(spacing: 5) {
                            ForEach(styles.prefix(18), id: \.name) { style in
                                FilterChip(label: style.name, selected: gallery.styles.contains(style.name)) {
                                    if gallery.styles.contains(style.name) { gallery.styles.remove(style.name) } else { gallery.styles.insert(style.name) }
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                }

                let sources = sourceCounts(records)
                if !sources.isEmpty {
                    SidebarSection("Captured from") {
                        ForEach(sources, id: \.name) { source in
                            SidebarRow(icon: "macwindow", label: source.name, count: source.count, selected: gallery.source == source.name) {
                                gallery.source = gallery.source == source.name ? nil : source.name
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 46)
            .padding(.bottom, 24)
        }
    }

    private struct Facet { let name: String; let count: Int }

    private func typeCounts(_ records: [RefRecord]) -> [Facet] {
        var counts: [String: Int] = [:]
        for record in records { for type in record.classification?.types ?? [] { counts[type, default: 0] += 1 } }
        return Classifier.types.compactMap { type in counts[type].map { Facet(name: type, count: $0) } }
    }

    private func styleCounts(_ records: [RefRecord]) -> [Facet] {
        var counts: [String: Int] = [:]
        for record in records { for style in record.classification?.style ?? [] { counts[style, default: 0] += 1 } }
        return counts.map { Facet(name: $0.key, count: $0.value) }.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    private func sourceCounts(_ records: [RefRecord]) -> [Facet] {
        var counts: [String: Int] = [:]
        for record in records { if let app = record.source?.app { counts[app, default: 0] += 1 } }
        return counts.map { Facet(name: $0.key, count: $0.value) }.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }
}

private struct SidebarSection<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.text3)
                .padding(.horizontal, 9)
                .padding(.bottom, 4)
            content
        }
    }
}

private struct SidebarRow: View {
    @Environment(\.theme) private var theme
    let icon: String
    let label: String
    let count: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundStyle(selected ? theme.accentText : theme.text2)
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? theme.accentText : theme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(selected ? theme.accentText : theme.text3)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? theme.accentSoft : hovering ? theme.text.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct FamilyDot: View {
    @Environment(\.theme) private var theme
    let family: ColorFamily
    let selected: Bool
    let available: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(family.swatch)
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(theme.border, lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? theme.accent : Color.clear, lineWidth: 2))
                .opacity(available || selected ? 1 : 0.28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!available && !selected)
        .help(family.label)
    }
}

struct FilterChip: View {
    @Environment(\.theme) private var theme
    let label: String
    let selected: Bool
    var removable = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label).lineLimit(1)
                if removable { Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)) }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(selected ? theme.accentText : theme.text2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? theme.accentSoft : theme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SearchField: View {
    @Environment(\.theme) private var theme
    @Binding var text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.text3)
            TextField("Search references", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(theme.text)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(theme.text3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }
}

// MARK: - Main wall

private struct GalleryMain: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let records: [RefRecord]

    var body: some View {
        let gallery = model.gallery
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 38)
                .padding(.bottom, 18)

            if model.references.isEmpty {
                EmptyState(
                    title: "Nothing here yet",
                    message: "Press ⌃⌥S and drag over anything you'd like to keep. It lands here, filed by type, style and color."
                )
            } else if records.isEmpty {
                EmptyState(title: "No references match", message: "Try fewer filters or another word.") {
                    Button("Clear filters") { gallery.clearFilters() }.buttonStyle(ClayButtonStyle())
                }
            } else {
                GeometryReader { geometry in
                    Scrollable(indicators: true) {
                        MasonryWall(records: records, width: max(geometry.size.width - 56, 200))
                            .padding(.horizontal, 28)
                            .padding(.bottom, 32)
                    }
                }
            }
        }
    }

    private var header: some View {
        let gallery = model.gallery
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading).font(.serif(28)).foregroundStyle(theme.text).lineLimit(1)
                    Text("\(records.count) reference\(records.count == 1 ? "" : "s")")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.text2)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        gallery.sort = gallery.sort == .newest ? .oldest : .newest
                    } label: {
                        Label(gallery.sort == .newest ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
                    }
                    .buttonStyle(QuietButtonStyle())

                    HStack(spacing: 0) {
                        densityButton(.comfortable, symbol: "square.grid.2x2")
                        densityButton(.compact, symbol: "square.grid.3x3")
                    }
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                    Button { model.openLibrary() } label: {
                        Label("Finder", systemImage: "folder")
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("Show the References folder in Finder")
                }
            }

            if gallery.hasFilters {
                FlowLayout(spacing: 6) {
                    ForEach(activeFilters, id: \.label) { filter in
                        FilterChip(label: filter.label, selected: true, removable: true, action: filter.remove)
                    }
                    Button("Clear all") { gallery.clearFilters() }
                        .buttonStyle(LinkButtonStyle())
                        .padding(.leading, 4)
                        .padding(.top, 3)
                }
            }
        }
    }

    private func densityButton(_ density: GalleryModel.Density, symbol: String) -> some View {
        let gallery = model.gallery
        let selected = gallery.density == density
        return Button { gallery.density = density } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? theme.accentText : theme.text2)
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? theme.accentSoft : Color.clear).padding(2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(density == .compact ? "Smaller cards" : "Larger cards")
    }

    private var heading: String {
        let gallery = model.gallery
        if let type = gallery.type { return type }
        if let family = gallery.family { return "\(family.label) tones" }
        if let style = gallery.styles.sorted().first { return style.prefix(1).uppercased() + style.dropFirst() }
        if let source = gallery.source { return "From \(source)" }
        switch gallery.scope {
        case .week: return "This week"
        case .privateOnly: return "Private"
        case .videos: return "Videos"
        case .all: break
        }
        if !gallery.query.isEmpty { return "“\(gallery.query)”" }
        return "All references"
    }

    private struct ActiveFilter { let label: String; let remove: () -> Void }

    private var activeFilters: [ActiveFilter] {
        let gallery = model.gallery
        var filters: [ActiveFilter] = []
        if !gallery.query.isEmpty { filters.append(ActiveFilter(label: "“\(gallery.query)”") { gallery.query = "" }) }
        if gallery.scope == .week { filters.append(ActiveFilter(label: "This week") { gallery.scope = .all }) }
        if gallery.scope == .privateOnly { filters.append(ActiveFilter(label: "Private") { gallery.scope = .all }) }
        if gallery.scope == .videos { filters.append(ActiveFilter(label: "Videos") { gallery.scope = .all }) }
        if let type = gallery.type { filters.append(ActiveFilter(label: type) { gallery.type = nil }) }
        if let family = gallery.family { filters.append(ActiveFilter(label: family.label) { gallery.family = nil }) }
        for style in gallery.styles.sorted() { filters.append(ActiveFilter(label: style) { gallery.styles.remove(style) }) }
        if let source = gallery.source { filters.append(ActiveFilter(label: source) { gallery.source = nil }) }
        return filters
    }
}

private struct EmptyState<Actions: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    init(title: String, message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 12) {
            ApertureView(size: 34, color: theme.mark)
            Text(title).font(.serif(22)).foregroundStyle(theme.text)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(theme.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            actions.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }
}

/// Columns of cards that keep each screenshot's shape, filled shortest-column-first.
private struct MasonryWall: View {
    @Environment(AppModel.self) private var model
    let records: [RefRecord]
    let width: CGFloat

    private let spacing: CGFloat = 18

    var body: some View {
        let minimum: CGFloat = model.gallery.density == .compact ? 180 : 260
        let count = max(1, Int((width + spacing) / (minimum + spacing)))
        let columnWidth = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        let columns = distribute(into: count, columnWidth: columnWidth)

        HStack(alignment: .top, spacing: spacing) {
            ForEach(columns.indices, id: \.self) { index in
                LazyVStack(spacing: 22) {
                    ForEach(columns[index], id: \.id) { record in
                        GalleryCard(record: record, width: columnWidth)
                    }
                }
                .frame(width: columnWidth)
            }
        }
    }

    private func distribute(into count: Int, columnWidth: CGFloat) -> [[RefRecord]] {
        var columns = Array(repeating: [RefRecord](), count: count)
        var heights = Array(repeating: CGFloat(0), count: count)
        for record in records {
            let index = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[index].append(record)
            heights[index] += GalleryCard.imageHeight(for: record, width: columnWidth) + 52
        }
        return columns
    }
}

private struct GalleryCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let record: RefRecord
    let width: CGFloat
    @State private var hovering = false

    /// Very tall screenshots are cropped from the top so one capture doesn't swallow a column.
    static func imageHeight(for record: RefRecord, width: CGFloat) -> CGFloat {
        width / min(max(record.aspect, 0.62), 3)
    }

    var body: some View {
        let selected = model.gallery.selectedID == record.id
        let library = Library(root: model.libraryRoot)
        let url = library.url(of: record)
        let video = library.videoURL(of: record)

        VStack(alignment: .leading, spacing: 9) {
            // Recordings show their middle frame, and play silently while the pointer is over them.
            ThumbnailView(url: video ?? url, maxSide: 900, placeholder: record.palette.first?.hex)
                .frame(width: width, height: Self.imageHeight(for: record, width: width))
                .overlay {
                    if hovering, let video { LoopingVideoView(url: video) }
                }
                .overlay(alignment: .bottomLeading) {
                    if let duration = record.durationSeconds, record.isVideo {
                        VideoBadge(duration: duration).padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? theme.accent : theme.border, lineWidth: selected ? 2 : 1)
                )
                .overlay(alignment: .topTrailing) {
                    if record.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(theme.text2)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(theme.bg))
                            .overlay(Circle().strokeBorder(theme.border, lineWidth: 1))
                            .padding(8)
                    }
                }
                .shadow(color: hovering ? Color.black.opacity(0.12) : .clear, radius: 12, y: 5)
                .scaleEffect(hovering ? 1.012 : 1)

            VStack(alignment: .leading, spacing: 6) {
                Text(record.displayTitle)
                    .font(.serif(14, .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let type = record.primaryType {
                        TypeChip(type)
                    } else if model.reclassifying.contains(record.id) {
                        ApertureView(size: 11, color: theme.mark, spinning: true)
                        Text("Classifying…").font(.system(size: 11)).foregroundStyle(theme.text3)
                    } else if !record.isPrivate {
                        Label("Not classified", systemImage: "exclamationmark.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.text3)
                    }
                    Spacer(minLength: 4)
                    PaletteDots(hexes: record.palette.map(\.hex), size: 8)
                }
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { self.hovering = hovering } }
        // One click selects (details on the right); a double-click shows it full size.
        .onTapGesture {
            NSApp.keyWindow?.makeFirstResponder(nil) // leave the search box, so Space and arrows reach the library
            withAnimation(.snappy(duration: 0.22)) { model.gallery.selectedID = record.id }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            withAnimation(.easeOut(duration: 0.15)) { model.gallery.openLightbox(record.id) }
        })
        .contextMenu {
            Button("View Full Size") { model.gallery.openLightbox(record.id) }
            Button("Send to Claude") { model.sendToClaude(record) }
            Button(video == nil ? "Copy Image" : "Copy Video") { model.copy(record) }
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Move to Trash", role: .destructive) { model.moveToTrash(record) }
        }
    }
}

struct ThumbnailView: View {
    @Environment(\.theme) private var theme
    let url: URL
    let maxSide: Int
    var placeholder: String?
    @State private var image: NSImage?

    init(url: URL, maxSide: Int, placeholder: String? = nil) {
        self.url = url
        self.maxSide = maxSide
        self.placeholder = placeholder
        _image = State(initialValue: ThumbnailCache.shared.cached(url, maxSide: maxSide))
    }

    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    (placeholder.map { Color(hexString: $0) } ?? theme.sunken).opacity(0.55)
                }
            }
            .clipped()
            .task(id: url) {
                if image == nil || ThumbnailCache.shared.cached(url, maxSide: maxSide) == nil {
                    image = await ThumbnailCache.shared.image(for: url, maxSide: maxSide)
                }
            }
    }
}

// MARK: - Inspector

private struct GalleryInspector: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let record: RefRecord
    @State private var copiedHex: String?
    @State private var editingNote = false
    @State private var noteDraft = ""

    var body: some View {
        let url = Library(root: model.libraryRoot).url(of: record)
        let gallery = model.gallery
        let previewWidth: CGFloat = 308

        Scrollable {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.snappy(duration: 0.22)) { gallery.selectedID = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.text2)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(theme.text.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
                .padding(.bottom, -10)

                let video = Library(root: model.libraryRoot).videoURL(of: record)
                Group {
                    if let video {
                        LoopingVideoView(url: video, fill: false)
                            .background(Color.black)
                    } else {
                        ThumbnailView(url: url, maxSide: 1400, placeholder: record.palette.first?.hex)
                    }
                }
                .frame(width: previewWidth, height: previewWidth / min(max(record.aspect, 0.75), 3))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                .overlay(alignment: .bottomLeading) {
                    if let duration = record.durationSeconds, video != nil { VideoBadge(duration: duration).padding(8) }
                }
                .overlay(alignment: .topTrailing) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { gallery.openLightbox(record.id) }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help("View full size (Space)")
                }
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.15)) { gallery.openLightbox(record.id) }
                }
                .help("Double-click to view full size")

                if video != nil {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("Show the frames Claude saw", systemImage: "square.grid.3x2")
                    }
                    .buttonStyle(LinkButtonStyle(muted: true))
                    .padding(.top, -12)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(record.displayTitle).font(.serif(22)).foregroundStyle(theme.text)
                    Text(meta).font(.system(size: 12)).foregroundStyle(theme.text2)
                }

                noteSection

                if let note = record.classification?.note, !note.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1).fill(theme.mark).frame(width: 2)
                        Text(note)
                            .font(.serif(14))
                            .foregroundStyle(theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 6) {
                    Button { model.sendToClaude(record) } label: {
                        Label("Send to Claude", systemImage: "arrow.up")
                    }
                    .buttonStyle(ClayButtonStyle())
                    Button { model.copy(record) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(QuietButtonStyle())
                        .help(video == nil ? "Copy image" : "Copy video")
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                        .buttonStyle(QuietButtonStyle())
                        .help("Show in Finder")
                    Button { model.moveToTrash(record) } label: { Image(systemName: "trash") }
                        .buttonStyle(QuietButtonStyle())
                        .help("Move to Trash (you can undo it)")
                }

                if !record.isPrivate && record.classification == nil {
                    unclassifiedCallout
                }

                if record.isPrivate {
                    Label("Private. Kept on this Mac and never sent to AI.", systemImage: "lock")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.text2)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.sunken))
                }

                if let types = record.classification?.types, !types.isEmpty {
                    InspectorSection("Types") {
                        FlowLayout(spacing: 5) {
                            ForEach(types, id: \.self) { type in
                                FilterChip(label: type, selected: gallery.type == type) {
                                    gallery.type = gallery.type == type ? nil : type
                                }
                            }
                        }
                    }
                }

                if let styles = record.classification?.style, !styles.isEmpty {
                    InspectorSection("Style") {
                        FlowLayout(spacing: 5) {
                            ForEach(styles, id: \.self) { style in
                                FilterChip(label: style, selected: gallery.styles.contains(style)) {
                                    if gallery.styles.contains(style) { gallery.styles.remove(style) } else { gallery.styles.insert(style) }
                                }
                            }
                        }
                    }
                }

                if let mood = record.classification?.mood, !mood.isEmpty {
                    InspectorSection("Mood") {
                        Text(mood.prefix(1).uppercased() + mood.dropFirst())
                            .font(.system(size: 13))
                            .foregroundStyle(theme.text)
                    }
                }

                if !record.palette.isEmpty {
                    InspectorSection("Colors") {
                        VStack(spacing: 6) {
                            ForEach(Array(record.palette.enumerated()), id: \.offset) { _, swatch in
                                swatchRow(swatch)
                            }
                        }
                        Text("Click a color to copy its hex.").font(.system(size: 11)).foregroundStyle(theme.text3)
                    }
                }

                InspectorSection("Details") {
                    VStack(alignment: .leading, spacing: 7) {
                        if let subject = record.classification?.subject, !subject.isEmpty { detail("What", subject) }
                        if let source = record.source?.app {
                            detail("From", [source, record.source?.windowTitle].compactMap { $0 }.joined(separator: " · "))
                        }
                        detail("Captured", record.createdAt.formatted(date: .abbreviated, time: .shortened))
                        if let duration = record.durationSeconds { detail("Length", VideoFrames.clock(duration, tenths: true)) }
                        detail("Size", "\(record.pixelWidth) × \(record.pixelHeight) px")
                        detail("File", url.lastPathComponent)
                    }
                }

                if let tags = record.classification?.tags, !tags.isEmpty {
                    InspectorSection("Tags") {
                        FlowLayout(spacing: 5) {
                            ForEach(tags, id: \.self) { tag in
                                FilterChip(label: tag, selected: false) { gallery.query = tag }
                            }
                        }
                    }
                }

                if !record.isPrivate && record.classification != nil {
                    Button(model.reclassifying.contains(record.id) ? "Classifying…" : "Classify again") {
                        model.classifyAgain(record)
                    }
                    .buttonStyle(LinkButtonStyle(muted: true))
                    .disabled(model.reclassifying.contains(record.id))
                    .help("Ask Claude to describe this reference again")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 34)
            .padding(.bottom, 28)
        }
        .background(theme.bg)
        .onChange(of: record.id) { editingNote = false }
    }

    /// What you said you liked when you took it. Editable; saving re-classifies around it.
    private var noteSection: some View {
        InspectorSection("You liked") {
            if editingNote {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("What's worth keeping from this one?", text: $noteDraft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.text)
                        .lineLimit(1...4)
                        .onSubmit(saveNote)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.accent.opacity(0.45), lineWidth: 1))
                    HStack(spacing: 6) {
                        Button(record.isPrivate || !model.hasAPIKey ? "Save" : "Save and reclassify", action: saveNote)
                            .buttonStyle(ClayButtonStyle())
                        Button("Cancel") { editingNote = false }
                            .buttonStyle(QuietButtonStyle())
                    }
                }
            } else if let note = record.userNote {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("“\(note)”")
                        .font(.serif(14))
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Edit") {
                        noteDraft = note
                        editingNote = true
                    }
                    .buttonStyle(LinkButtonStyle())
                }
            } else {
                Button("Add what you like about it") {
                    noteDraft = ""
                    editingNote = true
                }
                .buttonStyle(LinkButtonStyle())
            }
        }
    }

    private func saveNote() {
        model.updateNote(record, to: noteDraft)
        editingNote = false
    }

    private var unclassifiedCallout: some View {
        let working = model.reclassifying.contains(record.id)
        return VStack(alignment: .leading, spacing: 8) {
            Label("Not classified", systemImage: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.accentText)
            Text(record.classificationError ?? "Refshot didn't record why. This shot was saved before it started keeping a reason.")
                .font(.system(size: 12))
                .foregroundStyle(theme.text2)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.classifyAgain(record) } label: {
                HStack(spacing: 6) {
                    if working { ApertureView(size: 12, color: .white, spinning: true) }
                    Text(working ? "Classifying…" : "Classify again")
                }
            }
            .buttonStyle(ClayButtonStyle())
            .disabled(working)
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.accentSoft.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.accent.opacity(0.25), lineWidth: 1))
    }

    private var meta: String {
        [record.primaryType, record.source?.app, record.createdAt.formatted(date: .abbreviated, time: .omitted)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func swatchRow(_ swatch: Swatch) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(swatch.hex, forType: .string)
            copiedHex = swatch.hex
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                if copiedHex == swatch.hex { copiedHex = nil }
            }
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(hexString: swatch.hex))
                    .frame(width: 26, height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                Text(swatch.hex).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(theme.text)
                Text(ColorFamily.of(hex: swatch.hex).label).font(.system(size: 11.5)).foregroundStyle(theme.text3)
                Spacer()
                Text(copiedHex == swatch.hex ? "Copied" : "\(Int((swatch.share * 100).rounded()))%")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(copiedHex == swatch.hex ? theme.accentText : theme.text2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(theme.text3).frame(width: 62, alignment: .leading)
            Text(value).font(.system(size: 12.5)).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct InspectorSection<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(theme.text3)
            content
        }
    }
}

/// "▶ 0:12" over a recording's thumbnail.
struct VideoBadge: View {
    let duration: Double

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
            Text(VideoFrames.clock(duration)).font(.system(size: 10.5, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }
}

// MARK: - Flow layout

/// Wraps children onto new lines, like words in a paragraph.
nonisolated struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > bounds.width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Hands back the NSWindow a SwiftUI view lives in.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
