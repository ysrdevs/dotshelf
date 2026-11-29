import AppKit

/// A wide button in the accent, for the one thing a window is there to do.
final class PillButton: NSView {
    var action: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { redraw() } }
    private var pressed = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    init(title: String, action: (() -> Void)? = nil) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        label.stringValue = title
        label.font = Look.font(13, .semibold)
        label.alignment = .center
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The whole button takes the click: the words on it are not a place of their own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.height / 2, 10)
        let height = label.intrinsicContentSize.height
        label.frame = CGRect(x: 8, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 16, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    /// Takes the accent as it is now.
    func redraw() {
        let accent = Look.accent
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        layer?.backgroundColor = (pressed ? accent.mixed(with: .black, 0.14) : hovering ? accent.mixed(with: .white, 0.16) : accent).cg()
        CATransaction.commit()
        label.textColor = Look.tray.ns()
    }
}

/// What the welcome shows: the name in dots, three things to know, and the way in.
final class WelcomeView: NSView {
    static let width: CGFloat = 366
    private static let header: CGFloat = 40
    private static let hero: CGFloat = 78
    private static let tile: CGFloat = 44
    private static let rowGap: CGFloat = 12

    /// Left and right, as the hand goes in a shake.
    static let shakeGlyph = [
        ".......",
        "..#.#..",
        ".#...#.",
        "#######",
        ".#...#.",
        "..#.#..",
        ".......",
    ]
    /// Down into a tray.
    static let dropGlyph = [
        "...#...",
        "...#...",
        ".#.#.#.",
        "..###..",
        "...#...",
        "#.....#",
        "#######",
    ]
    /// Up and out of it again.
    static let takeGlyph = [
        "...#...",
        "..###..",
        ".#.#.#.",
        "...#...",
        "...#...",
        "#.....#",
        "#######",
    ]

    static let lines: [(glyph: [String], words: String)] = [
        (shakeGlyph, "Shake while dragging: a shelf appears under the pointer"),
        (dropGlyph, "Drop on the menu bar icon or the notch"),
        (takeGlyph, "Drag things out again, one or all at once"),
    ]

    private let card = CAGradientLayer()
    private let edge = CAGradientLayer()
    private let edgeMask = CAShapeLayer()
    private let rule = CALayer()
    private let display = DotDisplayLayer()
    let closeButton = RoundButton(symbol: "xmark", help: "Close")
    private let sign = DotSign()
    private var tiles: [DotSign] = []
    private var labels: [NSTextField] = []
    private let loginLabel = NSTextField(labelWithString: "Launch at login")
    let loginSwitch = NSSwitch()
    let startButton = PillButton(title: "Start using \(App.name)")

    var onStart: (() -> Void)?
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Look.cardRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        card.colors = [Look.cardTop.cg(), Look.card.cg()]
        layer?.addSublayer(card)
        edge.colors = [RGB.white.cg(0.16), RGB.white.cg(0.05)]
        edgeMask.fillColor = nil
        edgeMask.strokeColor = NSColor.white.cgColor
        edgeMask.lineWidth = 1
        edge.mask = edgeMask
        layer?.addSublayer(edge)
        rule.backgroundColor = RGB.white.cg(0.07)
        layer?.addSublayer(rule)
        display.set("WELCOME")
        layer?.addSublayer(display)
        for layer in [card, edge, rule] { layer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()] }

        closeButton.action = { [weak self] in self?.onClose?() }
        addSubview(closeButton)

        sign.set(App.name, lit: true)
        sign.sheens = true
        addSubview(sign)

        for (index, line) in Self.lines.enumerated() {
            let tile = DotSign()
            tile.pitch = 4
            tile.margin = 2
            tile.radius = 10
            tile.set(glyph: line.glyph)
            tile.breathes = true
            tile.breathDelay = Double(index) * 0.45
            addSubview(tile)
            tiles.append(tile)
            let label = NSTextField(wrappingLabelWithString: line.words)
            label.font = Look.font(13)
            label.textColor = Look.label.ns()
            label.isSelectable = false
            addSubview(label)
            labels.append(label)
        }

        loginLabel.font = Look.font(13)
        loginLabel.textColor = Look.label.ns()
        addSubview(loginLabel)
        loginSwitch.controlSize = .small
        loginSwitch.target = self
        loginSwitch.action = #selector(loginToggled)
        loginSwitch.setAccessibilityLabel("Launch at login")
        addSubview(loginSwitch)

        startButton.action = { [weak self] in self?.onStart?() }
        addSubview(startButton)

        refreshLogin()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Welcome to \(App.name)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// The height the view needs at its fixed width.
    static var height: CGFloat {
        let rows = CGFloat(lines.count) * tile + CGFloat(lines.count - 1) * rowGap
        return header + hero + 18 + rows + 18 + 1 + 44 + 2 + 36 + Look.inset
    }

    override func layout() {
        super.layout()
        let inset = Look.inset
        let scale = dotScale
        withoutAnimation {
            card.frame = bounds
            edge.frame = bounds
            edgeMask.frame = bounds
            edgeMask.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Look.cardRadius - 0.5, cornerHeight: Look.cardRadius - 0.5, transform: nil)
            display.contentsScale = scale
            display.columns = 47
            let size = display.size
            display.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((Self.header - size.height) / 2).rounded(), width: size.width, height: size.height)
            display.redraw()
        }
        closeButton.frame = CGRect(x: 10, y: (Self.header - 20) / 2, width: 20, height: 20)
        sign.frame = CGRect(x: inset, y: Self.header, width: bounds.width - inset * 2, height: Self.hero)

        var y = sign.frame.maxY + 18
        let textLeft = inset + Self.tile + 12
        let textWidth = bounds.width - textLeft - inset - 4
        for (tile, label) in zip(tiles, labels) {
            tile.frame = CGRect(x: inset, y: y, width: Self.tile, height: Self.tile)
            let height = label.sizeThatFits(CGSize(width: textWidth, height: 200)).height.rounded(.up)
            label.frame = CGRect(x: textLeft, y: y + ((Self.tile - height) / 2).rounded(), width: textWidth, height: height)
            y += Self.tile + Self.rowGap
        }
        y += 18 - Self.rowGap
        withoutAnimation { rule.frame = CGRect(x: inset, y: y, width: bounds.width - inset * 2, height: 1) }
        y += 1

        let switchSize = loginSwitch.intrinsicContentSize
        let labelHeight = loginLabel.intrinsicContentSize.height
        loginLabel.frame = CGRect(x: inset + 2, y: y + ((44 - labelHeight) / 2).rounded(), width: bounds.width - inset * 2 - switchSize.width - 12, height: labelHeight)
        loginSwitch.frame = CGRect(x: bounds.width - inset - 2 - switchSize.width, y: y + ((44 - switchSize.height) / 2).rounded(), width: switchSize.width, height: switchSize.height)
        y += 44 + 2
        startButton.frame = CGRect(x: inset, y: y, width: bounds.width - inset * 2, height: 36)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// Shows the switch as macOS has it.
    func refreshLogin() {
        loginSwitch.state = LoginItem.state == .off ? .off : .on
    }

    @objc private func loginToggled() {
        LoginItem.set(loginSwitch.state == .on)
        refreshLogin()
    }

    func accentChanged() {
        display.lit = Look.accent
        sign.redraw()
        tiles.forEach { $0.redraw() }
        startButton.redraw()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onStart?()
        default: super.keyDown(with: event)
        }
    }
}

