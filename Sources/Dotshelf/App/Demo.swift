import AppKit

/// Made-up files and items for pictures and checks. Everything is written inside the scratch folder; nothing
/// of the user's is read.
@MainActor
enum Demo {
    static var folder: URL { App.home.appendingPathComponent("Demo", isDirectory: true) }

    /// Writes the demo files (once) and returns items for them, in a fixed order.
    static func items() -> [ShelfItem] {
        let folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var items: [ShelfItem] = []
        let pictures: [(String, (CGContext, CGSize) -> Void, CGSize)] = [
            ("Lighthouse at dusk.jpg", dusk, CGSize(width: 1200, height: 900)),
            ("Brand palette.png", palette, CGSize(width: 1000, height: 1000)),
            ("Poster draft.png", poster, CGSize(width: 900, height: 1200)),
        ]
        for (name, draw, size) in pictures {
            let url = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path), let image = Dots.bitmap(size: size, scale: 1, { draw($0, size) }) {
                let rep = NSBitmapImageRep(cgImage: image)
                let data = name.hasSuffix("jpg") ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) : rep.representation(using: .png, properties: [:])
                try? data?.write(to: url)
            }
            items.append(.file(url))
        }
        let report = folder.appendingPathComponent("Q3 report.pdf")
        if !FileManager.default.fileExists(atPath: report.path) { writeReport(to: report) }
        items.append(.file(report))
        let notes = folder.appendingPathComponent("Launch notes.txt")
        if !FileManager.default.fileExists(atPath: notes.path) {
            try? "Launch notes\n\nShip the icon set on Tuesday.\nAsk Mara about the second print run.\nBook the room for the walkthrough.\n".write(to: notes, atomically: true, encoding: .utf8)
        }
        items.append(.file(notes))
        let budget = folder.appendingPathComponent("Budget.csv")
        if !FileManager.default.fileExists(atPath: budget.path) {
            try? "Item,Cost\nPrinting,$1200\nVenue,$800\nCatering,$450\n".write(to: budget, atomically: true, encoding: .utf8)
        }
        items.append(.file(budget))
        let recordings = folder.appendingPathComponent("Field recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        items.append(.file(recordings))
        items.append(.text("Remember to send the proofs to Mara before Friday, and ask about the second print run."))
        items.append(.link(URL(string: "https://example.com/atlas/small-islands")!, title: "Atlas of small islands"))
        // Ids that stay the same from run to run, so a capture is the same picture every time.
        for index in items.indices {
            items[index].id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!
            items[index].added = Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 60)
        }
        return items
    }

    private static func fill(_ context: CGContext, _ size: CGSize, _ colors: [UInt32], from: CGPoint = CGPoint(x: 0.5, y: 0), to: CGPoint = CGPoint(x: 0.5, y: 1)) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { RGB($0).cg() } as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: CGPoint(x: from.x * size.width, y: from.y * size.height), end: CGPoint(x: to.x * size.width, y: to.y * size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func dusk(_ context: CGContext, _ size: CGSize) {
        fill(context, size, [0x1B2A52, 0x5B4B8A, 0xE9836B, 0xF7C873])
        context.setFillColor(RGB(0xFFE9B0).cg(0.95))
        context.fillEllipse(in: CGRect(x: size.width * 0.62, y: size.height * 0.52, width: size.width * 0.13, height: size.width * 0.13))
        // Sea, headland, and a lighthouse on it.
        context.setFillColor(RGB(0x23305C).cg())
        context.fill(CGRect(x: 0, y: size.height * 0.72, width: size.width, height: size.height * 0.28))
        context.setFillColor(RGB(0x121A36).cg())
        context.move(to: CGPoint(x: 0, y: size.height))
        context.addLine(to: CGPoint(x: 0, y: size.height * 0.70))
        context.addCurve(to: CGPoint(x: size.width * 0.55, y: size.height * 0.80), control1: CGPoint(x: size.width * 0.2, y: size.height * 0.60), control2: CGPoint(x: size.width * 0.38, y: size.height * 0.66))
        context.addLine(to: CGPoint(x: size.width * 0.62, y: size.height))
        context.closePath()
        context.fillPath()
        context.setFillColor(RGB(0xF4F1EA).cg())
        context.move(to: CGPoint(x: size.width * 0.235, y: size.height * 0.66))
        context.addLine(to: CGPoint(x: size.width * 0.25, y: size.height * 0.40))
        context.addLine(to: CGPoint(x: size.width * 0.29, y: size.height * 0.40))
        context.addLine(to: CGPoint(x: size.width * 0.305, y: size.height * 0.66))
        context.closePath()
        context.fillPath()
        context.setFillColor(RGB(0xD9483B).cg())
        context.fill(CGRect(x: size.width * 0.243, y: size.height * 0.50, width: size.width * 0.054, height: size.height * 0.05))
        context.setFillColor(RGB(0xFFE9B0).cg())
        context.fill(CGRect(x: size.width * 0.252, y: size.height * 0.355, width: size.width * 0.036, height: size.height * 0.045))
    }

    private static func palette(_ context: CGContext, _ size: CGSize) {
        context.setFillColor(RGB(0xF3EFE7).cg())
        context.fill(CGRect(origin: .zero, size: size))
        let colors: [UInt32] = [0xFFB02E, 0xF4609F, 0x4C9BFF, 0x45D97A, 0x1B2A52, 0xE9836B]
        let side = size.width * 0.26
        for (index, color) in colors.enumerated() {
            let x = size.width * 0.08 + CGFloat(index % 3) * (side + size.width * 0.03)
            let y = size.height * 0.2 + CGFloat(index / 3) * (side + size.width * 0.03)
            context.setFillColor(RGB(color).cg())
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: side, height: side), cornerWidth: side * 0.16, cornerHeight: side * 0.16, transform: nil))
            context.fillPath()
        }
    }

    private static func poster(_ context: CGContext, _ size: CGSize) {
        fill(context, size, [0x14151A, 0x23262F])
        context.setFillColor(RGB(0xFFB02E).cg())
        let pitch = size.width / 18
        for row in 0..<24 {
            for column in 0..<18 {
                let distance = hypot(Double(column) - 8.5, Double(row) - 9)
                guard distance < 7.2, distance > 3.2 || (row + column) % 2 == 0 else { continue }
                context.fillEllipse(in: CGRect(x: CGFloat(column) * pitch + pitch * 0.2, y: CGFloat(row) * pitch + pitch * 0.2, width: pitch * 0.6, height: pitch * 0.6))
            }
        }
        context.setFillColor(RGB(0xF2F3F5).cg())
        context.fill(CGRect(x: size.width * 0.1, y: size.height * 0.84, width: size.width * 0.5, height: size.height * 0.022))
        context.fill(CGRect(x: size.width * 0.1, y: size.height * 0.88, width: size.width * 0.32, height: size.height * 0.014))
    }

    private static func writeReport(to url: URL) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(box)
        context.setFillColor(RGB(0x1B2A52).cg())
        context.fill(CGRect(x: 56, y: 690, width: 300, height: 26))
        context.setFillColor(RGB(0xFFB02E).cg())
        context.fill(CGRect(x: 56, y: 668, width: 120, height: 8))
        context.setFillColor(RGB(0xC9CCD3).cg())
        for line in 0..<16 {
            context.fill(CGRect(x: 56, y: 620 - CGFloat(line) * 22, width: line % 5 == 4 ? 300 : 500, height: 7))
        }
        // A small bar chart at the foot of the page.
        for (index, height) in [60.0, 96, 78, 132, 110].enumerated() {
            context.setFillColor(RGB(index == 3 ? 0xFFB02E : 0x4C9BFF).cg())
            context.fill(CGRect(x: 56 + CGFloat(index) * 52, y: 90, width: 36, height: height))
        }
        context.endPDFPage()
        context.closePDF()
    }
}
