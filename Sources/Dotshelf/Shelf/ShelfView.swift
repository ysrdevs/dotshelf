import AppKit

/// Works out how big items are, off the main thread, and remembers.
@MainActor
final class SizeMeter {
    static let shared = SizeMeter()
    private var known: [String: Int64] = [:]
    private var asked = Set<String>()
    private let queue = DispatchQueue(label: "sizes", qos: .utility)

    private func key(_ item: ShelfItem) -> String { "\(item.id)|\(item.path ?? "")" }

    /// The total size of the items as far as it is known. `done` is called once when the rest has been counted.
    func total(_ items: [ShelfItem], done: @escaping () -> Void) -> (bytes: Int64, complete: Bool) {
        var bytes: Int64 = 0
        var missing: [ShelfItem] = []
        for item in items {
            if let size = known[key(item)] { bytes += size } else { missing.append(item) }
        }
        let fresh = missing.filter { !asked.contains(key($0)) }
        if !fresh.isEmpty {
            fresh.forEach { asked.insert(key($0)) }
            let keys = fresh.map(key)
            queue.async {
                let sizes = fresh.map { $0.byteCount() }
                DispatchQueue.main.async {
                    for (key, size) in zip(keys, sizes) { self.known[key] = size }
                    done()
                }
            }
        }
        return (bytes, missing.isEmpty)
    }
}

/// A shelf as it is drawn: a dark card with a small dot display, a field of dots holding the items, and a
/// line of words under it. The whole card takes drops.
final class ShelfView: NSView {
    /// A card that floats, or the bare inside of the tray in the notch.
    enum Style { case floating, notch }

    weak var controller: ShelfController?
    let style: Style
    /// Room left clear at the top, for the notch itself.
    var topInset: CGFloat = 0 { didSet { needsLayout = true } }

    static let compactWidth: CGFloat = 228
    static let headerHeight: CGFloat = 40
    static let compactField = CGSize(width: 204, height: 152)
    static let compactCaption: CGFloat = 56
    static let expandedCaption: CGFloat = 38
    static let visibleRows = 3
    static let notchHeader: CGFloat = 34
    static let notchField = CGSize(width: GridView.width(columns: 4), height: GridView.padding * 2 + TileView.size.height)

    /// The size of the open tray in a notch that is `notch` tall.
    static func traySize(notch: CGFloat) -> CGSize {
        CGSize(width: notchField.width + Look.inset * 2, height: notch + notchHeader + notchField.height + Look.inset)
    }

    private let card = CAGradientLayer()
    private let edge = CAGradientLayer()
    private let edgeMask = CAShapeLayer()
    private let display = DotDisplayLayer()
    let closeButton = RoundButton(symbol: "xmark", help: "Close shelf")
    let pinButton = RoundButton(symbol: "pin.fill", help: "Keep items on this shelf when they are dragged out")
    let expandButton = RoundButton(symbol: "square.grid.2x2.fill", help: "Show every item")
    let menuButton = RoundButton(symbol: "ellipsis", help: "Actions")
    let field = DotField()
    let pile = PileView()
    let grid = GridView()
    private let scroll = StripScrollView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")

    private(set) var shelf = Shelf()
    private var flashUntil: CFTimeInterval = 0
    private var flashToken = 0
    private var dragInside = false

    init(frame: CGRect, style: Style = .floating) {
        self.style = style
        super.init(frame: frame)
        wantsLayer = true
        if style == .floating {
            layer?.cornerRadius = Look.cardRadius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        } else {
            card.isHidden = true
            edge.isHidden = true
            grid.isStrip = true
        }
        card.colors = [Look.cardTop.cg(), Look.card.cg()]
        layer?.addSublayer(card)
        // A hairline round the card, brighter at the top, as light falls on an edge.
        edge.colors = [RGB.white.cg(0.16), RGB.white.cg(0.05)]
        edgeMask.fillColor = nil
        edgeMask.strokeColor = NSColor.white.cgColor
        edgeMask.lineWidth = 1
        edge.mask = edgeMask
        layer?.addSublayer(edge)
        layer?.addSublayer(display)
        for layer in [card, edge] { layer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()] }

        pinButton.pointSize = 8.5
        expandButton.pointSize = 8.5
        menuButton.pointSize = 10
        closeButton.action = { [weak self] in self?.controller?.closeFromButton() }
        pinButton.action = { [weak self] in self?.controller?.togglePinned() }
        expandButton.action = { [weak self] in self?.controller?.toggleExpanded() }
        menuButton.action = { [weak self] in
            guard let self else { return }
            self.controller?.showShelfMenu(from: self.menuButton)
        }
        for button in [closeButton, pinButton, expandButton, menuButton] { addSubview(button) }

