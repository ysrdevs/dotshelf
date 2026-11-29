// Draws the Dotshelf app icon: Dotmeter's dark squircle, with a glowing amber tray and dots dropping into it.
//
// Usage: swift Scripts/make-icon.swift <out-dir> [--variant <name>] [--candidates <folder>]
//   Writes <out-dir>/AppIcon.icns (16 to 512 points, each with its @2x, through an .iconset and iconutil) and, beside
//   <out-dir>, docs/icon.png (512 px).
//   --variant draws one of the other designs instead: tray (the default), cards, arrow, dip, matrix.
//   --candidates writes every design at 1024, 64, 32 and 16 px into <folder>, with contact sheets to compare
//   them on a light and a dark background, and writes nothing else.
//
// Every size is drawn at that size from the same code. The small ones are not the large one shrunk: lines get
// heavier, glows tighter, and the chosen design sits on whole pixels, so it still reads at 16 px in a Finder list.
import AppKit

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}
guard arguments.count >= 2, !arguments[1].hasPrefix("--") else {
    print("usage: make-icon.swift <out-dir> [--variant tray|cards|arrow|dip|matrix] [--candidates <folder>]")
    exit(1)
}
let outDir = URL(fileURLWithPath: arguments[1])

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> CGColor {
    func part(_ hex: UInt32, _ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 0xFF) / 255 }
    func blend(_ shift: UInt32) -> CGFloat { part(a, shift) + (part(b, shift) - part(a, shift)) * t }
    return CGColor(srgbRed: blend(16), green: blend(8), blue: blend(0), alpha: 1)
}

/// The app's default dot colour, the orange its glow falls off into, the white a line burns at its core, and
/// the one dot of another colour, as Dotmeter's icon has.
let amber: UInt32 = 0xFFB02E
let ember: UInt32 = 0xFF8412
let hot: UInt32 = 0xFFF9EE
let green: UInt32 = 0x4DE68C

let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// One icon being drawn. Lengths and places are given as parts of the squircle's side, measured from its top
/// left, so a design is written once for every size.
struct Canvas {
    let ctx: CGContext
    /// The side of the whole picture, in pixels.
    let s: CGFloat
    /// The squircle. macOS icons leave about a tenth of the canvas free on every side: 824 of 1024.
    let rect: CGRect

    init(ctx: CGContext, side: CGFloat) {
        self.ctx = ctx
        s = side
        // Whole pixels, so the edge is as sharp at 16 px as it is at 1024.
        let inset = max((side * 0.098).rounded(.down), 1)
        rect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    }

    var w: CGFloat { rect.width }
    func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: rect.minX + u * w, y: rect.maxY - v * w) }
    func length(_ part: CGFloat) -> CGFloat { part * w }

    /// How much heavier lines are drawn at this size: a line right at 1024 px is a hair at 16.
    var weight: CGFloat { s <= 16 ? 1.7 : (s <= 32 ? 1.34 : (s <= 64 ? 1.14 : 1)) }
    var tiny: Bool { s <= 16 }
    var small: Bool { s <= 32 }
}

// MARK: The squircle

