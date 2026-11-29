import AppKit

/// The recessed field of dots that items sit on.
///
/// At rest every dot is dim. While something is dragged over the shelf the dots light in rings that travel
/// outwards, and a drop sends one bright ring through them. The motion is a gradient moving behind a mask of
/// dots: the render server animates it, and this process draws nothing while it runs.
final class DotField: NSView {
    private let track = CALayer()
    private let dim = CALayer()
    private let lit = CALayer()
    private let mask = CALayer()
    private let wash = CALayer()
    private let ring = CAGradientLayer()
    private let glyph = CALayer()
    private var drawnKey = ""

    var pitch = Look.fieldPitch { didSet { needsLayout = true } }
    var radius = Look.trayRadius { didSet { needsLayout = true } }
    /// The arrow of an empty shelf.
    var showsGlyph = false { didSet { if showsGlyph != oldValue { updateGlyph(animated: true) } } }
    private(set) var hovering = false

    /// Debug: DOTSHELF_STILL=1 leaves motion out, so a capture shows the settled picture.
    static let still = App.environment["DOTSHELF_STILL"] == "1"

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
        ring.type = .radial
        ring.startPoint = CGPoint(x: 0.5, y: 0.5)
        ring.endPoint = CGPoint(x: 1.12, y: 1.12)
        ring.opacity = 0
        lit.addSublayer(ring)
        wash.opacity = 0
        layer?.addSublayer(lit)
        glyph.opacity = 0
        layer?.addSublayer(glyph)
        for layer in [track, dim, lit, mask, wash, ring, glyph] {
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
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
        withoutAnimation {
            layer?.cornerRadius = radius
            for layer in [track, dim, lit, mask, wash, ring, glyph] {
                layer.frame = bounds
                layer.contentsScale = scale
            }
            dim.contents = Dots.field(size: bounds.size, pitch: pitch, scale: scale, color: RGB.white.cg(0.065))
            mask.contents = Dots.field(size: bounds.size, pitch: pitch, scale: scale, color: RGB.white.cg())
            wash.backgroundColor = accent.cg()
            ring.colors = [accent.cg(0), accent.cg(0), accent.mixed(with: .white, 0.25).cg(1), accent.cg(0), accent.cg(0)]
            ring.locations = [0, 0.3, 0.42, 0.56, 1]
            glyph.contents = Dots.glyph(Dots.dropGlyph, size: bounds.size, pitch: pitch, scale: scale, color: accent.cg())
        }
        updateGlyph(animated: false)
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
                ring.opacity = hovering ? 1 : 0
            }
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(hovering ? 0.12 : 0.3)
        wash.opacity = hovering ? 0.2 : 0
        ring.opacity = hovering ? 1 : 0
        CATransaction.commit()
        ring.removeAnimation(forKey: "travel")
        guard hovering else { return }
        ring.add(travel(duration: 1.25, repeats: true), forKey: "travel")
    }

    /// One bright ring through the dots: something landed.
    func burst() {
        guard !Self.still else { return }
        let travel = travel(duration: 0.55, repeats: false)
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [1, 1, 0]
        flash.keyTimes = [0, 0.6, 1]
        flash.duration = 0.55
        let group = CAAnimationGroup()
        group.animations = [travel, flash]
        group.duration = 0.55
        ring.add(group, forKey: "burst")
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0.55, 0]
        glow.duration = 0.5
        glow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wash.add(glow, forKey: "burst")
    }

    private func travel(duration: CFTimeInterval, repeats: Bool) -> CABasicAnimation {
        let travel = CABasicAnimation(keyPath: "locations")
        travel.fromValue = [0, 0, 0.02, 0.16, 1]
        travel.toValue = [0, 0.8, 0.9, 1, 1]
        travel.duration = duration
        travel.repeatCount = repeats ? .infinity : 1
        travel.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return travel
    }
}
