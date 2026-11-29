import AppKit

/// A recessed field of dots that says something in its own dots: a word, or a small picture.
///
/// It is the field of a shelf made into a sign. Everything that moves is a gradient behind a mask of dots,
/// animated by the render server: this process draws the bitmaps once and nothing while they move.
final class DotSign: NSView {
    private let track = CALayer()
    private let dim = CALayer()
    private let glow = CALayer()
    private let glowMask = CALayer()
    private let spot = CAGradientLayer()
    private let ring = CAGradientLayer()
    private let wash = CALayer()
    private let words = DotDisplayLayer()
    private let picture = CALayer()
    private let sheenHolder = CALayer()
    private let sheen = CAGradientLayer()
    private let sheenMask = CALayer()
    private var drawnKey = ""

    var pitch = Look.fieldPitch { didSet { needsLayout = true } }
    var radius = Look.trayRadius { didSet { needsLayout = true } }
    /// Room left between the edge and the first dot, at least.
    var margin: CGFloat = 5 { didSet { needsLayout = true } }
    /// A band of light crossing lit words now and then.
    var sheens = false { didSet { updateMotion() } }
    /// The picture or the words fade a little and back, as the arrow of an empty shelf does.
    var breathes = false { didSet { updateMotion() } }
    /// How long after its neighbours this sign starts breathing, so a row of them does not pulse as one.
    var breathDelay: CFTimeInterval = 0