func drawBackground(_ c: Canvas) {
    let ctx = c.ctx, s = c.s, rect = c.rect
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // The soft shadow every macOS icon stands on.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x171A24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    // Dotmeter's slate, lit from the top left.
    let slate = CGGradient(colorsSpace: space, colors: [rgb(0x303850), rgb(0x131724)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(slate, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    let top = CGPoint(x: rect.midX, y: rect.maxY)
    ctx.drawRadialGradient(sheen, startCenter: top, startRadius: 0, endCenter: top, endRadius: rect.width * 0.9, options: [])
    ctx.restoreGState()
}

/// The warmth the glowing things throw on the slate around them.
func drawWarmth(_ c: Canvas, at u: CGFloat, _ v: CGFloat, reach: CGFloat, strength: CGFloat = 0.20) {
    let ctx = c.ctx, rect = c.rect
    let radius = rect.width * 0.225
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    let pool = CGGradient(colorsSpace: space, colors: [rgb(ember, strength), rgb(ember, strength * 0.35), rgb(ember, 0)] as CFArray, locations: [0, 0.45, 1])!
    let center = c.point(u, v)
    ctx.drawRadialGradient(pool, startCenter: center, startRadius: 0, endCenter: center, endRadius: c.length(reach), options: [])
    ctx.restoreGState()
}

// MARK: Glowing lines and dots

/// A line of light, as Dotmeter's pulse is drawn: a wide soft halo, a tight glow, the coloured tube, and a
/// white-hot core. `width` is a part of the squircle's side; `pixels` gives it outright, for the small sizes.
func glowLine(_ c: Canvas, _ path: CGPath, width part: CGFloat = 0, pixels: CGFloat? = nil, square: Bool = false, color: UInt32 = amber, halo: UInt32 = ember) {
    let ctx = c.ctx
    let width = pixels ?? c.length(part) * c.weight
    ctx.setLineCap(square ? .butt : .round)
    ctx.setLineJoin(.round)
    if !c.small {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: c.s * 0.11, color: rgb(halo, 0.60))
        ctx.addPath(path)
        ctx.setStrokeColor(rgb(color))
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: c.s * (c.small ? 0.05 : 0.045), color: rgb(c.small ? halo : color, 0.95))
    ctx.addPath(path)
    ctx.setStrokeColor(rgb(color))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
    if c.small {
        // Too thin for a tube with a core: the whole line burns pale.
        ctx.addPath(path)
        ctx.setStrokeColor(rgb(0xFFE7B0))
        ctx.setLineWidth(width)
        ctx.strokePath()
        return
    }
    // The core: the tube pales from its colour at the rim to white in the middle, in steps too fine to see.
    let steps = 12
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps)
        ctx.addPath(path)
        ctx.setStrokeColor(mix(color, hot, min(t * 1.25, 1)))
        ctx.setLineWidth(width * (0.80 - 0.46 * t))
        ctx.strokePath()
    }
}

/// A lit dot, given in pixels. `heat` 1 burns pale in the middle, 0 is the plain colour; `level` dims the
/// whole dot.
func glowDot(_ c: Canvas, center: CGPoint, radius: CGFloat, color: UInt32 = amber, heat: CGFloat = 1, level: CGFloat = 1) {
    let ctx = c.ctx
    let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let isAmber = color == amber
    ctx.saveGState()
    if c.small {
        // A faint glow only: a strong one fills the pixel between two dots.
        ctx.setShadow(offset: .zero, blur: c.s * 0.03, color: rgb(isAmber ? ember : color, 0.55 * level))
    } else {
        ctx.setShadow(offset: .zero, blur: c.s * 0.06 * (0.5 + 0.5 * level), color: rgb(isAmber ? ember : color, 0.95 * level))
    }
    ctx.setFillColor(rgb(color, level))
    if radius <= 1 { ctx.fill(disc) } else { ctx.fillEllipse(in: disc) }
    ctx.restoreGState()
    guard !c.small else { return }
    // A lit dot is brightest in the middle and a shade deeper at its rim. The hotter, the paler and wider
    // the middle.
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    let pale: UInt32 = isAmber ? 0xFFEBC2 : 0xD6FFE6
    let rim: UInt32 = isAmber ? 0xF7981A : 0x35CF78
    let reach = 0.50 + 0.28 * heat
    let glow = CGGradient(colorsSpace: space, colors: [rgb(pale, 0.30 + 0.70 * heat), rgb(pale, 0.12 + 0.50 * heat), rgb(color, 0), rgb(rim, 0.5)] as CFArray, locations: [0, reach * 0.42, reach, 1])!
    ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    ctx.restoreGState()
}