        addSubview(field)
        field.addSubview(pile)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = style == .floating
        scroll.sideways = style == .notch
        scroll.horizontalScrollElasticity = style == .notch ? .allowed : .none
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .allowed
        scroll.documentView = grid
        scroll.isHidden = true
        field.addSubview(scroll)

        title.font = Look.font(12.5, .medium)
        title.textColor = Look.label.ns()
        title.alignment = .center
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.font = Look.font(11)
        subtitle.textColor = Look.secondary.ns()
        subtitle.alignment = style == .notch ? .left : .center
        subtitle.lineBreakMode = .byTruncatingTail
        addSubview(title)
        addSubview(subtitle)

        registerForDraggedTypes(Intake.types)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Shelf")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Size

    static func fieldHeight(for shelf: Shelf) -> CGFloat {
        guard shelf.expanded else { return compactField.height }
        let rows = min(max((shelf.items.count + GridView.columns - 1) / GridView.columns, 1), visibleRows)
        // Half a row more shows that there is more to scroll to.
        let more: CGFloat = shelf.items.count > visibleRows * GridView.columns ? TileView.size.height * 0.42 : 0
        return GridView.padding * 2 + CGFloat(rows) * TileView.size.height + CGFloat(rows - 1) * GridView.gap + more
    }

    static func size(for shelf: Shelf) -> CGSize {
        if shelf.expanded {
            return CGSize(width: GridView.width + Look.inset * 2, height: headerHeight + fieldHeight(for: shelf) + expandedCaption)
        }
        return CGSize(width: compactWidth, height: headerHeight + compactField.height + compactCaption)
    }

    // MARK: Showing a shelf

    func render(_ shelf: Shelf) {
        self.shelf = shelf
        let expanded = (shelf.expanded || style == .notch) && !shelf.isEmpty
        pile.host = controller
        grid.host = controller
        pile.isHidden = expanded || style == .notch
        scroll.isHidden = !expanded
        for button in [closeButton, pinButton, expandButton] where style == .notch { button.isHidden = true }
        if expanded { grid.show(shelf.items) } else { pile.show(shelf.items) }
        field.showsGlyph = shelf.isEmpty
        pinButton.isOn = shelf.pinned
        pinButton.symbol = shelf.pinned ? "pin.fill" : "pin"
        pinButton.toolTip = shelf.pinned ? "Items stay on this shelf when they are dragged out" : "Keep items on this shelf when they are dragged out"
        expandButton.symbol = expanded ? "square.stack.fill" : "square.grid.2x2.fill"
        expandButton.toolTip = expanded ? "Show as a pile" : "Show every item"
        expandButton.isHidden = shelf.isEmpty || style == .notch
        updateWords()
        needsLayout = true
    }

    /// The words of the display when nothing else is being said.
    private var restingWords: String {
        if dragInside { return "DROP" }
        if shelf.isEmpty { return "EMPTY" }
        let words = shelf.items.count == 1 ? "1 ITEM" : "\(shelf.items.count) ITEMS"
        return DotFont.columns(words) <= display.columns ? words : "\(shelf.items.count)"
    }

    func updateWords() {
        if now() >= flashUntil { display.set(restingWords) }
        let items = shelf.items
        if items.isEmpty {
            title.stringValue = style == .notch ? "" : "Drop here"
            subtitle.stringValue = style == .notch ? "Drop here to hold" : "Files, pictures, text, links"
            return
        }
        let total = SizeMeter.shared.total(items) { [weak self] in self?.updateWords() }
        let size = total.complete ? Words.size(total.bytes) : "…"
        let showsAll = shelf.expanded || style == .notch
        let selected = showsAll ? grid.selection.count : 0
        if showsAll {
            title.stringValue = ""
            subtitle.stringValue = selected > 0 ? "\(selected) of \(items.count) selected" : "\(Words.items(items.count)) · \(size)"
        } else if items.count == 1 {
            title.stringValue = items[0].name
            subtitle.stringValue = items[0].kind == .file && !items[0].isMissing ? "\(items[0].kindWords) · \(size)" : items[0].kindWords
        } else {
            title.stringValue = items[0].name
            subtitle.stringValue = "and \(items.count - 1) more · \(size)"
        }
    }

