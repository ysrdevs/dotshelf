import AppKit

/// The recessed field of dots that items sit on.
///
/// At rest every dot is dim. While something is dragged over the shelf the dots light in rings that spread
/// from the middle, and a drop sends one bright ring through them. The motion is a gradient moving behind a
/// mask of dots: the render server animates it, and this process draws nothing while it runs.
final class DotField: NSView {
    private let track = CALayer()
    private let dim = CALayer()
    private let lit = CALayer()
    private let mask = CALayer()
    private let wash = CALayer()
    private let rings = CAGradientLayer()
    private let pulse = CAGradientLayer()
    private let glyph = CALayer()
    private var ripple = Ripple(size: .zero)
    private var drawnKey = ""

    var pitch = Look.fieldPitch { didSet { needsLayout = true } }
    var radius = Look.trayRadius { didSet { needsLayout = true } }
    /// The arrow of an empty shelf.
    var showsGlyph = false { didSet { if showsGlyph != oldValue { updateGlyph(animated: true) } } }
    private(set) var hovering = false

    /// Debug: DOTSHELF_STILL=1 leaves motion out, so a capture shows the settled picture.
    static let still = App.environment["DOTSHELF_STILL"] == "1"
    /// Debug: DOTSHELF_PHASE=0…1 is how far the rings have spread in a still picture.
    static let stillPhase = (App.environment["DOTSHELF_PHASE"].flatMap(Double.init)).map { CGFloat(min(max($0, 0), 1)) } ?? 0.35

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        track.backgroundColor = Look.tray.cg()
        layer?.addSublayer(track)
        layer?.addSublayer(dim)
        lit.mask = mask
        lit.addSublayer(wash)
        for gradient in [rings, pulse] {
            // A square layer, so the gradient's rings are circles whatever shape the field is.
            gradient.type = .radial
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            gradient.opacity = 0
            lit.addSublayer(gradient)
        }
        wash.opacity = 0
        layer?.addSublayer(lit)
        glyph.opacity = 0
        layer?.addSublayer(glyph)
        for layer in [track, dim, lit, mask, wash, rings, pulse, glyph] {
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "colors": NSNull(), "locations": NSNull()]
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    /// Draws the dots again when the size, the screen or the accent changed.
    func redraw() {
        let scale = dotScale
        let accent = Look.accent
        let key = "\(bounds.size)|\(scale)|\(pitch)|\(accent)"
        guard bounds.width > 0, key != drawnKey else { return }
        drawnKey = key
        ripple = Ripple(size: bounds.size)
        withoutAnimation {
            layer?.cornerRadius = radius
            for layer in [track, dim, lit, mask, wash, glyph] {
                layer.frame = bounds
                layer.contentsScale = scale
            }
            for gradient in [rings, pulse] {
                gradient.frame = CGRect(x: bounds.midX - ripple.reach, y: bounds.midY - ripple.reach, width: ripple.reach * 2, height: ripple.reach * 2)
            }
            dim.contents = Dots.field(size: bounds.size, pitch: pitch, scale: scale, color: RGB.white.cg(0.065))
            mask.contents = Dots.field(size: bounds.size, pitch: pitch, scale: scale, color: RGB.white.cg())
            wash.backgroundColor = accent.cg()
            rings.locations = ripple.locations(Self.stillPhase)
            rings.colors = ripple.colors(Self.stillPhase, accent)
            pulse.colors = [accent.cg(0), accent.cg(0), accent.mixed(with: .white, 0.25).cg(1), accent.cg(0), accent.cg(0)]
            pulse.locations = [0, 0.3, 0.42, 0.56, 1]
            glyph.contents = Dots.glyph(Dots.dropGlyph, size: bounds.size, pitch: pitch, scale: scale, color: accent.cg())
        }
        updateGlyph(animated: false)
        // Rings already on their way were made for the old size or colour.
        if hovering && !Self.still { rings.add(spread(), forKey: "spread") }
    }

    private func updateGlyph(animated: Bool) {
        glyph.removeAnimation(forKey: "breathe")
        let target: Float = showsGlyph ? 0.9 : 0
        if animated && !Self.still {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = glyph.presentation()?.opacity ?? glyph.opacity
            fade.toValue = target
            fade.duration = 0.2
            glyph.add(fade, forKey: "fade")
        }
        withoutAnimation { glyph.opacity = target }
        guard showsGlyph, !Self.still else { return }
        // The arrow breathes while it waits. Opacity only, so the render server does all of it.
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.9
        breathe.toValue = 0.45
        breathe.duration = 1.1
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glyph.add(breathe, forKey: "breathe")
    }