func glowDot(_ c: Canvas, _ u: CGFloat, _ v: CGFloat, radius part: CGFloat, color: UInt32 = amber, heat: CGFloat = 1, level: CGFloat = 1) {
    glowDot(c, center: c.point(u, v), radius: c.length(part), color: color, heat: heat, level: level)
}

/// A tray seen from the front: two walls and a floor, open at the top.
func trayPath(_ c: Canvas, left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat, corner: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: c.point(left, top))
    path.addArc(tangent1End: c.point(left, bottom), tangent2End: c.point(right, bottom), radius: c.length(corner))
    path.addArc(tangent1End: c.point(right, bottom), tangent2End: c.point(right, top), radius: c.length(corner))
    path.addLine(to: c.point(right, top))
    return path
}

// MARK: The designs

let line: CGFloat = 0.066

/// A glowing tray with a block of dots dropping into it: the lowest row has landed, the rows above are on
/// their way down, and one dot is green.
///
/// One layout for every size, in pixels: dots of diameter `dot` with `gap` between them, the same gap to the
/// tray's walls and floor, and a line `stroke` thick. From 128 px up the numbers are parts of the squircle; below
/// that they are whole pixels chosen by hand.
func drawTray(_ c: Canvas) {
    drawWarmth(c, at: 0.5, 0.66, reach: 0.52)
    let count = 3
    var dot = c.w * 0.118, gap = c.w * 0.046, side = c.w * 0.046, stroke = c.w * line, corner = c.w * 0.105
    switch Int(c.s) {
    case ...16: (dot, gap, side, stroke, corner) = (2, 1, 1, 1, 1.5)
    case ...32: (dot, gap, side, stroke, corner) = (4, 1, 1, 2, 3)
    case ...64: (dot, gap, side, stroke, corner) = (6, 3, 3, 4, 6.5)
    default: break
    }
    let block = CGFloat(count) * dot + CGFloat(count - 1) * gap
    let height = block + side + stroke
    var left = (c.s - block) / 2
    // A touch below the middle, where a shape that is heavy at the bottom looks centred.
    var top = (c.s - height) / 2 + c.w * 0.004
    if c.s <= 64 { left = left.rounded(); top = top.rounded() }
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: c.s - y) }

    // The tray: its walls come up to the foot of the second row.
    let floor = top + block + side + stroke / 2
    let wallLeft = left - side - stroke / 2, wallRight = left + block + side + stroke / 2
    let landed = top + block - dot
    // At the two smallest sizes the walls end square on a pixel row, not in a round cap.
    let wallTop = c.small ? landed - 1 : landed - (c.s <= 64 ? gap / 2 : gap) + stroke / 2
    let path = CGMutablePath()
    path.move(to: at(wallLeft, wallTop))
    path.addArc(tangent1End: at(wallLeft, floor), tangent2End: at(wallRight, floor), radius: corner)
    path.addArc(tangent1End: at(wallRight, floor), tangent2End: at(wallRight, wallTop), radius: corner)
    path.addLine(to: at(wallRight, wallTop))
    glowLine(c, path, pixels: stroke, square: c.small)

    for row in 0..<count {
        // Row 0 is the top. The landed row burns hottest; the ones still falling are plain amber.
        let fall = CGFloat(count - 1 - row) / CGFloat(max(count - 1, 1))
        for column in 0..<count {
            let center = at(left + CGFloat(column) * (dot + gap) + dot / 2, top + CGFloat(row) * (dot + gap) + dot / 2)
            if row == 0 && column == count - 1 {
                glowDot(c, center: center, radius: dot / 2, color: green, heat: 0.6)
            } else {
                glowDot(c, center: center, radius: dot / 2, heat: 1 - fall * 0.8, level: 1 - fall * 0.06)
            }
        }
    }
}

