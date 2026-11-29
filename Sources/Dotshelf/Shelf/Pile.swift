import AppKit

/// What the views of a shelf ask of whoever owns it.
@MainActor
protocol ShelfHost: AnyObject {
    var shelfID: UUID { get }
    /// Starts dragging items out. `frames` says where each one is drawn, in `view`'s coordinates.
    func beginDrag(_ items: [ShelfItem], from view: NSView, frames: [UUID: CGRect], event: NSEvent)
    func open(_ items: [ShelfItem])
    func menu(for items: [ShelfItem]) -> NSMenu
    func remove(_ items: [ShelfItem])
    func toggleExpanded()
    func selectionChanged()
}

/// One item's picture on a layer: a preview with a hairline and a shadow, or a bare icon.
final class ThumbLayer: CALayer {
    private let picture = CALayer()
    private(set) var item: ShelfItem?
    private var image: NSImage?
    private var framed = false
    /// The box the picture is fitted into, in the superlayer's coordinates.
    var box = CGRect.zero { didSet { fit() } }

    override init() {
        super.init()
        addSublayer(picture)
        picture.contentsGravity = .resizeAspect
        picture.masksToBounds = true
        picture.minificationFilter = .trilinear
        shadowColor = NSColor.black.cgColor
        shadowOffset = CGSize(width: 0, height: 3)
        shadowRadius = 6
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull()]
        picture.actions = actions
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the item: what there is at once, and the real preview when macOS has made it.
    @MainActor
    func show(_ item: ShelfItem, scale: CGFloat) {
        let changed = self.item?.id != item.id || self.item?.path != item.path || self.item?.text != item.text
        self.item = item
        contentsScale = scale
        picture.contentsScale = scale
        guard changed || image == nil else { return }
        let hasPreview = Thumbnails.shared.hasPreview(item)
        set(Thumbnails.shared.quick(item), framed: item.kind != .file || hasPreview)
        guard item.kind == .file, !hasPreview else { return }
        let id = item.id
        Thumbnails.shared.preview(item, scale: scale) { [weak self] image in
            guard let self, self.item?.id == id else { return }
            self.set(image, framed: true)
        }
    }

    private func set(_ image: NSImage, framed: Bool) {
        self.image = image
        self.framed = framed
        picture.contents = image.bitmap(scale: max(contentsScale, 1) * 1.0, size: Self.drawSize(image))
        fit()
    }

    /// Big enough for the largest box a picture is shown in, no bigger.
    private static func drawSize(_ image: NSImage) -> CGSize {
        let longest = max(image.size.width, image.size.height, 1)
        let factor = min(Thumbnails.side / longest, 1)
        return CGSize(width: image.size.width * factor, height: image.size.height * factor)
    }

    private func fit() {
        guard let image, box.width > 0 else { return }
        let rect = box.fitting(aspect: image.size.width / max(image.size.height, 1))
        bounds = CGRect(origin: .zero, size: rect.size)
        position = rect.center
        picture.frame = bounds
        // Cards drawn by the app carry their own corners and edge.
        let drawn = item?.kind != .file
        picture.cornerRadius = framed && !drawn ? min(5, rect.width / 8) : 0
        picture.borderWidth = framed && !drawn ? 0.5 : 0
        picture.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        shadowOpacity = framed ? 0.42 : 0
        shadowPath = framed ? CGPath(roundedRect: bounds, cornerWidth: picture.cornerRadius, cornerHeight: picture.cornerRadius, transform: nil) : nil
    }

    /// The picture as it stands, for a drag image.
    var snapshot: NSImage? { image }
}

/// The pile: up to three items fanned on top of each other. Dragging it takes everything.
final class PileView: NSView {
    weak var host: ShelfHost?
    private var items: [ShelfItem] = []
    private var cards: [ThumbLayer] = []
    private var down: NSEvent?
    private var dragged = false

    /// How the cards under the top one are turned and moved, nearest first.
    private static let fan: [(angle: CGFloat, dx: CGFloat, dy: CGFloat, scale: CGFloat)] = [
        (0, 0, 0, 1), (-0.105, -13, 3, 0.93), (0.095, 14, 5, 0.87),
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ items: [ShelfItem]) {
        self.items = items
        let shown = Array(items.prefix(Self.fan.count))
        while cards.count > shown.count { cards.removeLast().removeFromSuperlayer() }
        while cards.count < shown.count {
            let card = ThumbLayer()
            cards.append(card)
        }
        // The top item's card is added last, so it lies on top.
        for card in cards { card.removeFromSuperlayer() }
        for card in cards.reversed() { layer?.addSublayer(card) }
        setAccessibilityLabel(Words.items(items.count))
        layoutCards()
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutCards()
    }

    private func layoutCards() {
        let scale = dotScale
        let side = min(bounds.width - 44, bounds.height - 22)
        guard side > 0 else { return }
        let box = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        withoutAnimation {
            for (index, card) in cards.enumerated() where index < items.count {
                let fan = Self.fan[index]
                card.setAffineTransform(.identity)
                card.show(items[index], scale: scale)
                card.box = box.offsetBy(dx: fan.dx, dy: fan.dy)
                card.setAffineTransform(CGAffineTransform(rotationAngle: fan.angle).scaledBy(x: fan.scale, y: fan.scale))
                card.zPosition = CGFloat(-index)
            }
        }
    }

    /// The top card's frame, for the drag image and for Quick Look to zoom from.
    var topFrame: CGRect { cards.first?.frame ?? bounds }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Beside the pile, the field is a handle to move the shelf by.
        guard !items.isEmpty, cards.contains(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(point) }) else {
            down = nil
            window?.performDrag(with: event)
            return
        }
        down = event
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, !dragged, !items.isEmpty else { return }
        let from = down.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        dragged = true
        var frames: [UUID: CGRect] = [:]
        for (index, item) in items.enumerated() {
            frames[item.id] = (index < cards.count ? cards[index] : cards.last)?.frame ?? bounds
        }
        host?.beginDrag(items, from: self, frames: frames, event: down)
    }

    override func mouseUp(with event: NSEvent) {
        defer { down = nil }
        guard !dragged, down != nil, !items.isEmpty else { return }
        // A double click opens: the one item, or the pile to show what is in it.
        guard event.clickCount == 2 else { return }
        if items.count == 1 { host?.open(items) } else { host?.toggleExpanded() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        items.isEmpty ? nil : host?.menu(for: items)
    }

    func drawingImage(for item: ShelfItem) -> NSImage? {
        cards.first { $0.item?.id == item.id }?.snapshot ?? Thumbnails.shared.quick(item)
    }
}
