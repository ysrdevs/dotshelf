import AppKit

/// The black shape at the top of a screen and what shows in it.
///
/// The window is as big as its state needs and the shape is drawn inside it, flat against the top. Going from
/// one state to another is the outline of one shape turning into the other, which the render server animates.
final class NotchView: NSView {
    weak var controller: NotchController?
    let shape = CAShapeLayer()
    let glow = CAShapeLayer()
    let lipDisplay = DotDisplayLayer()
    let holder = NSView()
    private var tracking: NSTrackingArea?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        glow.fillColor = NSColor.black.cgColor
        glow.shadowOffset = .zero
        glow.shadowRadius = 11
        glow.shadowOpacity = 0
        layer?.addSublayer(glow)
        shape.fillColor = NSColor.black.cgColor
        layer?.addSublayer(shape)
        lipDisplay.unlitAlpha = 0.09
        layer?.addSublayer(lipDisplay)
        holder.wantsLayer = true
        holder.alphaValue = 0
        addSubview(holder)
        registerForDraggedTypes(Intake.types)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Tray")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { controller?.pointerEntered() }
    override func mouseExited(with event: NSEvent) { controller?.pointerExited() }
    override func mouseDown(with event: NSEvent) { controller?.clicked() }

    override func menu(for event: NSEvent) -> NSMenu? { controller?.shelfMenu() }

    // The margins round the shape take drops as the tray itself does.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Intake.accepts(sender.draggingPasteboard), ShelfDrag.current?.shelf != controller?.shelfID else { return [] }
        controller?.dragCameIn()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Intake.accepts(sender.draggingPasteboard) && ShelfDrag.current?.shelf != controller?.shelfID ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller?.take(sender.draggingPasteboard) ?? false
    }
}

/// The tray at the top of one screen. It shows the one shelf that lives in the notch.
@MainActor
final class NotchController: ShelfController {
    private(set) var place: NotchPlace
    private(set) var state: NotchPlace.State = .rest
    private let notchView = NotchView(frame: .zero)
    /// True while something a shelf could take is being dragged, anywhere.
    private var armed = false
    /// Reasons to stay open that the pointer does not show: a menu, a drag that is still landing.
    private var pointerInside = false
    private var openedByDrag = false
    private var closeToken = 0
    private var openToken = 0

    init(place: NotchPlace) {
        self.place = place
        super.init(shelf: ShelfStore.shared.notch, style: .notch)
        notchView.controller = self
        panel.contentView = notchView
        view.topInset = place.clear
        notchView.holder.addSubview(view)
        apply(.rest, animated: false)
        panel.orderFrontRegardless()
    }

    var holding: Bool { !shelf.isEmpty }

    func tearDown() {
        panel.orderOut(nil)
    }

    // MARK: States

    private func shapeSize(_ state: NotchPlace.State) -> CGSize {
        place.size(state, holding: holding)
    }

    /// Goes to a state: the window takes the bigger of the two frames while the shape changes, and the
    /// smaller one once it has.
    private func apply(_ next: NotchPlace.State, animated: Bool) {
        let old = state
        let oldSize = notchView.shape.path == nil ? shapeSize(next) : currentShapeSize
        state = next
        let size = shapeSize(next)
        currentShapeSize = size
        let target = place.frame(next, holding: holding)
        let animate = animated && !DotField.still && panel.isVisible
        let growing = target.width >= panel.frame.width && target.height >= panel.frame.height
        if growing || !animate { setFrame(target) }
        layoutContent(for: next)

        let centre = notchView.bounds.midX
        let to = NotchGeometry.outline(width: size.width, height: size.height, centre: centre)
        let from = NotchGeometry.outline(width: oldSize.width, height: oldSize.height, centre: centre)
        withoutAnimation {
            notchView.shape.path = to
            notchView.glow.path = to
            notchView.glow.shadowPath = to
        }
        if animate {
            for layer in [notchView.shape, notchView.glow] {
                let morph = CASpringAnimation(keyPath: "path")
                morph.fromValue = from
                morph.toValue = to
                morph.mass = 1
                morph.stiffness = 320
                morph.damping = 27
                morph.duration = morph.settlingDuration
                layer.add(morph, forKey: "morph")
            }
            let shadow = CABasicAnimation(keyPath: "shadowPath")
            shadow.fromValue = from
            shadow.toValue = to
            shadow.duration = 0.3
            notchView.glow.add(shadow, forKey: "shadow")
        }
        if !growing, animate {
            // Shrinking: the window follows once the shape has got there.
            let token = closeToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
                guard let self, self.closeToken == token, self.state == next else { return }
                self.setFrame(target)
                self.layoutContent(for: next)
                let centre = self.notchView.bounds.midX
                let path = NotchGeometry.outline(width: size.width, height: size.height, centre: centre)
                withoutAnimation {
                    self.notchView.shape.path = path
                    self.notchView.glow.path = path
                    self.notchView.glow.shadowPath = path
                }
            }
        }