    /// Lights the field while a drag is over the shelf.
    func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else { return }
        self.hovering = hovering
        if Self.still {
            withoutAnimation {
                wash.opacity = hovering ? 0.2 : 0
                rings.opacity = hovering ? 1 : 0
            }
            return
        }
        if hovering { rings.add(spread(), forKey: "spread") }
        CATransaction.begin()
        CATransaction.setAnimationDuration(hovering ? 0.12 : 0.3)
        // The rings keep spreading while they fade, and stop once they are out of sight.
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.hovering else { return }
            self.rings.removeAnimation(forKey: "spread")
        }
        wash.opacity = hovering ? 0.2 : 0
        rings.opacity = hovering ? 1 : 0
        CATransaction.commit()
    }

    /// One bright ring through the dots: something landed.
    func burst() {
        guard !Self.still else { return }
        let travel = CABasicAnimation(keyPath: "locations")
        travel.fromValue = [0, 0, 0.02, 0.14, 1]
        travel.toValue = [0, 0.84, 0.92, 1, 1]
        travel.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [1, 1, 0]
        flash.keyTimes = [0, 0.6, 1]
        let group = CAAnimationGroup()
        group.animations = [travel, flash]
        group.duration = 0.55
        travel.duration = group.duration
        flash.duration = group.duration
        pulse.add(group, forKey: "burst")
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0.55, 0]
        glow.duration = 0.5
        glow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wash.add(glow, forKey: "burst")
    }

    /// Debug: where the rings are at this moment of their motion, for the checks.
    var debugRingPlaces: [Double]? { rings.presentation()?.locations?.map(\.doubleValue) }
    var debugSpreading: Bool { rings.animation(forKey: "spread") != nil }

    /// The rings spreading: every ring moves out to where the next one was, growing fainter, and a new one
    /// comes up around the middle. The end of one round is the start of the next, so it runs on without a seam.
    private func spread() -> CAAnimation {
        let accent = Look.accent
        let steps = Ripple.steps
        let locations = CAKeyframeAnimation(keyPath: "locations")
        locations.values = steps.map { ripple.locations($0) }
        let colors = CAKeyframeAnimation(keyPath: "colors")
        colors.values = steps.map { ripple.colors($0, accent) }
        let group = CAAnimationGroup()
        group.animations = [locations, colors]
        group.duration = Ripple.period
        group.repeatCount = .infinity
        for animation in [locations, colors] {
            animation.keyTimes = steps.map { NSNumber(value: Double($0)) }
            animation.duration = group.duration
        }
        return group
    }
}

/// Where the rings of a lit field are. They are circles around the middle, the same distance apart on every
/// shelf, so a wide tray shows them as arcs spreading sideways instead of one squashed ring.
struct Ripple {
    /// Where a ring comes up: just outside the arrow of an empty shelf, which it never crosses.
    static let first: CGFloat = 44
    /// From one ring to the next.
    static let gap: CGFloat = 46
    /// Half a ring's thickness: two dots either side of its brightest line.
    static let half: CGFloat = 12
    /// Seconds for a ring to reach where the next one was.
    static let period: CFTimeInterval = 0.85
    /// The moments of one round the motion is told about: the start, the new ring at its brightest, the end.
    static let steps: [CGFloat] = [0, 0.35, 1]

    let count: Int
    /// The radius of the gradient: far enough that the last ring is past the field's corners when it ends.
    let reach: CGFloat

    init(size: CGSize) {
        let corner = hypot(size.width, size.height) / 2
        count = max(2, Int(((corner + Self.half - Self.first) / Self.gap).rounded(.up)))
        reach = Self.first + CGFloat(count) * Self.gap + Self.half
    }

    /// The radius of ring `index`, `phase` of the way through a round.
    func radius(_ index: Int, _ phase: CGFloat) -> CGFloat {
        Self.first + (CGFloat(index) + phase) * Self.gap
    }

    /// How bright a ring is, by how many gaps it has travelled: up quickly, then fainter the further out.
    static func strength(_ travelled: CGFloat) -> CGFloat {
        let curve: [(CGFloat, CGFloat)] = [(0, 0), (0.35, 1), (1, 0.86), (2, 0.52), (3, 0.3), (4, 0.17), (5, 0.09), (6, 0.04)]
        guard travelled > 0 else { return 0 }
        for (lower, upper) in zip(curve, curve.dropFirst()) where travelled <= upper.0 {
            return lower.1 + (upper.1 - lower.1) * (travelled - lower.0) / (upper.0 - lower.0)
        }
        return 0.04
    }

    func locations(_ phase: CGFloat) -> [NSNumber] {
        var stops: [CGFloat] = [0]
        for index in 0..<count {
            let radius = radius(index, phase)
            stops += [radius - Self.half, radius, radius + Self.half]
        }
        stops.append(reach)
        return stops.map { NSNumber(value: Double(min(max($0 / reach, 0), 1))) }
    }

    func colors(_ phase: CGFloat, _ accent: RGB) -> [CGColor] {
        let bright = accent.mixed(with: .white, 0.25)
        var colors = [accent.cg(0)]
        for index in 0..<count {
            colors += [accent.cg(0), bright.cg(Double(Self.strength(CGFloat(index) + phase))), accent.cg(0)]
        }
        colors.append(accent.cg(0))
        return colors
    }
}
