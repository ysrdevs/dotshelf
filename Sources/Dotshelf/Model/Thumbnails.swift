import AppKit
import QuickLookThumbnailing

/// Small pictures of items: a real preview where macOS can make one, the file's icon until then, and a
/// drawn card for text and links.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()

    /// The longest side asked for, in points. Tiles and piles scale it down.
    nonisolated static let side: CGFloat = 128

    private let cache = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage) -> Void]] = [:]

    private func key(_ item: ShelfItem) -> String {
        "\(item.id.uuidString)|\(item.path ?? "")|\(item.text?.hashValue ?? 0)"
    }

    /// The best picture there is right now. Never waits.
    func quick(_ item: ShelfItem) -> NSImage {
        if let cached = cache.object(forKey: key(item) as NSString) { return cached }
        switch item.kind {
        case .text:
            return remember(Self.card(text: item.text ?? "", accent: Look.accent), item)
        case .link:
            return remember(Self.card(link: item.linkURL, title: item.title, accent: Look.accent), item)
        case .file:
            guard let url = item.fileURL else { return Self.missing }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: Self.side, height: Self.side)
            return icon
        }
    }

    /// Asks for a real preview of a file. `done` is called on the main thread if one could be made.
    func preview(_ item: ShelfItem, scale: CGFloat, done: @escaping (NSImage) -> Void) {
        guard item.kind == .file, let url = item.fileURL else { return }
        let key = key(item)
        if let cached = cache.object(forKey: key as NSString) { done(cached); return }
        if waiting[key] != nil { waiting[key]?.append(done); return }
        waiting[key] = [done]
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: Self.side, height: Self.side), scale: max(scale, 1), representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation.map { NSImage(cgImage: $0.cgImage, size: CGSize(width: CGFloat($0.cgImage.width) / request.scale, height: CGFloat($0.cgImage.height) / request.scale)) }
            DispatchQueue.main.async {
                let callbacks = self.waiting.removeValue(forKey: key) ?? []
                guard let image else { return }
                self.cache.setObject(image, forKey: key as NSString)
                callbacks.forEach { $0(image) }
            }
        }
    }

    /// True once a real preview of the item is in hand.
    func hasPreview(_ item: ShelfItem) -> Bool {
        cache.object(forKey: key(item) as NSString) != nil
    }

    func forget(_ item: ShelfItem) {
        cache.removeObject(forKey: key(item) as NSString)
    }

    /// Cards are drawn in the accent, so a new accent draws them again.
    func forgetCards() {
        cache.removeAllObjects()
    }

    private func remember(_ image: NSImage, _ item: ShelfItem) -> NSImage {
        cache.setObject(image, forKey: key(item) as NSString)
        return image
    }

    // MARK: Drawn cards

    private static let cardSize = CGSize(width: 104, height: 128)

    private static func draw(_ body: @escaping (CGRect) -> Void) -> NSImage {
        NSImage(size: cardSize, flipped: true) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
            Look.tile.ns().setFill()
            shape.fill()
            NSColor.white.withAlphaComponent(0.10).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            body(rect)
            return true
        }
    }

    /// A page with the first lines of a text on it, and a row of lit dots as its heading.
    static func card(text: String, accent: RGB) -> NSImage {
        draw { rect in
            dotRule(in: rect, accent: accent, lit: 5)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            style.lineSpacing = 1.5
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5, weight: .regular), .foregroundColor: Look.label.ns(0.86), .paragraphStyle: style]
            NSGraphicsContext.current?.saveGraphicsState()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: rect.height - 9)).addClip()
            (String(words) as NSString).draw(with: CGRect(x: 11, y: 27, width: rect.width - 22, height: 200), options: [.usesLineFragmentOrigin], attributes: attributes)
            NSGraphicsContext.current?.restoreGraphicsState()
        }
    }

    /// A card for a link: its site in the accent, its title or address under it.
    static func card(link: URL?, title: String?, accent: RGB) -> NSImage {
        draw { rect in
            dotRule(in: rect, accent: accent, lit: 11)
            let host = (link?.host ?? "link").replacingOccurrences(of: "www.", with: "")
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byCharWrapping
            (host as NSString).draw(with: CGRect(x: 11, y: 28, width: rect.width - 22, height: 30), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: accent.ns(), .paragraphStyle: style])
            let rest = title ?? link.map { $0.path.isEmpty || $0.path == "/" ? "" : $0.path } ?? ""
            let wrap = NSMutableParagraphStyle()
            wrap.lineBreakMode = .byWordWrapping
            wrap.lineSpacing = 1.5
            NSGraphicsContext.current?.saveGraphicsState()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: rect.height - 9)).addClip()
            (rest as NSString).draw(with: CGRect(x: 11, y: 62, width: rect.width - 22, height: 200), options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: Look.secondary.ns(), .paragraphStyle: wrap])
            NSGraphicsContext.current?.restoreGraphicsState()
        }
    }

    /// A row of dots across the top of a card, the first `lit` of them in the accent.
    private static func dotRule(in rect: CGRect, accent: RGB, lit: Int) {
        let pitch: CGFloat = 5
        let count = Int((rect.width - 22) / pitch)
        for index in 0..<count {
            (index < lit ? accent.ns() : NSColor.white.withAlphaComponent(0.10)).setFill()
            NSBezierPath(ovalIn: CGRect(x: 11 + CGFloat(index) * pitch, y: 12, width: 3, height: 3)).fill()
        }
    }

    /// What stands in for a file that is gone.
    static let missing: NSImage = {
        let image = NSWorkspace.shared.icon(for: .data)
        image.size = NSSize(width: side, height: side)
        return image
    }()
}