        // What shows inside.
        let open = next == .open
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = open ? 0.22 : 0.1
                notchView.holder.animator().alphaValue = open ? 1 : 0
            }
        } else {
            notchView.holder.alphaValue = open ? 1 : 0
        }
        updateLip()
        panel.hasShadow = open
        if open || old == .open { panel.invalidateShadow() }
    }

    private var currentShapeSize = CGSize.zero

    private func setFrame(_ frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func layoutContent(for state: NotchPlace.State) {
        let bounds = notchView.bounds
        let tray = ShelfView.traySize(notch: place.clear)
        withoutAnimation {
            notchView.shape.frame = bounds
            notchView.glow.frame = bounds
        }
        notchView.holder.frame = CGRect(x: bounds.midX - tray.width / 2, y: 0, width: tray.width, height: tray.height)
        view.frame = notchView.holder.bounds
    }

    /// The words on the lip: an invitation while something is being dragged, a count while the tray holds
    /// things, and on a tab with nothing in it only the unlit dots.
    private func updateLip() {
        let scale = notchView.dotScale
        let display = notchView.lipDisplay
        let size = shapeSize(state)
        let showsLip = state != .open && size.height >= place.clear + NotchPlace.lip
        var columns = Int((place.width - 22) / display.pitch)
        if columns % 2 == 0 { columns -= 1 }
        let count = shelf.items.count
        let words = armed ? "DROP" : count == 0 ? "" : count == 1 ? "1 ITEM" : "\(count) ITEMS"
        withoutAnimation {
            display.contentsScale = scale
            display.columns = max(columns, 11)
            display.lit = Look.accent
            display.set(DotFont.columns(words) <= display.columns ? words : "\(count)")
            let displaySize = display.size
            display.frame = CGRect(x: (notchView.bounds.midX - displaySize.width / 2).rounded(), y: place.clear + ((NotchPlace.lip - displaySize.height) / 2).rounded() - 1, width: displaySize.width, height: displaySize.height)
            notchView.glow.shadowColor = Look.accent.cg()
        }
        let lit = armed && state != .open && Preferences.shared.notchGlow
        if DotField.still {
            withoutAnimation {
                display.opacity = showsLip ? 1 : 0
                notchView.glow.shadowOpacity = lit ? 0.85 : 0
            }
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        display.opacity = showsLip ? 1 : 0
        notchView.glow.shadowOpacity = lit ? 0.85 : 0
        CATransaction.commit()
        notchView.glow.removeAnimation(forKey: "pulse")
        if lit {
            // The glow breathes while it waits. Opacity only: the render server does all of it.
            let pulse = CABasicAnimation(keyPath: "shadowOpacity")
            pulse.fromValue = 0.85
            pulse.toValue = 0.4
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            notchView.glow.add(pulse, forKey: "pulse")
        }
    }

    /// The state the tray rests in when nothing asks for it to be open.
    private var restingState: NotchPlace.State {
        armed && Preferences.shared.notchGlow ? .lip : .rest
    }

    func open(byDrag: Bool) {
        closeToken += 1
        openedByDrag = byDrag
        guard state != .open else { return }
        apply(.open, animated: true)
    }

    func collapse() {
        closeToken += 1
        guard state != restingState else { updateLip(); return }
        if panel.isKeyWindow { panel.resignKey() }
        apply(restingState, animated: true)
    }

    /// Collapses in a moment, unless something asks for the tray again before then.
    private func collapseSoon(after delay: TimeInterval) {
        closeToken += 1
        let token = closeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.closeToken == token, !self.pointerInside, !self.busy else { return }
            self.collapse()
        }
    }

    /// True while a menu of the tray is up, a name is being typed, or Quick Look is showing its items.
    private var busy: Bool {
        if panel.firstResponder is NSTextView { return true }
        if menuOpen { return true }
        return false
    }

    private var menuOpen = false

    // MARK: The pointer

    func pointerEntered() {
        pointerInside = true
        closeToken += 1
        guard state != .open, holding || !place.isReal else { return }
        // A short stay, so passing over the notch on the way to a menu does not open it.
        openToken += 1
        let token = openToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let self, self.openToken == token, self.pointerInside, self.holding else { return }
            self.open(byDrag: false)
        }
    }

    func pointerExited() {
        pointerInside = false
        openToken += 1
        if state == .open { collapseSoon(after: 0.4) }
    }

    func clicked() {
        if state != .open { open(byDrag: false) }
    }

    // MARK: Drags

    func dragBegan() {
        armed = true
        if state != .open { apply(restingState, animated: true) }
    }

    func dragEnded() {
        armed = false
        // The drop itself arrives just after the mouse comes up; give it a moment before deciding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.armed else { return }
            self.pointerInside = self.panel.frame.contains(NSEvent.mouseLocation)
            if self.state == .open {
                if !self.pointerInside { self.collapseSoon(after: self.openedByDrag ? 0.9 : 0.4) }
            } else {
                self.collapse()
            }
        }
    }

    /// The pointer's place while something is dragged: coming near opens the tray, going away closes it again.
    func dragMoved(to point: CGPoint) {
        guard armed else { return }
        if state != .open {
            if place.reach.contains(point), ShelfDrag.current?.shelf != shelfID { open(byDrag: true) }
        } else if openedByDrag, !panel.frame.insetBy(dx: -24, dy: -24).contains(point), ShelfDrag.current?.shelf != shelfID {
            collapse()
        } else if ShelfDrag.current?.shelf == shelfID, !panel.frame.insetBy(dx: -8, dy: -8).contains(point) {
            // Something is being taken out of the tray: it gets out of the way.
            collapse()
        }
    }

    func dragCameIn() {
        if state != .open { open(byDrag: true) }
    }

    // MARK: What the shelf's own code asks

    override func refresh() {
        super.refresh()
        if state == .open {
            updateLip()
        } else {
            // The lip comes and goes with what is held.
            apply(restingState, animated: true)
        }
    }

    override func escape() {
        collapse()
    }

    override func toggleExpanded() {}

    override func emptiedByDragOut() {
        collapseSoon(after: 0.3)
    }

    override func closeFromButton() {}

    override func showShelfMenu(from button: NSView) {
        menuOpen = true
        super.showShelfMenu(from: button)
        menuOpen = false
        if !panel.frame.contains(NSEvent.mouseLocation) { collapseSoon(after: 0.4) }
    }

    override func shelfMenu() -> NSMenu {
        let menu = super.shelfMenu()
        // A tray is not opened, closed or pinned: what does not apply is left out.
        let unwanted = ["Keep Items When Dragged Out", "Close Shelf", "Show as a Pile", "Show Every Item"]
        for item in menu.items where unwanted.contains(item.title) { menu.removeItem(item) }
        if holding, let index = menu.items.firstIndex(where: { $0.title == "New Shelf" }) {
            menu.insertItem(ActionItem("Move to a Shelf", symbol: "rectangle.portrait.on.rectangle.portrait") { [weak self] in self?.moveToShelf() }, at: index)
        }
        return menu
    }

    /// Everything in the tray becomes a floating shelf just under it.
    private func moveToShelf() {
        let items = shelf.items
        guard !items.isEmpty else { return }
        ShelfStore.shared.remove(Set(items.map(\.id)), from: shelfID, undoable: false)
        let below = CGPoint(x: place.top.x, y: place.top.y - place.clear - 150)
        ShelfManager.shared.newShelf(items: items, at: below)
        collapse()
    }

    /// Debug: puts the tray in a state for a picture.
    func debugShow(_ state: NotchPlace.State, armed: Bool) {
        self.armed = armed
        apply(state, animated: false)
    }

    var debugView: NSView { notchView }
}

