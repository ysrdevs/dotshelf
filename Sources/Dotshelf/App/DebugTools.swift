import AppKit

/// Ways to look at the app and check it without touching it by hand: pictures of made-up shelves written to
/// files, and checks that run inside the app and print what they found.
///
///     DOTSHELF_HOME=<scratch> DOTSHELF_SCALE=2 DOTSHELF_STILL=1 DOTSHELF_DEMO=pile DOTSHELF_CAPTURE=out.png Dotshelf
///     DOTSHELF_HOME=<scratch> Dotshelf --self-test shelf
///
/// Both refuse to run without DOTSHELF_HOME, so they can never write into the real shelves.
@MainActor
enum DebugTools {
    /// True when this run is a capture or a check, not the app proper.
    static func runIfAsked() -> Bool {
        if UpdateDebug.runIfAsked() { return true }
        if SettingsDebug.runIfAsked() { return true }
        let arguments = CommandLine.arguments
        let wantsTest = arguments.firstIndex(of: "--self-test").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let capture = App.environment["DOTSHELF_CAPTURE"]
        guard wantsTest != nil || capture != nil else { return false }
        guard App.scratchHome != nil else {
            print("Set DOTSHELF_HOME to a scratch folder first.")
            exit(2)
        }
        if let wantsTest {
            Task { @MainActor in
                let failed = await SelfTest.run(wantsTest)
                exit(failed == 0 ? 0 : 1)
            }
        } else if let capture {
            DispatchQueue.main.async { captureDemo(to: capture) }
        }
        return true
    }

    // MARK: Pictures

    /// A shelf for a picture: `DOTSHELF_DEMO` says which.
    static func demoShelf(_ name: String) -> Shelf {
        let all = Demo.items()
        var shelf = Shelf()
        switch name {
        case "empty", "hover-empty": break
        case "one": shelf.items = [all[0]]
        case "text": shelf.items = [all[7]]
        case "link": shelf.items = [all[8]]
        case "grid", "grid-selected":
            shelf.items = all
            shelf.expanded = true
        case "grid-few":
            shelf.items = Array(all.prefix(4))
            shelf.expanded = true
        case "pinned":
            shelf.items = Array(all.prefix(3))
            shelf.pinned = true
        default: shelf.items = Array(all.prefix(5))
        }
        return shelf
    }

    private static func captureDemo(to path: String) {
        let name = App.environment["DOTSHELF_DEMO"] ?? "pile"
        if name.hasPrefix("notch") || name.hasPrefix("tab") {
            captureNotch(name, to: path)
            return
        }
        let shelf = ShelfStore.shared.open(items: demoShelf(name).items)
        if demoShelf(name).expanded { ShelfStore.shared.setExpanded(true, shelf.id) }
        if demoShelf(name).pinned { ShelfStore.shared.setPinned(true, shelf.id) }
        let controller = ShelfController(shelf: ShelfStore.shared.shelf(shelf.id)!)
        // Off every screen: the picture comes from the view, and nothing flashes up in front of anyone.
        controller.panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        controller.panel.orderFrontRegardless()
        controller.refresh()
        if name.hasPrefix("hover") || name == "hover" { controller.view.debugHover(true) }
        if name == "grid-selected" { controller.view.grid.select(Set(controller.shelf.items.prefix(2).map(\.id))) }
        let wait = Double(App.environment["DOTSHELF_CAPTURE_DELAY"] ?? "") ?? 1.2
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            controller.view.layoutSubtreeIfNeeded()
            let plain = App.environment["DOTSHELF_BACKDROP"] == "none"
            let ok = Capture.write(controller.view, to: path, backdrop: plain ? nil : .desk)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }

    /// The tray at the top of a screen, on a made-up screen far from the real ones. "notch-…" is a MacBook's
    /// notch, "tab-…" the tab of a screen without one; then rest, held, lip, open, empty or hover.
    private static func captureNotch(_ name: String, to path: String) {
        let real = name.hasPrefix("notch")
        let what = name.split(separator: "-").dropFirst().joined(separator: "-")
        let screen = CGRect(x: -30_000, y: -30_000, width: 1512, height: 982)
        let place = NotchPlace(top: CGPoint(x: screen.midX, y: screen.maxY), width: real ? 190 : NotchPlace.tabWidth, clear: real ? 32 : 0, isReal: real, screen: screen)
        if !["rest", "empty", "hover", "lip-empty"].contains(what) {
            ShelfStore.shared.add(Array(Demo.items().prefix(what == "open-many" ? 9 : 3)), to: ShelfStore.shared.notch.id)
        }
        let controller = NotchController(place: place)
        switch what {
        case "lip", "lip-empty": controller.debugShow(.lip, armed: true)
        case "open", "open-many", "empty": controller.debugShow(.open, armed: false)
        case "hover":
            controller.debugShow(.open, armed: true)
            controller.view.debugHover(true)
        default: controller.debugShow(.rest, armed: false)
        }
        let wait = Double(App.environment["DOTSHELF_CAPTURE_DELAY"] ?? "") ?? 1.2
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            controller.debugView.layoutSubtreeIfNeeded()
            let ok = Capture.writeTray(controller.debugView, place: place, to: path)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }
}

