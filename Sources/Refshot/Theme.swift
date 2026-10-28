import SwiftUI

/// Claude's visual language: warm ivory surfaces, clay accent, serif headings.
nonisolated struct Theme: Sendable {
    var bg: Color
    var sidebar: Color
    var surface: Color
    var sunken: Color
    var border: Color
    var text: Color
    var text2: Color
    var text3: Color
    var accent: Color
    var accentPressed: Color
    var accentSoft: Color
    var accentText: Color
    var mark: Color
    var ok: Color
    var shadow: Color

    static let light = Theme(
        bg: Color(hex: 0xFAF9F5),
        sidebar: Color(hex: 0xF3F2EC),
        surface: Color(hex: 0xFFFFFF),
        sunken: Color(hex: 0xF0EEE6),
        border: Color(hex: 0xE4E2D9),
        text: Color(hex: 0x1F1E1D),
        text2: Color(hex: 0x6F6D66),
        text3: Color(hex: 0x9C9A92),
        accent: Color(hex: 0xC96442),
        accentPressed: Color(hex: 0xAE5336),
        accentSoft: Color(hex: 0xF6E5DC),
        accentText: Color(hex: 0xA34E2F),
        mark: Color(hex: 0xD97757),
        ok: Color(hex: 0x5E9C6B),
        shadow: Color.black.opacity(0.06)
    )

    static let dark = Theme(
        bg: Color(hex: 0x262624),
        sidebar: Color(hex: 0x1F1E1D),
        surface: Color(hex: 0x30302E),
        sunken: Color(hex: 0x1F1E1D),
        border: Color(hex: 0x41403C),
        text: Color(hex: 0xF5F4EE),
        text2: Color(hex: 0xA8A59C),
        text3: Color(hex: 0x77756E),
        accent: Color(hex: 0xD97757),
        accentPressed: Color(hex: 0xC2654A),
        accentSoft: Color(hex: 0x42312A),
        accentText: Color(hex: 0xEDA98F),
        mark: Color(hex: 0xD97757),
        ok: Color(hex: 0x7DB88A),
        shadow: Color.black.opacity(0.35)
    )
}

nonisolated extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// Parses "#RRGGBB"; falls back to grey for anything else.
    init(hexString: String) {
        let digits = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        self.init(hex: UInt32(digits, radix: 16) ?? 0x888888)
    }
}

extension NSColor {
    /// The clay accent, for AppKit-drawn surfaces like the capture overlay.
    static let clay = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)

    /// Ivory in light mode, warm charcoal in dark mode — matches `Theme.bg`.
    static let claudeBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x26 / 255, green: 0x26 / 255, blue: 0x24 / 255, alpha: 1)
            : NSColor(srgbRed: 0xFA / 255, green: 0xF9 / 255, blue: 0xF5 / 255, alpha: 1)
    }
}

extension Font {
    /// Apple's New York serif, standing in for Claude's heading serif.
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

// MARK: - Environment

private nonisolated struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.light
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

private nonisolated struct PreviewRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while `--render-previews` draws a view to PNG, where ScrollView renders blank.
    var isPreviewRendering: Bool {
        get { self[PreviewRenderingKey.self] }
        set { self[PreviewRenderingKey.self] = newValue }
    }
}

/// A ScrollView that becomes a plain, top-aligned stack when rendered to an image.
struct Scrollable<Content: View>: View {
    @Environment(\.isPreviewRendering) private var rendering
    var indicators = false
    @ViewBuilder let content: Content

    var body: some View {
        if rendering {
            VStack(spacing: 0) { content }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView { content }.scrollIndicators(indicators ? .automatic : .never)
        }
    }
}

private struct ClaudeThemed: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.environment(\.theme, scheme == .dark ? .dark : .light)
    }
}

extension View {
    /// Picks the light or dark Claude palette from the current color scheme.
    func claudeThemed() -> some View { modifier(ClaudeThemed()) }

    func card(_ theme: Theme, radius: CGFloat = 14) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .shadow(color: theme.shadow, radius: 8, y: 2)
    }
}

// MARK: - Controls

struct ClayButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? theme.accentPressed : theme.accent)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? theme.sunken : theme.surface)
            )
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// Plain text link in the accent color, like Claude's inline actions.
struct LinkButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    var muted = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(muted ? theme.text2 : theme.accentText)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// Square clay button with an up arrow — Claude's send button.
struct SendButton: View {
    @Environment(\.theme) private var theme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(theme.accent))
        }
        .buttonStyle(.plain)
        .help("Capture a region")
    }
}

struct ModeChip: View {
    @Environment(\.theme) private var theme
    let mode: CaptureMode
    let selected: Bool
    var keyHint: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: mode.symbol).font(.system(size: 10.5, weight: .medium))
                Text(mode.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let keyHint { KeyCap(keyHint, compact: true) }
            }
            .fixedSize()
            .foregroundStyle(selected ? theme.accentText : theme.text2)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? theme.accentSoft : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode.hint)
    }
}

struct KeyCap: View {
    @Environment(\.theme) private var theme
    let label: String
    var compact = false

    init(_ label: String, compact: Bool = false) {
        self.label = label
        self.compact = compact
    }

    var body: some View {
        Text(label)
            .font(.system(size: compact ? 9.5 : 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(theme.text3)
            .padding(.horizontal, compact ? 3 : 5)
            .frame(minWidth: compact ? 14 : 20, minHeight: compact ? 14 : 20)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.sunken))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }
}

struct TypeChip: View {
    @Environment(\.theme) private var theme
    let label: String

    init(_ label: String) { self.label = label }

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.text2)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.sunken))
    }
}

struct PaletteDots: View {
    @Environment(\.theme) private var theme
    let hexes: [String]
    var size: CGFloat = 9

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(hexes.prefix(5).enumerated()), id: \.offset) { _, hex in
                Circle()
                    .fill(Color(hexString: hex))
                    .frame(width: size, height: size)
                    .overlay(Circle().strokeBorder(theme.border, lineWidth: 0.5))
            }
        }
    }
}

struct StatusDot: View {
    @Environment(\.theme) private var theme
    let ok: Bool

    var body: some View {
        Circle().fill(ok ? theme.ok : theme.accent).frame(width: 7, height: 7)
    }
}