/// The trays of every screen that has one.
@MainActor
final class NotchManager {
    static let shared = NotchManager()

    private var controllers: [NotchController] = []
    private var observers: [NSObjectProtocol] = []

    /// Debug: DOTSHELF_NOTCH=off leaves the tray out of a test run.
    static let disabled = App.environment["DOTSHELF_NOTCH"] == "off"

    func start() {
        guard observers.isEmpty, !Self.disabled else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        })
        observers.append(center.addObserver(forName: .dragBegan, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.dragBegan() } }
        })
        observers.append(center.addObserver(forName: .dragEnded, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.dragEnded() } }
        })
        update()
    }

    /// Makes the trays match the screens and the settings.
    func update() {
        guard !Self.disabled else { return }
        let preferences = Preferences.shared
        let places = preferences.notch ? NSScreen.screens.compactMap { NotchGeometry.place(for: $0, everywhere: preferences.notchEverywhere) } : []
        guard places != controllers.map(\.place) else { return }
        controllers.forEach { $0.tearDown() }
        controllers = places.map(NotchController.init(place:))
    }

    func dragMoved(to point: CGPoint) {
        for controller in controllers { controller.dragMoved(to: point) }
    }

    func accentChanged() {
        controllers.forEach { $0.view.accentChanged(); $0.refresh() }
    }

    var isShowing: Bool { !controllers.isEmpty }
}
