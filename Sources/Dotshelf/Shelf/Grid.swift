import AppKit

/// One item in the grid: its picture with its name under it.
final class TileView: NSView {
    static let size = CGSize(width: 108, height: 112)

    private(set) var item: ShelfItem
    private let thumb = ThumbLayer()
    private let back = CALayer()
    private let name = NSTextField(labelWithString: "")
    let removeButton = RoundButton(symbol: "xmark", help: "Remove from shelf")
    private var tracking: NSTrackingArea?

    var isSelected = false { didSet { restyle() } }
    private var hovering = false { didSet { restyle() } }

    init(item: ShelfItem) {
        self.item = item
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        back.cornerRadius = 9
        back.cornerCurve = .continuous
        back.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        layer?.addSublayer(back)
        layer?.addSublayer(thumb)
        name.font = Look.font(11)
        name.textColor = Look.label.ns()
        name.alignment = .center
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.truncatesLastVisibleLine = true
        name.cell?.wraps = true
        addSubview(name)
        removeButton.pointSize = 7.5
        removeButton.isHidden = true
        addSubview(removeButton)
        setAccessibilityRole(.cell)
        update(item)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Clicks belong to the grid, which knows about selection and dragging; only the small button takes its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === removeButton || hit.isDescendant(of: removeButton) ? hit : self
    }

    func update(_ item: ShelfItem) {
        self.item = item
        name.stringValue = item.name
        name.textColor = item.isMissing ? Look.tertiary.ns() : Look.label.ns()
        toolTip = item.kind == .file ? (item.fileURL?.path ?? item.path) : item.text.map { String($0.prefix(300)) }
        setAccessibilityLabel(item.name)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let scale = dotScale
        withoutAnimation {
            back.frame = bounds.insetBy(dx: 2, dy: 2)
            thumb.show(item, scale: scale)
            thumb.box = CGRect(x: bounds.midX - 32, y: 10, width: 64, height: 64)
            thumb.opacity = item.isMissing ? 0.35 : 1
        }
        name.frame = CGRect(x: 6, y: 79, width: bounds.width - 12, height: 28)
        removeButton.frame = CGRect(x: 6, y: 6, width: 16, height: 16)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func restyle() {
        withoutAnimation {
            back.backgroundColor = isSelected ? Look.select.cg() : hovering ? RGB.white.cg(0.045) : nil
            back.borderWidth = isSelected ? 1 : 0
            back.borderColor = Look.accent.cg(0.75)
        }
        removeButton.isHidden = !hovering
    }

    var thumbFrame: CGRect { thumb.frame }
    var picture: NSImage? { thumb.snapshot }

    /// Puts a field over the name so it can be typed anew.
    func beginRename(commit: @escaping (String) -> Void) -> NSTextField {
        let field = RenameField(string: item.name)
        field.frame = CGRect(x: 4, y: 78, width: bounds.width - 8, height: 20)
        field.font = Look.font(11)
        field.alignment = .center
        field.commit = commit
        addSubview(field)
        return field
    }
}

/// The field a name is typed into. Return keeps the name, Escape leaves it as it was.
final class RenameField: NSTextField, NSTextFieldDelegate {
    var commit: ((String) -> Void)?
    private var done = false

    init(string: String) {
        super.init(frame: .zero)
        stringValue = string
        isBordered = false
        isBezeled = true
        bezelStyle = .roundedBezel
        focusRingType = .none
        delegate = self
        cell?.isScrollable = true
        cell?.usesSingleLineMode = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            finish(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            finish(stringValue)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finish(stringValue)
    }

    private func finish(_ value: String?) {
        guard !done else { return }
        done = true
        let commit = commit
        removeFromSuperview()
        if let value { commit?(value) }
    }
}

/// The items side by side, three to a row, with selection. Dragging a tile takes it, or everything selected.
final class GridView: NSView {
    weak var host: ShelfHost?
    static let columns = 3
    static let padding: CGFloat = 8
    static let gap: CGFloat = 4

    /// True for the tray in the notch: one row that scrolls sideways instead of rows that scroll down.
    var isStrip = false { didSet { needsLayout = true } }

    private(set) var items: [ShelfItem] = []
    private var tiles: [UUID: TileView] = [:]
    private(set) var selection = Set<UUID>() { didSet { applySelection(); if selection != oldValue { host?.selectionChanged() } } }
    private var anchor: UUID?
    private var down: (event: NSEvent, id: UUID?, wasSelected: Bool)?
    private var dragged = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityRole(.list)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The height the grid needs for `count` items.
    static func height(for count: Int) -> CGFloat {
        let rows = max((count + columns - 1) / columns, 1)
        return padding * 2 + CGFloat(rows) * TileView.size.height + CGFloat(rows - 1) * gap
    }

    static var width: CGFloat { width(columns: columns) }

    static func width(columns: Int) -> CGFloat {
        padding * 2 + CGFloat(columns) * TileView.size.width + CGFloat(max(columns - 1, 0)) * gap
    }

    private var columnCount: Int { isStrip ? max(items.count, 1) : Self.columns }

    /// The tray changed size: the row is centred in the new width.
    func refit() {
        guard isStrip else { return }
        show(items)
    }

