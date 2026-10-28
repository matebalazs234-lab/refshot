import AppKit
import Carbon.HIToolbox

/// The capture shortcut, stored as a Carbon key code and modifier mask.
nonisolated struct Shortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), keyLabel: "S")

    var glyphs: [String] {
        var glyphs: [String] = []
        if modifiers & UInt32(controlKey) != 0 { glyphs.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { glyphs.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { glyphs.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { glyphs.append("⌘") }
        return glyphs + [keyLabel]
    }

    var display: String { glyphs.joined() }

    var hasCommandModifier: Bool { modifiers & UInt32(cmdKey | controlKey | optionKey) != 0 }

    /// Function keys and keys that type nothing can stand alone; letters, digits and Space need ⌘, ⌃ or ⌥.
    var isAllowed: Bool {
        hasCommandModifier || Self.functionKeys[keyCode] != nil || Self.silentKeys[keyCode] != nil || keyLabel.hasPrefix("Key ")
    }

    @MainActor
    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        let flags = event.modifierFlags
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        modifiers = mask

        if let name = Self.functionKeys[keyCode] ?? Self.namedKeys[keyCode] ?? Self.silentKeys[keyCode] {
            keyLabel = name
        } else if let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            keyLabel = characters
        } else {
            keyLabel = "Key \(keyCode)"
        }
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    private static let functionKeys: [UInt32: String] = {
        let codes = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        return Dictionary(uniqueKeysWithValues: codes.enumerated().map { (UInt32($1), "F\($0 + 1)") })
    }()

    /// Keys that type something or move the cursor, so they need a modifier.
    private static let namedKeys: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥", UInt32(kVK_Delete): "⌫",
        UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓", UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟",
    ]

    /// The Dictation (microphone) key on recent Apple keyboards, once Dictation no longer claims it.
    private static let silentKeys: [UInt32: String] = [176: "🎤"]
}

/// The mic key on Apple laptops sits where F5 is, but macOS treats it as Dictation, even with
/// Dictation off, so a hotkey on F5 never sees it. While F5 is the shortcut we remap the mic key
/// to a plain F5 with hidutil. The mapping lasts until logout; the login item puts it back.
nonisolated enum MicKey {
    typealias Mapping = (src: UInt64, dst: UInt64)

    static let dictation: UInt64 = 0xC_0000_00CF // consumer page, Voice Command
    static let f5: UInt64 = 0x7_0000_003E // keyboard page, F5

    static func sendsF5(_ on: Bool) {
        let current = parse(hidutil(["property", "--get", "UserKeyMapping"]))
        let ours = current.contains { $0.src == dictation && $0.dst == f5 }
        guard on != ours else { return }
        // Leave everyone else's mappings alone; only a mapping of the mic key itself makes way for ours.
        var mappings = current.filter { $0.src != dictation }
        if on { mappings.append((dictation, f5)) }
        let entries = mappings.map { "{\"HIDKeyboardModifierMappingSrc\":\($0.src),\"HIDKeyboardModifierMappingDst\":\($0.dst)}" }
        _ = hidutil(["property", "--set", "{\"UserKeyMapping\":[\(entries.joined(separator: ","))]}"])
    }

    /// Reads hidutil's `--get UserKeyMapping` output, a plist-style list of Src/Dst pairs, or "(null)".
    static func parse(_ output: String) -> [Mapping] {
        output.split(separator: "}").compactMap { block in
            guard let src = block.firstMatch(of: /HIDKeyboardModifierMappingSrc = (\d+);/).flatMap({ UInt64($0.1) }),
                  let dst = block.firstMatch(of: /HIDKeyboardModifierMappingDst = (\d+);/).flatMap({ UInt64($0.1) })
            else { return nil }
            return (src, dst)
        }
    }

    private static func hidutil(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// System-wide shortcut through Carbon, which needs no extra permission.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate let action: () -> Void

    /// Nil when macOS refuses the combination.
    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        let id = EventHotKeyID(signature: OSType(0x5246_5348), id: 1) // "RFSH"
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
    }
}

private nonisolated func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated { hotKey.action() }
    return noErr
}
