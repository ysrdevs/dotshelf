import AppKit
import Carbon.HIToolbox

/// A key with its modifiers, as a global shortcut.
struct KeyCombo: Equatable {
    var keyCode: UInt32
    var modifiers: NSEvent.ModifierFlags
    /// What the key is called, taken from the keyboard when the shortcut was typed.
    var label: String

    static let usualNewShelf = KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: [.control, .option], label: "S")
    static let usualClipboard = KeyCombo(keyCode: UInt32(kVK_ANSI_V), modifiers: [.control, .option], label: "V")

    /// As kept in settings: "keyCode:modifiers:label".
    var stored: String { "\(keyCode):\(modifiers.intersection(.deviceIndependentFlagsMask).rawValue):\(label)" }

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
        self.label = label
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let code = UInt32(parts[0]), let flags = UInt(parts[1]) else { return nil }
        self.init(keyCode: code, modifiers: NSEvent.ModifierFlags(rawValue: flags), label: parts[2])
    }

    /// From a key press, if it is fit to be a shortcut: it needs Command, Control or Option.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: flags, label: Self.name(of: event))
    }

    private static func name(of event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: break
        }
        let names: [Int: String] = [kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        if let name = names[Int(event.keyCode)] { return name }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }

    var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + label
    }

    var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        return flags
    }
}

/// Shortcuts that work in any app. macOS hands these out without asking the user for anything.
@MainActor
final class HotKeys {
    static let shared = HotKeys()

    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    /// Debug: DOTSHELF_HOTKEYS=off registers none, so a test run never takes a shortcut from the real app.
    static let disabled = App.environment["DOTSHELF_HOTKEYS"] == "off"

    /// Sets the shortcut with this number, replacing the one it had. Nil takes it away. False if macOS
    /// refused, which it does when something else already has the keys.
    @discardableResult
    func set(_ id: UInt32, _ combo: KeyCombo?, handler: @escaping () -> Void) -> Bool {
        if let old = references.removeValue(forKey: id) { UnregisterEventHotKey(old) }
        handlers[id] = nil
        guard let combo, !Self.disabled else { return true }
        install()
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x44534846), id: id)
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references[id] = reference
        handlers[id] = handler
        return true
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let number = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.shared.handlers[number]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
