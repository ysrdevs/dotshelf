import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What a shortcut field does with the keys it is given while it records. A plain value, so it can be handed
/// made-up key presses and checked.
struct ShortcutRecorderState: Equatable {
    /// Why the last press was not taken.
    enum Hint: Equatable {
        case none
        /// A key on its own cannot be a shortcut that works in every app.
        case needsModifier
        /// The other shortcut of the app already has these keys.
        case taken
    }

    enum Outcome: Equatable {
        /// Nothing came of the press; the field goes on recording, or was not recording at all.
        case nothing
        case cancelled
        case cleared
        case recorded(KeyCombo)
    }

    private(set) var recording = false
    private(set) var hint = Hint.none
    /// The modifier keys held right now, shown while the user is still reaching for the key.
    private(set) var held: NSEvent.ModifierFlags = []

    mutating func begin() {
        recording = true
        hint = .none
        held = []
    }

    mutating func cancel() {
        recording = false
        hint = .none
        held = []
    }

    mutating func hold(_ flags: NSEvent.ModifierFlags) {
        guard recording else { return }
        held = flags.intersection([.command, .option, .control, .shift])
    }

    /// Takes a key press. `taken` is the app's other shortcut, which this one may not repeat.
    mutating func press(_ event: NSEvent, taken: KeyCombo? = nil) -> Outcome {
        guard recording else { return .nothing }
        let bare = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        if bare, Int(event.keyCode) == kVK_Escape {
            cancel()
            return .cancelled
        }
        if bare, [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)) {
            cancel()
            return .cleared
        }
        guard let combo = KeyCombo(event: event) else {
            hint = .needsModifier
            return .nothing
        }
        if let taken, taken.keyCode == combo.keyCode, taken.modifiers == combo.modifiers {
            hint = .taken
            return .nothing
        }
        cancel()
        return .recorded(combo)
    }

    /// Debug: DOTSHELF_RECORDER=on shows the fields as they look while recording, and =refused as they look
    /// after a bare key, for a picture. Nothing is recorded by it.
    static var first: ShortcutRecorderState {
        var state = ShortcutRecorderState()
        switch App.environment["DOTSHELF_RECORDER"] {
        case "on": state.begin()
        case "refused":
            state.begin()
            state.hint = .needsModifier
        default: break
        }
        return state
    }

    /// What the field says.
    func words(for combo: KeyCombo?) -> String {
        guard recording else { return combo?.display ?? "Record Shortcut" }
        switch hint {
        case .needsModifier: return "Add ⌘, ⌃ or ⌥"
        case .taken: return "Already in use"
        case .none: break
        }
        guard !held.isEmpty else { return "Type shortcut" }
        return KeyCombo(keyCode: 0, modifiers: held, label: "").display + "…"
    }
}

/// The app's two shortcuts while one of them is being typed.
@MainActor
enum ShortcutRecording {
    /// Lets go of the shortcuts, so that typing one of them into a field does not set it off instead.
    static func suspend() {
        HotKeys.shared.set(1, nil) {}
        HotKeys.shared.set(2, nil) {}
    }

    static func resume() {
        AppDelegate.shared?.registerHotKeys()
    }
}

/// The view that has the keyboard while a shortcut is typed. It draws nothing: the field in front of it does.
final class KeyCatcherView: NSView {
    var onPress: ((NSEvent) -> Void)?
    var onFlags: ((NSEvent.ModifierFlags) -> Void)?
    /// The keyboard went elsewhere: a click outside, another window, the field taken away.
    var onLost: (() -> Void)?
    private var monitor: Any?

    var recording = false {
        didSet {
            guard recording != oldValue else { return }
            if recording { start() } else { stop() }
        }
    }

    override var acceptsFirstResponder: Bool { true }

    private func start() {
        window?.makeFirstResponder(self)
        // A click anywhere but on the field ends the recording, as it would leave a text field. The click
        // itself goes on to whatever it was meant for.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, self.recording {
                let inside = event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                if !inside { self.onLost?() }
            }
            return event
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func keyDown(with event: NSEvent) {
        if recording { onPress?(event) } else { super.keyDown(with: event) }
    }

    /// Keys with Command come this way first, before the menus see them: ⌘Q typed into the field is a
    /// shortcut to record, not a reason to quit.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        onPress?(event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        if recording { onFlags?(event.modifierFlags) } else { super.flagsChanged(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        if recording { onLost?() }
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, recording { onLost?() }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

private struct KeyCatcher: NSViewRepresentable {
    var recording: Bool
    var press: (NSEvent) -> Void
    var flags: (NSEvent.ModifierFlags) -> Void
    var lost: () -> Void

    func makeNSView(context: Context) -> KeyCatcherView {
        KeyCatcherView()
    }

    func updateNSView(_ view: KeyCatcherView, context: Context) {
        view.onPress = press
        view.onFlags = flags
        view.onLost = lost
        view.recording = recording
    }
}

/// A field that records a global shortcut: click, press the keys, and it shows them. Escape leaves it as it
/// was; Delete or the small cross clears it.
struct ShortcutRecorder: View {
    let name: String
    let keyPath: ReferenceWritableKeyPath<Preferences, String>
    /// The app's other shortcut, which may not get the same keys.
    let other: ReferenceWritableKeyPath<Preferences, String>

    @State private var state = ShortcutRecorderState.first

    var body: some View {
        let combo = KeyCombo(stored: Preferences.shared[keyPath: keyPath])
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button {
            if state.recording { end { $0.cancel() } } else { begin() }
        } label: {
            Text(state.words(for: combo))
                .font(.system(size: 13, weight: combo != nil && !state.recording ? .medium : .regular))
                .foregroundStyle(state.recording && state.hint != .none ? AnyShapeStyle(.red) : combo == nil || state.recording ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .frame(width: 138, height: 24)
                .background(shape.fill(.quaternary.opacity(state.recording ? 0.4 : 0.7)))
                .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 2).opacity(state.recording ? 1 : 0))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(KeyCatcher(recording: state.recording, press: press, flags: { state.hold($0) }, lost: { if state.recording { end { $0.cancel() } } }))
        .overlay(alignment: .trailing) {
            if combo != nil, !state.recording {
                Button {
                    Choices.set(keyPath, to: "")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
                .accessibilityLabel("Clear \(name) shortcut")
            }
        }
        .help(state.recording ? "Press the keys, or Escape to leave it as it was" : "Click to record a shortcut")
        .accessibilityLabel("\(name) shortcut")
        .accessibilityValue(combo?.display ?? "None")
    }

    private func begin() {
        ShortcutRecording.suspend()
        state.begin()
    }

    /// Ends the recording by `change`, and gives the app its shortcuts back.
    private func end(_ change: (inout ShortcutRecorderState) -> Void) {
        change(&state)
        ShortcutRecording.resume()
    }

    private func press(_ event: NSEvent) {
        switch state.press(event, taken: KeyCombo(stored: Preferences.shared[keyPath: other])) {
        case .nothing:
            break
        case .cancelled:
            ShortcutRecording.resume()
        case .cleared:
            Choices.set(keyPath, to: "")
            ShortcutRecording.resume()
        case .recorded(let combo):
            Choices.set(keyPath, to: combo.stored)
            // Also when the keys are the ones it had: the shortcuts were let go of for the recording.
            ShortcutRecording.resume()
        }
    }
}