/// A pile of cards, each a grid of dots, leaning on a glowing shelf.
func drawCards(_ c: Canvas) {
    drawWarmth(c, at: 0.5, 0.74, reach: 0.5)
    let shelf: CGFloat = c.tiny ? 0.80 : 0.775
    let floor = shelf - line * c.weight / 2 - (c.small ? 0.035 : 0.022)
    let ctx = c.ctx
    let width: CGFloat = 0.40, height: CGFloat = 0.32
    // Back to front: how far each leans, where it stands, how bright it is.
    let cards: [(angle: CGFloat, u: CGFloat, level: CGFloat)] = [(-17, 0.385, 0.45), (15, 0.625, 0.68), (-3, 0.5, 1)]
    for (index, card) in cards.enumerated() {
        let radians = card.angle * .pi / 180
        // The lowest corner of a leaning card is what rests on the shelf.
        let drop = height / 2 * cos(radians) + width / 2 * abs(sin(radians))
        let center = c.point(card.u, floor - drop)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -radians)
        let w = c.length(width), h = c.length(height)
        let body = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        let shape = CGPath(roundedRect: body, cornerWidth: c.length(0.06), cornerHeight: c.length(0.06), transform: nil)
        if c.small {
            // Too few pixels for dots: three cards in three shades.
            ctx.addPath(shape)
            ctx.setFillColor(mix(0x1A1D29, index == 2 ? 0xFFC65C : amber, card.level))
            ctx.fillPath()
            ctx.restoreGState()
            continue
        }
        // The card itself is dark, so the ones behind it are hidden where it covers them.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: c.s * 0.035, color: rgb(0x000000, 0.6))
        ctx.addPath(shape)
        ctx.setFillColor(rgb(0x171A26))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor(rgb(amber, 0.30 * card.level))
        ctx.setLineWidth(max(c.s * 0.004, 1))
        ctx.strokePath()
        let columns = 5, rows = 4
        let pitch = w / (CGFloat(columns) + 0.5)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = (CGFloat(column) - CGFloat(columns - 1) / 2) * pitch
                let y = (CGFloat(rows - 1) / 2 - CGFloat(row)) * pitch
                let isGreen = index == 2 && row == 0 && column == columns - 1
                glowDot(c, center: CGPoint(x: x, y: y), radius: pitch * 0.34, color: isGreen ? green : amber, heat: index == 2 ? 0.6 : 0, level: card.level)
            }
        }
        ctx.restoreGState()
    }
    let path = CGMutablePath()
    path.move(to: c.point(0.17, shelf))
    path.addLine(to: c.point(0.83, shelf))
    glowLine(c, path, width: line)
}

/// The app's own empty-shelf picture: an arrow of dots coming down into a glowing tray.
func drawArrow(_ c: Canvas) {
    drawWarmth(c, at: 0.5, 0.66, reach: 0.5)
    let ctx = c.ctx
    if c.small {
        // Too few pixels for dots: the arrow in one piece.
        let bottom: CGFloat = c.tiny ? 0.80 : 0.77
        glowLine(c, trayPath(c, left: 0.21, right: 0.79, top: bottom - 0.17, bottom: bottom, corner: 0.09), width: line)
        let tip = bottom - line * c.weight / 2 - (c.tiny ? 0.07 : 0.06)
        let head: CGFloat = 0.25, half: CGFloat = 0.25, stem: CGFloat = 0.085, start: CGFloat = c.tiny ? 0.16 : 0.19
        let arrow = CGMutablePath()
        arrow.move(to: c.point(0.5, tip))
        arrow.addLine(to: c.point(0.5 - half, tip - head))
        arrow.addLine(to: c.point(0.5 - stem, tip - head))
        arrow.addLine(to: c.point(0.5 - stem, start))
        arrow.addLine(to: c.point(0.5 + stem, start))
        arrow.addLine(to: c.point(0.5 + stem, tip - head))
        arrow.addLine(to: c.point(0.5 + half, tip - head))
        arrow.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: c.s * 0.04, color: rgb(ember, 0.9))
        ctx.addPath(arrow)
        ctx.setFillColor(rgb(0xFFC65C))
        ctx.fillPath()
        ctx.restoreGState()
        return
    }
    let bottom: CGFloat = 0.765
    glowLine(c, trayPath(c, left: 0.205, right: 0.795, top: 0.60, bottom: bottom, corner: 0.09), width: line)
    let pitch: CGFloat = 0.083, radius: CGFloat = 0.032
    let tip = bottom - line / 2 - radius - 0.035
    // From the tip up: the head's three rows, then the stem.
    let widths = [2, 4, 6, 2, 2, 2]
    for (step, count) in widths.enumerated() {
        let v = tip - CGFloat(step) * pitch
        // Hottest at the tip, cooling up the stem, the way a falling thing leaves a trail.
        let level = 1 - CGFloat(step) * 0.085
        let heat = max(1 - CGFloat(step) * 0.22, 0)
        for index in 0..<count {
            let u = 0.5 + (CGFloat(index) - CGFloat(count - 1) / 2) * pitch
            glowDot(c, u, v, radius: radius, heat: heat, level: level)
        }
    }
}