    /// Says something on the display for a moment: what just happened.
    func flash(_ words: String, seconds: CFTimeInterval = 1.4) {
        display.set(words)
        flashUntil = now() + seconds
        flashToken += 1
        let token = flashToken
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.flashToken == token else { return }
            self.flashUntil = 0
            self.display.set(self.restingWords)
        }
    }

    /// Words that stay until they are replaced, for work that takes a while.
    func hold(_ words: String?) {
        if let words {
            flashToken += 1
            flashUntil = .greatestFiniteMagnitude
            display.set(words)
        } else {
            flashUntil = 0
            display.set(restingWords)
        }
    }

    var displayedWords: String { display.text }

    func accentChanged() {
        display.lit = Look.accent
        field.redraw()
        Thumbnails.shared.forgetCards()
        render(shelf)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let scale = dotScale
        let inset = Look.inset
        if style == .notch {
            layoutTray(scale: scale)
            return
        }
        let expanded = shelf.expanded && !shelf.isEmpty
        withoutAnimation {
            card.frame = bounds
            edge.frame = bounds
            edgeMask.frame = bounds
            edgeMask.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Look.cardRadius - 0.5, cornerHeight: Look.cardRadius - 0.5, transform: nil)
            display.contentsScale = scale
            // As many columns as fit between the buttons, an odd number so words can sit dead centre.
            let room = bounds.width - 2 * (10 + 20 + 4 + 20 + 8)
            var columns = Int(room / display.pitch)
            if columns % 2 == 0 { columns -= 1 }
            display.columns = max(columns, 11)
            let size = display.size
            display.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((Self.headerHeight - size.height) / 2).rounded(), width: size.width, height: size.height)
            display.redraw()
        }
        let top = (Self.headerHeight - 20) / 2
        closeButton.frame = CGRect(x: 10, y: top, width: 20, height: 20)
        pinButton.frame = CGRect(x: 34, y: top, width: 20, height: 20)
        menuButton.frame = CGRect(x: bounds.width - 30, y: top, width: 20, height: 20)
        expandButton.frame = CGRect(x: bounds.width - 54, y: top, width: 20, height: 20)

        let fieldHeight = Self.fieldHeight(for: shelf)
        field.frame = CGRect(x: inset, y: Self.headerHeight, width: bounds.width - inset * 2, height: fieldHeight)
        pile.frame = field.bounds
        scroll.frame = field.bounds
        let below = field.frame.maxY
        if expanded {
            title.frame = .zero
            subtitle.frame = CGRect(x: inset, y: below + 11, width: bounds.width - inset * 2, height: 15)
        } else {
            title.frame = CGRect(x: inset + 2, y: below + 11, width: bounds.width - inset * 2 - 4, height: 17)
            subtitle.frame = CGRect(x: inset + 2, y: below + 29, width: bounds.width - inset * 2 - 4, height: 15)
        }
        updateWords()
    }

    /// The tray in the notch: a line of words and the display under the notch, then one row of items.
    private func layoutTray(scale: CGFloat) {
        let inset = Look.inset
        let header = CGRect(x: 0, y: topInset, width: bounds.width, height: Self.notchHeader)
        withoutAnimation {
            display.contentsScale = scale
            display.columns = 53
            let size = display.size
            display.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: (header.midY - size.height / 2).rounded(), width: size.width, height: size.height)
            display.redraw()
        }
        menuButton.frame = CGRect(x: bounds.width - inset - 22, y: header.midY - 10, width: 20, height: 20)
        title.frame = .zero
        let side = (bounds.width - display.size.width) / 2 - inset - 14
        subtitle.frame = CGRect(x: inset + 4, y: header.midY - 8, width: max(side, 0), height: 15)
        field.frame = CGRect(x: inset, y: header.maxY, width: bounds.width - inset * 2, height: Self.notchField.height)
        pile.frame = field.bounds
        if scroll.frame != field.bounds {
            scroll.frame = field.bounds
            grid.refit()
        }
        updateWords()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: Keys and menus

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.shelfMenu()
    }

    // MARK: Taking drops

    private func canTake(_ sender: NSDraggingInfo) -> Bool {
        // Something dragged off this very shelf has nowhere to go here.
        if let source = ShelfDrag.current, source.shelf == shelf.id { return false }
        return Intake.accepts(sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canTake(sender) else { return [] }
        setDragInside(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canTake(sender) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDragInside(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setDragInside(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canTake(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDragInside(false)
        return controller?.take(sender.draggingPasteboard) ?? false
    }

    private func setDragInside(_ inside: Bool) {
        guard inside != dragInside else { return }
        dragInside = inside
        field.setHovering(inside)
        if now() >= flashUntil { display.set(restingWords) }
    }

    /// Debug: shows the shelf as it looks with something dragged over it.
    func debugHover(_ on: Bool) { setDragInside(on) }
}