/// Pictures of views, taken from the views themselves. Nothing here looks at the screen.
@MainActor
enum Capture {
    enum Backdrop { case desk, light }

    /// The view as a bitmap at the capture scale.
    static func image(of view: NSView) -> CGImage? {
        let scale = Look.fixedScale ?? 2
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// Writes the view as a PNG: on its own, or set on a backdrop with the shadow a window would have.
    static func write(_ view: NSView, to path: String, backdrop: Backdrop?, margin: CGFloat = 56) -> Bool {
        guard let image = image(of: view) else { return false }
        let scale = Look.fixedScale ?? 2
        var result = image
        if let backdrop {
            let size = CGSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
            guard let composed = Dots.bitmap(size: size, scale: scale, { context in
                Capture.draw(backdrop, in: context, size: size)
                let rect = CGRect(x: margin, y: margin, width: view.bounds.width, height: view.bounds.height)
                let shape = CGPath(roundedRect: rect, cornerWidth: Look.cardRadius, cornerHeight: Look.cardRadius, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale, color: NSColor.black.withAlphaComponent(0.5).cgColor)
                context.setFillColor(Look.card.cg())
                context.addPath(shape)
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(shape)
                context.clip()
                // The bitmap's first row is the top of the view; this context counts downwards too.
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
            }) else { return false }
            result = composed
        }
        let rep = NSBitmapImageRep(cgImage: result)
        rep.size = CGSize(width: CGFloat(result.width) / scale, height: CGFloat(result.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// The tray as it sits at the top of a screen: a strip of made-up desktop with a menu bar, the notch cut
    /// out of it when there is one, and the tray's own picture hung from the top edge.
    static func writeTray(_ view: NSView, place: NotchPlace, to path: String, size: CGSize = CGSize(width: 760, height: 300)) -> Bool {
        guard let image = image(of: view) else { return false }
        let scale = Look.fixedScale ?? 2
        let bar: CGFloat = place.isReal ? place.clear : 25
        guard let composed = Dots.bitmap(size: size, scale: scale, { context in
            Capture.draw(.desk, in: context, size: size)
            context.setFillColor(RGB.white.cg(0.16))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: bar))
            // A few made-up menu titles and status marks, so it reads as a menu bar.
            // Only the ones that are clear of the tray: half a title would read as a mistake in the picture.
            let tray = CGRect(x: size.width / 2 - view.bounds.width / 2, y: 0, width: view.bounds.width, height: view.bounds.height).insetBy(dx: -12, dy: 0)
            context.setFillColor(RGB.white.cg(0.75))
            for (index, width) in [14.0, 46, 28, 30, 34, 44].enumerated() {
                let title = CGRect(x: 18 + [0.0, 30, 92, 136, 182, 232][index], y: bar / 2 - 3.5, width: width, height: 7)
                guard !title.intersects(tray) else { continue }
                context.addPath(CGPath(roundedRect: title, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
            }
            for index in 0..<5 {
                let mark = CGRect(x: size.width - 30 - CGFloat(index) * 26, y: bar / 2 - 6, width: 12, height: 12)
                guard !mark.intersects(tray) else { continue }
                context.addEllipse(in: mark)
            }
            context.fillPath()
            if place.isReal {
                context.setFillColor(NSColor.black.cgColor)
                context.addPath(NotchGeometry.outline(width: place.width, height: place.clear, centre: size.width / 2))
                context.fillPath()
            }
            let rect = CGRect(x: size.width / 2 - view.bounds.width / 2, y: 0, width: view.bounds.width, height: view.bounds.height)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        }) else { return false }
        let rep = NSBitmapImageRep(cgImage: composed)
        rep.size = size
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// A backdrop that stands in for a desktop: nobody's real one.
    static func draw(_ backdrop: Backdrop, in context: CGContext, size: CGSize) {
        let colors: [UInt32] = backdrop == .desk ? [0x2B3A67, 0x4A3F78, 0x8A4F7D] : [0xE9ECF2, 0xD9DEE8, 0xC9D0DE]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { RGB($0).cg() } as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}