    private(set) var text = ""
    /// Lit words are in the accent; unlit ones are dim, for words that only say what to do.
    private(set) var isLit = true
    private(set) var glyph: [String]?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        track.backgroundColor = Look.tray.cg()
        layer?.addSublayer(track)
        layer?.addSublayer(dim)
        glow.mask = glowMask
        spot.type = .radial
        spot.startPoint = CGPoint(x: 0.5, y: 0.5)
        spot.endPoint = CGPoint(x: 1, y: 1)
        spot.opacity = 0
        glow.addSublayer(spot)
        wash.opacity = 0
        glow.addSublayer(wash)
        ring.type = .radial
        ring.opacity = 0
        glow.addSublayer(ring)
        layer?.addSublayer(glow)
        words.unlit = nil
        layer?.addSublayer(words)
        picture.opacity = 0
        layer?.addSublayer(picture)
        sheen.startPoint = CGPoint(x: 0, y: 0.5)
        sheen.endPoint = CGPoint(x: 1, y: 0.5)
        sheen.colors = [RGB.white.cg(0), RGB.white.cg(0.85), RGB.white.cg(0)]
        sheenHolder.mask = sheenMask
        sheenHolder.opacity = 0
        sheenHolder.addSublayer(sheen)
        layer?.addSublayer(sheenHolder)
        for layer in [track, dim, glow, glowMask, spot, ring, wash, picture, sheenHolder, sheen, sheenMask] {
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    /// Sets the words. An empty string leaves the field bare.
    func set(_ text: String, lit: Bool = true) {
        guard text != self.text || lit != isLit else { return }
        self.text = text
        isLit = lit
        redraw()
    }

    /// Shows a picture ("#" for a lit dot) in the middle of the field instead of words.
    func set(glyph: [String]) {
        self.glyph = glyph
        redraw()
    }

    // MARK: Where the dots are

    /// How many dots fit, an odd number each way so that words and pictures can sit dead centre.
    var grid: (columns: Int, rows: Int) {
        var columns = max(Int((bounds.width - margin * 2) / pitch), 1)
        var rows = max(Int((bounds.height - margin * 2) / pitch), 1)
        if columns % 2 == 0, columns > 1 { columns -= 1 }
        if rows % 2 == 0, rows > 1 { rows -= 1 }
        return (columns, rows)
    }

    /// The part of the view the dots cover.
    private var fieldFrame: CGRect {
        let grid = grid
        let size = CGSize(width: CGFloat(grid.columns) * pitch, height: CGFloat(grid.rows) * pitch)
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    /// How many dots to move words to the right so that their lit dots, not their letter boxes, sit in the
    /// middle: "SHAKE!" ends in two dark columns and would stand a dot to the left without it.
    static func nudge(for text: String) -> Int {
        let rows = text.uppercased().map { DotFont.rows($0) }
        guard let first = rows.first, let last = rows.last else { return 0 }
        func dark(_ glyph: [UInt8], fromLeft: Bool) -> Int {
            let lit = glyph.reduce(UInt8(0), |)
            guard lit != 0 else { return 0 }
            var count = 0
            for column in 0..<DotFont.width {
                let bit = fromLeft ? DotFont.width - 1 - column : column
                if lit & (1 << bit) != 0 { break }
                count += 1
            }
            return count
        }
        return (dark(last, fromLeft: false) - dark(first, fromLeft: true)) / 2
    }

    /// Draws the dots again when the size, the screen, the accent or what is said changed.
    func redraw() {
        let scale = dotScale
        let accent = Look.accent
        let key = "\(bounds.size)|\(scale)|\(pitch)|\(margin)|\(accent)|\(text)|\(isLit)|\(glyph ?? [])"
        guard bounds.width > 0, bounds.height > 0, key != drawnKey else { return }
        drawnKey = key
        let field = fieldFrame
        let grid = grid
        withoutAnimation {
            layer?.cornerRadius = radius
            track.frame = bounds
            for layer in [dim, glow, picture] {
                layer.frame = field
                layer.contentsScale = scale
            }
            for layer in [glowMask, wash, ring] {
                layer.frame = CGRect(origin: .zero, size: field.size)
                layer.contentsScale = scale
            }
            dim.contents = Dots.field(size: field.size, pitch: pitch, scale: scale, color: RGB.white.cg(0.065))
            glowMask.contents = Dots.field(size: field.size, pitch: pitch, scale: scale, color: RGB.white.cg())
            wash.backgroundColor = accent.cg()
            spot.colors = [accent.mixed(with: .white, 0.2).cg(1), accent.cg(0.55), accent.cg(0)]
            spot.locations = [0, 0.45, 1]
            spot.bounds = CGRect(x: 0, y: 0, width: 132, height: 132)
            ring.colors = [accent.cg(0), accent.cg(0), accent.mixed(with: .white, 0.25).cg(1), accent.cg(0), accent.cg(0)]
            ring.locations = [0, 0.3, 0.42, 0.56, 1]

            // The words are lit in the very dots of the field: same pitch, same places.
            words.contentsScale = scale
            words.pitch = pitch
            words.columns = grid.columns
            words.lit = isLit ? accent : Look.secondary
            words.frame = CGRect(x: field.minX + CGFloat(Self.nudge(for: text)) * pitch, y: field.minY + CGFloat((grid.rows - DotFont.height) / 2) * pitch, width: field.width, height: CGFloat(DotFont.height) * pitch)
            words.set(glyph == nil ? text : "")
            words.redraw()

            picture.contents = glyph.flatMap { Dots.glyph($0, size: field.size, pitch: pitch, scale: scale, color: accent.cg()) }
            picture.opacity = glyph == nil ? 0 : 0.95

            // The band of light waits to the left of the words, out of sight, and is seen only through them.
            sheenHolder.frame = words.frame
            sheenMask.frame = CGRect(origin: .zero, size: words.frame.size)
            sheenMask.contentsScale = scale
            sheenMask.contents = words.contents
            let band = max(words.frame.width * 0.3, 1)
            sheen.bounds = CGRect(x: 0, y: 0, width: band, height: words.frame.height)
            sheen.position = CGPoint(x: -band / 2, y: words.frame.height / 2)
        }
        updateMotion()
    }

    // MARK: Motion

    private func updateMotion() {
        sheen.removeAnimation(forKey: "sweep")
        picture.removeAnimation(forKey: "breathe")
        words.removeAnimation(forKey: "breathe")
        let sweeps = sheens && isLit && !text.isEmpty && glyph == nil
        withoutAnimation { sheenHolder.opacity = sweeps ? 1 : 0 }
        guard !DotField.still, bounds.width > 0 else { return }
        if sweeps {
            // A quick crossing, then a long rest: one animation that repeats, so nothing here has to wake up.
            let width = sheenHolder.bounds.width
            let band = sheen.bounds.width
            let sweep = CAKeyframeAnimation(keyPath: "position.x")
            sweep.values = [-band / 2, width + band / 2, width + band / 2]
            sweep.keyTimes = [0, 0.26, 1]
            sweep.duration = 4.6
            sweep.repeatCount = .infinity
            sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
            sheen.add(sweep, forKey: "sweep")
        }
        if breathes {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.95
            breathe.toValue = 0.5
            breathe.duration = 1.1
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.beginTime = (glyph == nil ? words : picture).convertTime(now(), from: nil) + breathDelay
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            (glyph == nil ? words : picture).add(breathe, forKey: "breathe")
        }
    }

    /// Lights the dots round a point of the view, or lets them go dark again with nil.
    func light(at point: CGPoint?) {
        guard let point else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.35)
            spot.opacity = 0
            CATransaction.commit()
            return
        }
        withoutAnimation { spot.position = CGPoint(x: point.x - glow.frame.minX, y: point.y - glow.frame.minY) }
        guard spot.opacity < 1 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(DotField.still ? 0 : 0.12)
        spot.opacity = 1
        CATransaction.commit()
    }

    /// One bright ring through the dots, outwards from a point of the view (or from the middle).
    func burst(from point: CGPoint? = nil) {
        guard !DotField.still, glow.bounds.width > 0, glow.bounds.height > 0 else { return }
        let size = glow.bounds.size
        let middle = point.map { CGPoint(x: $0.x - glow.frame.minX, y: $0.y - glow.frame.minY) } ?? CGPoint(x: size.width / 2, y: size.height / 2)
        // The same reach in points both ways, so the ring is round in a field that is not square.
        let reach = max(size.width, size.height) * 1.1
        withoutAnimation {
            ring.startPoint = CGPoint(x: middle.x / size.width, y: middle.y / size.height)
            ring.endPoint = CGPoint(x: (middle.x + reach) / size.width, y: (middle.y + reach) / size.height)
        }
        let travel = CABasicAnimation(keyPath: "locations")
        travel.fromValue = [0, 0, 0.02, 0.16, 1]
        travel.toValue = [0, 0.8, 0.9, 1, 1]
        travel.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [1, 1, 0]
        flash.keyTimes = [0, 0.6, 1]
        let group = CAAnimationGroup()
        group.animations = [travel, flash]
        group.duration = 0.6
        ring.add(group, forKey: "burst")
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0.4, 0]
        glow.duration = 0.5
        glow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wash.add(glow, forKey: "burst")
    }
}
