import AppKit
import UniformTypeIdentifiers

/// Turns what is on a pasteboard (a drag, the clipboard, a service) into shelf items.
///
/// Files stay where they are and are only referred to. Things that are not files yet (a picture dragged out of
/// a browser, a promised file from Photos or Mail) are written into the holding folder first.
@MainActor
enum Intake {
    /// The kinds of thing a shelf takes.
    static let types: [NSPasteboard.PasteboardType] = {
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .png, .tiff]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return types
    }()

    private static let promiseTypes: Set<String> = Set(NSFilePromiseReceiver.readableDraggedTypes)
    private static let urlName = NSPasteboard.PasteboardType("public.url-name")
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// True when the pasteboard holds something a shelf takes.
    static func accepts(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: types) != nil
    }

    /// How many things a drag is carrying, for the words on a shelf while it hovers.
    static func count(_ pasteboard: NSPasteboard) -> Int {
        max(pasteboard.pasteboardItems?.count ?? 0, accepts(pasteboard) ? 1 : 0)
    }

    /// Reads the pasteboard. What can be had at once is returned; promised files arrive later, one call of
    /// `later` each, on the main thread.
    static func read(_ pasteboard: NSPasteboard, later: @escaping (ShelfItem) -> Void = { _ in }) -> [ShelfItem] {
        var items: [ShelfItem] = []
        var promised = false
        for entry in pasteboard.pasteboardItems ?? [] {
            let types = Set(entry.types.map(\.rawValue))
            // A real file wins over everything else the same entry offers.
            if let text = entry.string(forType: .fileURL), let url = URL(string: text), url.isFileURL {
                items.append(.file(url))
            } else if !types.isDisjoint(with: promiseTypes) {
                promised = true
            } else if let picture = picture(in: entry) {
                items.append(picture)
            } else if let text = entry.string(forType: .URL), let url = URL(string: text), url.scheme != nil, !url.isFileURL {
                items.append(.link(url, title: entry.string(forType: urlName)))
            } else if let text = entry.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(item(forText: text))
            }
        }
        if promised {
            let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
            for receiver in receivers {
                let folder = ShelfStore.shared.holdingFolder()
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                    guard error == nil else { return }
                    DispatchQueue.main.async { later(.file(url, owned: true)) }
                }
            }
        }
        return items
    }

    /// Text that is nothing but a web address is a link; anything else is text.
    static func item(forText text: String) -> ShelfItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
            return .link(url, title: nil)
        }
        return .text(text)
    }

    /// A picture that came as bare data: written into the holding folder as a PNG.
    private static func picture(in entry: NSPasteboardItem) -> ShelfItem? {
        let data: Data
        if let png = entry.data(forType: .png) {
            data = png
        } else if let tiff = entry.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
            data = png
        } else {
            return nil
        }
        // Named after where it came from when the entry says so, as a browser's picture does.
        var name = "Image"
        if let text = entry.string(forType: .URL), let url = URL(string: text) {
            let last = url.deletingPathExtension().lastPathComponent
            if !last.isEmpty, last != "/" { name = last.removingPercentEncoding ?? last }
        }
        let url = ShelfStore.shared.holdingFolder().appendingPathComponent(clean(name)).appendingPathExtension("png")
        guard (try? data.write(to: url)) != nil else { return nil }
        return .file(url, owned: true)
    }

    /// A file name with nothing in it a file name may not have.
    static func clean(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(120))
    }
}