    func show(_ items: [ShelfItem]) {
        self.items = items
        let ids = Set(items.map(\.id))
        for (id, tile) in tiles where !ids.contains(id) {
            tile.removeFromSuperview()
            tiles[id] = nil
        }
        for item in items {
            if let tile = tiles[item.id] {
                tile.update(item)
            } else {
                let tile = TileView(item: item)
                tile.removeButton.action = { [weak self, weak tile] in
                    guard let self, let tile else { return }
                    self.host?.remove([tile.item])
                }
                tiles[item.id] = tile
                addSubview(tile)
            }
        }
        selection = selection.intersection(ids)
        if isStrip {
            // A row shorter than the tray sits in its middle.
            let visible = enclosingScrollView?.contentSize.width ?? 0
            setFrameSize(CGSize(width: max(Self.width(columns: columnCount), visible), height: Self.padding * 2 + TileView.size.height))
        } else {
            setFrameSize(CGSize(width: Self.width, height: Self.height(for: items.count)))
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        for (index, item) in items.enumerated() {
            tiles[item.id]?.frame = frame(at: index)
        }
    }

    private func frame(at index: Int) -> CGRect {
        let column = index % columnCount, row = index / columnCount
        let lead = isStrip ? max((bounds.width - Self.width(columns: columnCount)) / 2, 0) : 0
        return CGRect(x: lead + Self.padding + CGFloat(column) * (TileView.size.width + Self.gap), y: Self.padding + CGFloat(row) * (TileView.size.height + Self.gap), width: TileView.size.width, height: TileView.size.height)
    }

    private func applySelection() {
        for (id, tile) in tiles { tile.isSelected = selection.contains(id) }
    }

    var selectedItems: [ShelfItem] { items.filter { selection.contains($0.id) } }

    func select(_ ids: Set<UUID>) { selection = ids }
    func selectAll() { selection = Set(items.map(\.id)) }

    func tile(for id: UUID) -> TileView? { tiles[id] }

    private func item(at point: CGPoint) -> ShelfItem? {
        items.first { tiles[$0.id]?.frame.contains(point) == true }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(superview?.superview?.superview ?? self)
        let point = convert(event.locationInWindow, from: nil)
        dragged = false
        guard let item = item(at: point) else {
            down = nil
            if !event.modifierFlags.contains(.command) { selection = [] }
            // Between the tiles, the field is a handle to move a floating shelf by.
            if !isStrip { window?.performDrag(with: event) }
            return
        }
        let wasSelected = selection.contains(item.id)
        down = (event, item.id, wasSelected)
        if event.modifierFlags.contains(.command) {
            if wasSelected { selection.remove(item.id) } else { selection.insert(item.id) }
            anchor = item.id
        } else if event.modifierFlags.contains(.shift), let anchor, let from = items.firstIndex(where: { $0.id == anchor }), let to = items.firstIndex(where: { $0.id == item.id }) {
            selection = Set(items[min(from, to)...max(from, to)].map(\.id))
        } else if !wasSelected {
            // A click on something already selected waits for the mouse to come up: it may be the start of
            // dragging the whole selection.
            selection = [item.id]
            anchor = item.id
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let id = down.id, !dragged else { return }
        let from = down.event.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        dragged = true
        let taking = selection.contains(id) ? selectedItems : items.filter { $0.id == id }
        var frames: [UUID: CGRect] = [:]
        for item in taking {
            if let tile = tiles[item.id] { frames[item.id] = convert(tile.thumbFrame, from: tile) }
        }
        host?.beginDrag(taking, from: self, frames: frames, event: down.event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { down = nil }
        guard let down, !dragged, let id = down.id else { return }
        if event.clickCount == 2 {
            host?.open(items.filter { $0.id == id })
        } else if down.wasSelected, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift) {
            selection = [id]
            anchor = id
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let item = item(at: point) else { return nil }
        if !selection.contains(item.id) { selection = [item.id] }
        return host?.menu(for: selectedItems)
    }

    /// Moves the selection with the arrow keys.
    func moveSelection(dx: Int, dy: Int, extend: Bool) {
        guard !items.isEmpty else { return }
        let current = items.lastIndex { selection.contains($0.id) && (anchor == nil || $0.id == anchor) } ?? items.firstIndex { selection.contains($0.id) }
        var index = current.map { $0 + dx + dy * columnCount } ?? 0
        index = min(max(index, 0), items.count - 1)
        let id = items[index].id
        selection = extend ? selection.union([id]) : [id]
        anchor = id
        if let tile = tiles[id] { scrollToVisible(tile.frame) }
    }
}

/// A scroll view for the tray's single row: an ordinary mouse wheel, which only turns up and down, moves it
/// sideways.
final class StripScrollView: NSScrollView {
    var sideways = false { didSet { watchScrolling() } }
    private let fade = CAGradientLayer()
    private var watching = false

    /// Items that run off an end of the row fade out there, which is how it shows there are more.
    private func watchScrolling() {
        guard sideways, !watching else { return }
        watching = true
        wantsLayer = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.actions = ["colors": NSNull(), "locations": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.mask = fade
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    override func layout() {
        super.layout()
        updateFade()
    }

    @objc func updateFade() {
        guard sideways, bounds.width > 0 else { return }
        let width = documentView?.frame.width ?? 0
        let offset = contentView.bounds.origin.x
        let reach = 34 / bounds.width
        let left: CGFloat = offset > 1 ? 0 : 1
        let right: CGFloat = offset < width - contentSize.width - 1 ? 0 : 1
        fade.frame = bounds
        fade.colors = [NSColor(white: 1, alpha: left).cgColor, NSColor.white.cgColor, NSColor.white.cgColor, NSColor(white: 1, alpha: right).cgColor]
        fade.locations = [0, NSNumber(value: Double(reach)), NSNumber(value: Double(1 - reach)), 1]
    }

    override func scrollWheel(with event: NSEvent) {
        guard sideways, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), !event.hasPreciseScrollingDeltas, let document = documentView else {
            super.scrollWheel(with: event)
            return
        }
        let limit = max(document.frame.width - contentSize.width, 0)
        let x = min(max(contentView.bounds.origin.x - event.scrollingDeltaY * 12, 0), limit)
        contentView.scroll(to: CGPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }
}
