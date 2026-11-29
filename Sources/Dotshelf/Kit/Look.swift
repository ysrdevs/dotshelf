import AppKit

/// A plain colour triple, cheap to mix.
struct RGB: Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xff) / 255
        g = Double((hex >> 8) & 0xff) / 255
        b = Double(hex & 0xff) / 255
    }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        let k = min(max(t, 0), 1)
        return RGB(r: r + (other.r - r) * k, g: g + (other.g - g) * k, b: b + (other.b - b) * k)
    }

    func cg(_ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func ns(_ alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static let white = RGB(0xFFFFFF)
    static let black = RGB(0x000000)
}

/// The colour the dots are lit in.
enum Accent: String, CaseIterable, Identifiable {
    case amber, blue, green, pink, white

    var id: String { rawValue }

    var title: String {
        switch self {
        case .amber: return "Amber"
        case .blue: return "Blue"
        case .green: return "Green"
        case .pink: return "Pink"
        case .white: return "White"
        }
    }

    var rgb: RGB {
        switch self {
        case .amber: return RGB(0xFFB02E)
        case .blue: return RGB(0x4C9BFF)
        case .green: return RGB(0x45D97A)
        case .pink: return RGB(0xF4609F)
        case .white: return RGB(0xD8DCE2)
        }
    }
}

/// The look every part of the app is drawn from. All lengths are in points.
enum Look {
    // Surfaces
    static let card = RGB(0x191A1C)
    static let cardTop = RGB(0x1D1E21)
    static let tray = RGB(0x101113)
    static let button = RGB(0x28292B)
    static let buttonHover = RGB(0x38393D)
    static let tile = RGB(0x232427)
    static let select = RGB(0x2C2E33)

    // Text
    static let text = RGB(0xF2F3F5)
    static let label = RGB(0xE6E7E9)
    static let secondary = RGB(0x8E9093)
    static let tertiary = RGB(0x6B6D70)
    static let red = RGB(0xE5484D)

    // Geometry
    static let cardRadius: CGFloat = 16
    static let trayRadius: CGFloat = 11
    static let inset: CGFloat = 12
    /// Dots of the small display in a shelf's header: two points apart, so a dot is a whole pixel on any screen.
    static let displayPitch: CGFloat = 2
    /// Dots of the field items sit on.
    static let fieldPitch: CGFloat = 6

    /// The colour in use. Debug: DOTSHELF_ACCENT=blue chooses one for a run without saving it.
    static var accent: RGB { Preferences.shared.accent.rgb }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// The largest rect of `aspect` (width over height) that fits inside, centred.
    func fitting(aspect: CGFloat) -> CGRect {
        guard aspect > 0, width > 0, height > 0 else { return self }
        var size = CGSize(width: width, height: width / aspect)
        if size.height > height { size = CGSize(width: height * aspect, height: height) }
        return CGRect(x: midX - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// A point of time for animations, in the render server's clock.
func now() -> CFTimeInterval { CACurrentMediaTime() }

/// Runs `body` with implicit layer animations off, for changes that should simply be there.
func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

/// Sizes and counts in plain words.
enum Words {
    static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = bytes < 1000 ? [.useBytes] : [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: bytes)
    }

    static func items(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }
}

extension NSView {
    /// How many pixels a point is where this view is shown.
    /// Debug: DOTSHELF_SCALE=2 fixes it, so a capture comes out the same on any screen.
    var dotScale: CGFloat {
        if let fixed = Look.fixedScale { return fixed }
        return window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
}

extension Look {
    static let fixedScale: CGFloat? = App.environment["DOTSHELF_SCALE"].flatMap(Double.init).map { CGFloat($0) }
}
