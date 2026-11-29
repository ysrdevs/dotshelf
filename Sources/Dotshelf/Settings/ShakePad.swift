import AppKit
import SwiftUI

/// The pad in Settings for trying a shake: drag about in it and it says "SHAKE!" each time the movement would
/// have asked for a shelf, with the sensitivity as the slider has it at that moment.
///
/// It feeds the same `ShakeDetector` the real watcher does, in the same points, so what works here works in a
/// drag. Nothing is watched outside the pad.
final class ShakePadView: NSView {
    static let restingWords = "DRAG HERE"
    static let shakeWords = "SHAKE!"

    private let sign = DotSign()
    private var detector = ShakeDetector()
    private var dragging = false
    private var token = 0
    private var observer: NSObjectProtocol?
    /// How many shakes the pad has seen since it was made.
    private(set) var shakes = 0

    /// Switched off, the pad is a bare field of dots that follows nothing.
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if dragging { end() }
            token += 1
            sign.set(isEnabled ? Self.restingWords : "", lit: false)
        }
    }

    /// Debug: DOTSHELF_PAD=shake shows the pad as it looks at the moment of a shake, for a picture.
    private static let showsShake = App.environment["DOTSHELF_PAD"] == "shake"

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(sign)
        sign.set(Self.showsShake ? Self.shakeWords : Self.restingWords, lit: Self.showsShake)
        toolTip = "Hold the mouse button and shake the pointer, as you would while dragging a file"
        setAccessibilityRole(.group)
        setAccessibilityLabel("Shake test pad")
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sign.redraw() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        sign.frame = bounds
    }

    var displayedWords: String { sign.text }

    // MARK: The pointer

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        begin(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, dragging else { return }
        move(to: convert(event.locationInWindow, from: nil), at: event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        end()
    }

    /// The button went down at this point of the pad.
    func begin(at point: CGPoint) {
        dragging = true
        detector.reset()
        token += 1
        sign.set("")
        sign.light(at: point)
    }

    /// The pointer moved with the button down. True when that completed a shake.
    @discardableResult
    func move(to point: CGPoint, at time: TimeInterval) -> Bool {
        guard dragging else { return false }
        sign.light(at: point)
        // The slider may have moved since the last movement: its value now is the one that counts.
        detector.sensitivity = Preferences.shared.shakeSensitivity
        guard detector.feed(x: point.x, y: point.y, at: time) else { return false }
        shakes += 1
        sign.set(Self.shakeWords, lit: true)
        sign.burst(from: point)
        if Preferences.shared.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
        }
        token += 1
        let token = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, self.token == token else { return }
            self.sign.set(self.dragging ? "" : Self.restingWords, lit: false)
        }
        return true
    }

    /// The button came up.
    func end() {
        guard dragging else { return }
        dragging = false
        sign.light(at: nil)
        // Words from a shake a moment ago stay their time; otherwise the pad says what to do again.
        if sign.text.isEmpty { sign.set(Self.restingWords, lit: false) }
    }
}

/// The pad as a row of the Summon settings.
struct ShakePad: NSViewRepresentable {
    var enabled: Bool

    func makeNSView(context: Context) -> ShakePadView {
        let view = ShakePadView()
        view.isEnabled = enabled
        return view
    }

    func updateNSView(_ view: ShakePadView, context: Context) {
        view.isEnabled = enabled
    }
}