/// One line, as Dotmeter's icon is one line: it runs level, dips into a shelf and runs on, and dots pile up
/// in the dip.
func drawDip(_ c: Canvas) {
    drawWarmth(c, at: 0.5, 0.62, reach: 0.5)
    let level: CGFloat = c.tiny ? 0.46 : 0.47, floor: CGFloat = c.tiny ? 0.76 : 0.725
    let path = CGMutablePath()
    path.move(to: c.point(0.125, level))
    path.addArc(tangent1End: c.point(0.255, level), tangent2End: c.point(0.255, floor), radius: c.length(0.07))
    path.addArc(tangent1End: c.point(0.255, floor), tangent2End: c.point(0.745, floor), radius: c.length(0.09))
    path.addArc(tangent1End: c.point(0.745, floor), tangent2End: c.point(0.745, level), radius: c.length(0.09))
    path.addArc(tangent1End: c.point(0.745, level), tangent2End: c.point(0.875, level), radius: c.length(0.07))
    path.addLine(to: c.point(0.875, level))
    glowLine(c, path, width: line)
    if c.tiny {
        glowDot(c, 0.5, 0.55, radius: 0.085, heat: 0)
        glowDot(c, 0.5, 0.26, radius: 0.085, color: green, heat: 0)
        return
    }
    let radius: CGFloat = c.small ? 0.06 : 0.054
    let pitch: CGFloat = 0.146
    let rest = floor - line * c.weight / 2 - radius - 0.022
    for column in -1...1 { glowDot(c, 0.5 + CGFloat(column) * pitch, rest, radius: radius) }
    let second = rest - pitch * 0.87
    for column in [-0.5, 0.5] { glowDot(c, 0.5 + CGFloat(column) * pitch, second, radius: radius, heat: 0.55, level: 0.92) }
    glowDot(c, 0.5, second - pitch * 1.12, radius: radius, color: green, heat: 0.75)
}