/// The welcome's window: a card with no title bar, like a shelf, that can have the keyboard.
final class WelcomePanel: NSWindow {
    var onEscape: (() -> Void)?
    var staysOffScreen = false

    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace]
        appearance = NSAppearance(named: .darkAqua)
        title = "Welcome to \(App.name)"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        staysOffScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// A window without a title bar has no close button for ⌘W to press.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, event.charactersIgnoringModifiers == "w" {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The window a new user sees once: what the app is for, in three lines.
@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindow()

    private(set) var window: WelcomePanel?
    private(set) var view: WelcomeView?
    private var observer: NSObjectProtocol?
    private var quitObserver: NSObjectProtocol?

    /// Debug: a run in a scratch home is a test or a picture, and shows no welcome by itself, since its home
    /// has never been welcomed. DOTSHELF_WELCOME=on shows it there too.
    static let allowedInScratch = App.environment["DOTSHELF_WELCOME"] == "on"

    /// Shows the welcome the first time the app runs. True if it was shown.
    @discardableResult
    func showIfNeeded() -> Bool {
        guard !Preferences.shared.welcomed else { return false }
        if App.scratchHome != nil, !Self.allowedInScratch { return false }
        show()
        return true
    }

    /// Shows the welcome in the middle of the screen. It comes up when the user has just opened the app (or
    /// asked for it), so it takes the keyboard: Return starts, Escape closes.
    func show() {
        let fresh = window == nil
        let window = window ?? make()
        if fresh {
            let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            window.setFrameOrigin(CGPoint(x: (screen.midX - window.frame.width / 2).rounded(), y: (screen.midY - window.frame.height / 2 + screen.height * 0.06).rounded()))
        }
        view?.refreshLogin()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        guard fresh, !DotField.still, let layer = view?.layer else { return }
        // Grows from a little smaller, about its own middle, as a shelf does.
        let size = window.frame.size
        let middle = CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)
        let grow = CASpringAnimation(keyPath: "transform")
        grow.fromValue = CATransform3DConcat(CATransform3DConcat(CATransform3DInvert(middle), CATransform3DMakeScale(0.9, 0.9, 1)), middle)
        grow.toValue = CATransform3DIdentity
        grow.mass = 1
        grow.stiffness = 320
        grow.damping = 26
        grow.duration = grow.settlingDuration
        layer.add(grow, forKey: "appear")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        layer.add(fade, forKey: "fade")
    }

    /// Makes the welcome far off every screen and without making the app active: for pictures and checks.
    @discardableResult
    func openOffScreen() -> WelcomeView {
        close()
        let window = make()
        window.staysOffScreen = true
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        if window.frame.maxX < -10_000 { window.orderFrontRegardless() }
        return view!
    }

    private func make() -> WelcomePanel {
        let size = CGSize(width: WelcomeView.width, height: WelcomeView.height)
        let window = WelcomePanel(size: size)
        let view = WelcomeView(frame: CGRect(origin: .zero, size: size))
        view.onStart = { [weak self] in self?.start() }
        view.onClose = { [weak self] in self?.start() }
        window.onEscape = { [weak self] in self?.start() }
        window.contentView = view
        window.delegate = self
        self.window = window
        self.view = view
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.view?.accentChanged()
                self?.view?.refreshLogin()
            }
        }
        // Quitting with the welcome still open counts as having seen it: it shows once.
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Preferences.shared.welcomed = true
        }
        return window
    }

    /// The user is done with the welcome, by the button, the cross or a key: it is not shown again.
    func start() {
        Choices.set(\.welcomed, to: true)
        close()
    }

    func close() {
        window?.close()
    }

    var isOpen: Bool { window != nil }

    func windowDidBecomeKey(_ notification: Notification) {
        view?.refreshLogin()
    }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        observer = nil
        quitObserver = nil
        view = nil
        window = nil
    }
}