/// The whole icon as a dot display: unlit dots all over, and lit ones making a tray with things falling in.
func drawMatrix(_ c: Canvas) {
    if c.small {
        drawTray(c)
        return
    }
    drawWarmth(c, at: 0.5, 0.66, reach: 0.5)
    let picture = [
        ".........",
        "...##....",
        "...##.G..",
        ".........",
        "..###....",
        "..####...",
        "#.####..#",
        "#.#####.#",
        "#########",
    ]
    let count = 9
    let pitch: CGFloat = 0.082
    let radius: CGFloat = 0.03
    let origin = 0.5 - CGFloat(count - 1) / 2 * pitch
    let ctx = c.ctx
    for (row, text) in picture.enumerated() {
        for (column, character) in text.enumerated() {
            let u = origin + CGFloat(column) * pitch, v = origin + CGFloat(row) * pitch
            switch character {
            case "#": glowDot(c, u, v, radius: radius, heat: row >= 6 ? 0.9 : 0.5, level: row < 3 ? 0.75 : 1)
            case "G": glowDot(c, u, v, radius: radius, color: green, heat: 0.7)
            default:
                let center = c.point(u, v), r = c.length(radius * 0.8)
                ctx.setFillColor(rgb(0xFFFFFF, 0.07))
                ctx.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
        }
    }
}

let designs: [(name: String, draw: (Canvas) -> Void)] = [
    ("tray", drawTray), ("cards", drawCards), ("arrow", drawArrow), ("dip", drawDip), ("matrix", drawMatrix),
]

// MARK: Pictures and files

func render(_ design: (Canvas) -> Void, pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let canvas = Canvas(ctx: ctx, side: CGFloat(pixels))
    drawBackground(canvas)
    design(canvas)
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try png.write(to: url) } catch { print("could not write \(url.path): \(error.localizedDescription)"); exit(1) }
}

/// Every design at the sizes people meet an icon in, on a light and a dark background. `zoom` draws each pixel
/// that many times as large, to look closely at the small ones.
func contactSheet(sizes: [Int], zoom: Int) -> CGImage {
    let gap = 28, pad = 30, label = 26
    let cell = sizes.reduce(0) { $0 + $1 * zoom } + gap * (sizes.count - 1)
    let tallest = (sizes.max() ?? 0) * zoom
    let panel = cell + pad * 2
    let rowHeight = tallest + label + pad
    let width = panel * 2, height = rowHeight * designs.count + pad
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .none
    for (side, hex) in [UInt32(0xE9ECF2), UInt32(0x1E1F22)].enumerated() {
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: side * panel, y: 0, width: panel, height: height))
        for (row, design) in designs.enumerated() {
            let top = height - pad - row * rowHeight
            var x = side * panel + pad
            for size in sizes {
                let image = render(design.draw, pixels: size)
                // Bottoms in a line, as icons of different sizes sit in the Dock and in lists.
                ctx.draw(image, in: CGRect(x: x, y: top - label - tallest, width: size * zoom, height: size * zoom))
                x += size * zoom + gap
            }
            let text = NSAttributedString(string: design.name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: side == 0 ? NSColor.black : NSColor.white])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            text.draw(at: CGPoint(x: CGFloat(side * panel + pad), y: CGFloat(top - 18)))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    return ctx.makeImage()!
}

if let folder = option("--candidates") {
    let url = URL(fileURLWithPath: folder)
    for design in designs {
        for size in [1024, 64, 32, 16] {
            write(render(design.draw, pixels: size), to: url.appendingPathComponent("\(design.name)-\(size).png"))
        }
    }
    write(contactSheet(sizes: [256, 64, 32, 16], zoom: 1), to: url.appendingPathComponent("contact-sheet.png"))
    write(contactSheet(sizes: [64, 32, 16], zoom: 6), to: url.appendingPathComponent("contact-sheet-small-sizes-6x.png"))
    print("wrote \(designs.count) designs and two contact sheets to \(url.path)")
    exit(0)
}

let chosen = option("--variant") ?? "tray"
guard let design = designs.first(where: { $0.name == chosen }) else {
    print("no such design: \(chosen). There are: \(designs.map(\.name).joined(separator: ", "))")
    exit(1)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? FileManager.default.removeItem(at: iconset)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in sizes {
    write(render(design.draw, pixels: size), to: iconset.appendingPathComponent("\(name).png"))
}
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let icns = outDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
do { try iconutil.run() } catch { print("could not run iconutil: \(error.localizedDescription)"); exit(1) }
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
// The picture the README shows, in docs beside the output folder.
let preview = outDir.deletingLastPathComponent().appendingPathComponent("docs/icon.png")
write(render(design.draw, pixels: 512), to: preview)
print("wrote \(icns.path) and \(preview.path) (\(design.name))")
