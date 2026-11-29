import AppKit
import UniformTypeIdentifiers

/// Things a shelf can do to its items beyond holding them.
///
/// This file is the menu and what happens on the shelf. The work itself is in `ActionEngine`, and
/// `ActionRunner` takes it off the main thread.
///
/// The rules every action keeps:
/// - The files a shelf points at are never changed or deleted, except by Rename, Move and Trash, which say so.
/// - What an action makes (a zip, a converted picture, a PDF) is a new file the app holds. It takes the place
///   on the shelf of what it was made from; the originals stay on disk, and Undo puts them back on the shelf.
///   With Option held when the action is chosen, the originals stay on the shelf too.
/// - A file that was moved leaves the shelf, as one dragged out does; on a shelf that keeps its items it
///   stays and follows the file to its new place.
@MainActor
enum Actions {
    /// Where recognized text is copied. A check uses a pasteboard of its own.
    static var clipboard: NSPasteboard = .general

    private static var keepsOriginals: Bool { NSEvent.modifierFlags.contains(.option) }
    private static let keepTip = "Hold Option to keep the originals on the shelf as well"

    // MARK: The menu

    /// What a set of items is made of, found by looking at kinds only: no file is opened to build a menu.
    struct Fit {
        var all: [ShelfItem]
        /// Files and folders that are where they should be.
        var files: [ShelfItem] = []
        /// Pictures macOS can read.
        var images: [ShelfItem] = []
        var pdfs: [ShelfItem] = []
        /// Pictures and PDFs, in shelf order.
        var pages: [ShelfItem] = []
        var links: [ShelfItem] = []
        private var folders = 0
        var imageTypes: [UUID: String] = [:]
        private(set) var allArchives = true

        init(_ items: [ShelfItem]) {
            all = items
            for item in items {
                if item.kind == .link { links.append(item) }
                guard item.kind == .file, let url = item.fileURL else { continue }
                files.append(item)
                let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true, values?.isPackage != true { folders += 1 }
                let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
                if type?.conforms(to: .zip) != true { allArchives = false }
                guard values?.isDirectory != true, let type else { continue }
                if type.conforms(to: .pdf) {
                    pdfs.append(item)
                    pages.append(item)
                } else if type.conforms(to: .image), ActionEngine.readableImageTypes.contains(type.identifier) {
                    images.append(item)
                    pages.append(item)
                    imageTypes[item.id] = type.identifier
                }
            }
        }

        /// "Convert to" when the entry is about everything chosen; when it is about some of it, a title that
        /// says which: "Convert Image to", "Convert 3 Images to". The title has "#" where that goes, and the
        /// words for several have "%" where the number goes.
        func title(_ pattern: String, _ part: [ShelfItem], _ one: String, _ many: String) -> String {
            let which = part.count == all.count ? "" : (part.count == 1 ? one : many.replacingOccurrences(of: "%", with: "\(part.count)"))
            return pattern.replacingOccurrences(of: " #", with: which.isEmpty ? "" : " " + which)
        }

        /// What the files are called in a title about some of them: one "File" or "Folder"; several "Files",
        /// "Folders", or "Items" when they are both.
        var fileWord: String { folders == 1 ? "Folder" : "File" }
        var fileWords: String { folders == 0 ? "% Files" : (folders == files.count ? "% Folders" : "% Items") }
    }

    /// The menu entries that fit these items.
    static func entries(for items: [ShelfItem], on controller: ShelfController) -> [NSMenuItem] {
        let fit = Fit(items)
        let groups = [sending(fit, controller), filing(fit, controller), making(fit, controller)]
        return groups.filter { !$0.isEmpty }.flatMap { [NSMenuItem.separator()] + $0 }
    }

    private static func entry(_ title: String, _ symbol: String?, tip: String? = nil, _ controller: ShelfController, _ run: @escaping (ShelfController) -> Void) -> ActionItem {
        let item = ActionItem(title, symbol: symbol) { [weak controller] in
            guard let controller else { return }
            run(controller)
        }
        item.toolTip = tip
        return item
    }

    /// Share and AirDrop.
    private static func sending(_ fit: Fit, _ controller: ShelfController) -> [NSMenuItem] {
        let things = shareable(fit.all)
        guard !things.isEmpty else { return [] }
        var entries: [NSMenuItem] = []
        // The picker must outlive the menu it made an entry for.
        let picker = NSSharingServicePicker(items: things)
        sharePicker = picker
        let share = picker.standardShareMenuItem
        share.title = "Share"
        share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        entries.append(share)
        if !fit.files.isEmpty || !fit.links.isEmpty {
            let sendable = shareable(fit.files + fit.links)
            // The system's own picture for AirDrop is a blue tile, which among one-colour symbols looks like a stray.
            entries.append(entry("AirDrop", "dot.radiowaves.left.and.right", tip: "Send to a device nearby", controller) { airDrop(sendable, on: $0) })
        }
        return entries
    }

    private static var sharePicker: NSSharingServicePicker?

    static func shareable(_ items: [ShelfItem]) -> [Any] {
        items.compactMap { item in
            switch item.kind {
            case .file: return item.fileURL
            case .text: return item.text
            case .link: return item.linkURL
            }
        }
    }

    static func airDrop(_ things: [Any], on controller: ShelfController) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: things) else {
            controller.view.flash("CAN'T")
            ActionRunner.beep()
            return
        }
        service.perform(withItems: things)
    }

    /// Where files go: copying, moving, renaming, the Trash.
    private static func filing(_ fit: Fit, _ controller: ShelfController) -> [NSMenuItem] {
        let files = fit.files
        guard !files.isEmpty else { return [] }
        var entries: [NSMenuItem] = []
        let favourites = Preferences.shared.favouriteFolders
        let moveTip = "The files leave the shelf. Hold Option to keep them on it"
        if favourites.isEmpty {
            entries.append(entry(fit.title("Copy # to…", files, fit.fileWord, fit.fileWords), "doc.on.doc", controller) { chooseFolder(for: files, moving: false, on: $0) })
            entries.append(entry(fit.title("Move # to…", files, fit.fileWord, fit.fileWords), "folder", tip: moveTip, controller) { chooseFolder(for: files, moving: true, on: $0) })
        } else {
            func places(moving: Bool) -> [NSMenuItem] {
                var places: [NSMenuItem] = favourites.map { path in
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    return entry((path as NSString).lastPathComponent, "folder", tip: (path as NSString).abbreviatingWithTildeInPath, controller) {
                        if moving { move(files, to: folder, on: $0, keepOnShelf: keepsOriginals ? true : nil) } else { copy(files, to: folder, on: $0) }
                    }
                }
                places.append(.separator())
                places.append(entry("Choose…", "ellipsis.circle", controller) { chooseFolder(for: files, moving: moving, on: $0) })
                return places
            }
            entries.append(ActionItem.submenu(fit.title("Copy # to", files, fit.fileWord, fit.fileWords), symbol: "doc.on.doc", places(moving: false)))
            let moveTo = ActionItem.submenu(fit.title("Move # to", files, fit.fileWord, fit.fileWords), symbol: "folder", places(moving: true))
            moveTo.toolTip = moveTip
            entries.append(moveTo)
        }
        if files.count > 1 {
            entries.append(entry("Rename \(files.count) Items…", "pencil.line", tip: "Give them one name and a number each, in shelf order", controller) { askRename(files, on: $0) })
        }
        entries.append(entry(fit.title("Move # to Trash", files, fit.fileWord, fit.fileWords), "trash", controller) { trash(files, on: $0) })
        return entries
    }

    /// What can be made of the items: archives, other pictures, PDFs, text.
    private static func making(_ fit: Fit, _ controller: ShelfController) -> [NSMenuItem] {
        var entries: [NSMenuItem] = []
        let files = fit.files, images = fit.images
        if !files.isEmpty, !fit.allArchives {
            entries.append(entry(fit.title("Compress #", files, fit.fileWord, fit.fileWords), "doc.zipper", tip: "Make a zip. \(keepTip)", controller) { compress(files, on: $0, keepOriginals: keepsOriginals) })
        }
        if !images.isEmpty {
            // The format chosen in Settings comes first.
            let chosen = Preferences.shared.imageFormat
            let formats = ([chosen] + ImageFormat.allCases.filter { $0 != chosen }).filter { format in
                ActionEngine.canWrite(format) && images.contains { fit.imageTypes[$0.id] != format.typeIdentifier }
            }
            entries.append(ActionItem.submenu(fit.title("Convert # to", images, "Image", "% Images"), symbol: "photo.on.rectangle.angled", formats.map { format in
                entry(format.title, nil, tip: keepTip, controller) { convert(images, to: format, on: $0, keepOriginals: keepsOriginals) }
            }))
            var sizes: [NSMenuItem] = [PictureResize.scale(0.5), .scale(0.25)].map { how in
                entry(resizeTitle(how), nil, tip: keepTip, controller) { resize(images, how, on: $0, keepOriginals: keepsOriginals) }
            }
            sizes.append(.separator())
            sizes.append(contentsOf: [2560, 1920, 1280, 640].map { PictureResize.fit($0) }.map { how in
                entry(resizeTitle(how), nil, tip: "The longer side becomes this long. Smaller pictures are left alone. \(keepTip)", controller) { resize(images, how, on: $0, keepOriginals: keepsOriginals) }
            })
            entries.append(ActionItem.submenu(fit.title("Resize #", images, "Image", "% Images"), symbol: "arrow.down.right.and.arrow.up.left", sizes))
            entries.append(entry(fit.title("Remove Metadata #", images, "from Image", "from % Images"), "eye.slash",
                                 tip: "A clean copy without place, date, camera or author. \(keepTip)", controller) { removeMetadata(images, on: $0, keepOriginals: keepsOriginals) })
            if images.count > 1 {
                entries.append(ActionItem.submenu(fit.title("Stitch #", images, "Image", "% Images"), symbol: "rectangle.split.2x1", [
                    entry("Side by Side", "rectangle.split.2x1", tip: keepTip, controller) { stitch(images, .sideBySide, on: $0, keepOriginals: keepsOriginals) },
                    entry("Stacked", "rectangle.split.1x2", tip: keepTip, controller) { stitch(images, .stacked, on: $0, keepOriginals: keepsOriginals) },
                ]))
            }
        }
        let pages = fit.pages
        // One PDF alone is a PDF already.
        if !images.isEmpty || fit.pdfs.count > 1 {
            entries.append(entry(fit.title("Make PDF #", pages, "from Image", "from % Items"), "doc.richtext",
                                 tip: "One PDF, a page for each picture, in shelf order. \(keepTip)", controller) { makePDF(pages, on: $0, keepOriginals: keepsOriginals) })
        }
        if !pages.isEmpty {
            entries.append(entry("Recognize Text", "text.viewfinder", tip: "Reads the text on this Mac, adds it to the shelf and copies it", controller) { recognizeText(pages, on: $0) })
        }
        return entries
    }

    static func resizeTitle(_ how: PictureResize) -> String {
        switch how {
        case .scale(let share): return "\(Int((share * 100).rounded()))%"
        case .fit(let limit): return "Fit Within \(limit) px"
        }
    }

    // MARK: Putting results on the shelf

    /// Puts what was made on the shelf where what it was made from is, and takes that away unless it is to
    /// stay. Taking away is one removal, so one Undo brings every original back.
    private static func place(_ made: [(from: [ShelfItem], result: ShelfItem)], on shelf: UUID, keepOriginals: Bool) {
        let store = ShelfStore.shared
        var gone = Set<UUID>()
        for entry in made {
            let ids = Set(entry.from.map(\.id))
            let items = store.shelf(shelf)?.items ?? []
            // In front of the first original when the originals go, so it lands exactly where that was;
            // after the last one when they stay.
            let position = keepOriginals ? items.lastIndex { ids.contains($0.id) }.map { $0 + 1 } : items.firstIndex { ids.contains($0.id) }
            store.add([entry.result], to: shelf, at: position)
            gone.formUnion(ids)
        }
        if !keepOriginals { store.remove(gone, from: shelf) }
    }

    private static func sources(_ items: [ShelfItem]) -> [(item: ShelfItem, url: URL)] {
        items.compactMap { item in item.fileURL.map { (item, $0) } }
    }

    /// An action that makes one new file from each file, a few at a time. `work` returns nil for a file there
    /// was nothing to do to, which then stays as it is.
    private static func each(_ items: [ShelfItem], on controller: ShelfController, busy: String, done: String, keepOriginals: Bool, then: (() -> Void)?,
                             work: @escaping @Sendable (_ source: URL, _ folder: URL) throws -> URL?) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        let folders = sources.map { _ in ShelfStore.shared.holdingFolder() }
        let shelf = controller.shelfID
        ActionRunner.run(on: controller, saying: busy, work: { say in
            let counter = Counter()
            return ActionEngine.parallel(urls.count) { index -> Result<URL?, Error> in
                let result = Result { try work(urls[index], folders[index]) }
                let finished = counter.next()
                if urls.count > 1 { say(progress(finished, of: urls.count)) }
                return result
            }
        }, finish: { outcome in
            defer { then?() }
            guard case .success(let results) = outcome else { return .failed }
            var made: [(from: [ShelfItem], result: ShelfItem)] = []
            var failures = 0
            for (index, result) in results.enumerated() {
                if case .success(let url?) = result {
                    made.append(([sources[index].item], .file(url, owned: true)))
                } else {
                    // Nothing was made: the folder set aside for it is not needed.
                    try? FileManager.default.removeItem(at: folders[index])
                    if case .failure = result { failures += 1 }
                }
            }
            place(made, on: shelf, keepOriginals: keepOriginals)
            if made.isEmpty, failures == 0 { return ActionSaid(words: "NO NEED") }
            return .counted(done, failures: failures, of: results.count)
        })
    }

    /// An action that makes one new file from all the files together.
    private static func joined(_ items: [ShelfItem], on controller: ShelfController, busy: String, done: String, keepOriginals: Bool, then: (() -> Void)?,
                               work: @escaping @Sendable (_ sources: [URL], _ folder: URL, _ say: @escaping @Sendable (String) -> Void) throws -> URL) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        let folder = ShelfStore.shared.holdingFolder()
        let shelf = controller.shelfID
        ActionRunner.run(on: controller, saying: busy, work: { say in try work(urls, folder, say) }, finish: { outcome in
            defer { then?() }
            guard case .success(let url) = outcome else {
                try? FileManager.default.removeItem(at: folder)
                return .failed
            }
            place([(sources.map(\.item), .file(url, owned: true))], on: shelf, keepOriginals: keepOriginals)
            return ActionSaid(words: done)
        })
    }

    /// "3 OF 12" while it fits the display, "30/120" when it does not.
    nonisolated static func progress(_ finished: Int, of count: Int) -> String {
        [ "\(finished) OF \(count)", "\(finished)/\(count)" ].first { $0.count <= ActionSaid.room } ?? "\(finished)"
    }

    // MARK: Making things

    static func compress(_ items: [ShelfItem], on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        joined(items, on: controller, busy: "ZIPPING", done: "ZIPPED", keepOriginals: keepOriginals, then: then) { sources, folder, say in
            // A big archive says how far along it is. A small one is done before the first number could be read.
            let began = Date()
            return try ActionEngine.zip(sources, into: folder) { percent in
                if percent < 100, Date().timeIntervalSince(began) > 0.4 { say("ZIP \(percent)%") }
            }
        }
    }

    static func convert(_ items: [ShelfItem], to format: ImageFormat, on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        let quality = Preferences.shared.imageQuality
        each(items, on: controller, busy: "TO \(format.title)", done: "DONE", keepOriginals: keepOriginals, then: then) {
            try ActionEngine.convert($0, to: format, quality: quality, into: $1)
        }
    }

    static func resize(_ items: [ShelfItem], _ how: PictureResize, on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        let quality = Preferences.shared.imageQuality
        each(items, on: controller, busy: "RESIZING", done: "RESIZED", keepOriginals: keepOriginals, then: then) {
            try ActionEngine.resize($0, how, quality: quality, into: $1)
        }
    }

    static func removeMetadata(_ items: [ShelfItem], on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        // A clean copy should not be a visibly worse one, whatever is set for converting.
        let quality = max(Preferences.shared.imageQuality, 0.9)
        each(items, on: controller, busy: "CLEANING", done: "CLEANED", keepOriginals: keepOriginals, then: then) {
            try ActionEngine.removeMetadata($0, quality: quality, into: $1)
        }
    }

    static func stitch(_ items: [ShelfItem], _ direction: StitchDirection, on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        joined(items, on: controller, busy: "JOINING", done: "STITCHED", keepOriginals: keepOriginals, then: then) { sources, folder, _ in try ActionEngine.stitch(sources, direction, into: folder) }
    }

    static func makePDF(_ items: [ShelfItem], on controller: ShelfController, keepOriginals: Bool = false, then: (() -> Void)? = nil) {
        joined(items, on: controller, busy: "MAKING", done: "PDF MADE", keepOriginals: keepOriginals, then: then) { sources, folder, _ in try ActionEngine.makePDF(sources, into: folder) }
    }

    /// Reads the text in pictures and PDFs. The text becomes an item of its own, after what it was read from,
    /// and is copied.
    static func recognizeText(_ items: [ShelfItem], on controller: ShelfController, then: (() -> Void)? = nil) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        let shelf = controller.shelfID
        ActionRunner.run(on: controller, saying: "READING", work: { _ in try ActionEngine.recognizeText(in: urls) }, finish: { outcome in
            defer { then?() }
            guard case .success(let text) = outcome else { return .failed }
            guard !text.isEmpty else { return ActionSaid(words: "NO TEXT") }
            let ids = Set(sources.map(\.item.id))
            let position = (ShelfStore.shared.shelf(shelf)?.items ?? []).lastIndex { ids.contains($0.id) }.map { $0 + 1 }
            let added = ShelfStore.shared.add([.text(text)], to: shelf, at: position)
            clipboard.clearContents()
            clipboard.setString(text, forType: .string)
            return ActionSaid(words: added.isEmpty ? "COPIED" : "GOT TEXT")
        })
    }

    // MARK: Filing

    /// One thing at a time, in order, so names are given out in shelf order.
    nonisolated private static func oneByOne(_ urls: [URL], _ say: @escaping @Sendable (String) -> Void, _ work: (URL) throws -> URL?) -> [Result<URL?, Error>] {
        urls.enumerated().map { index, url in
            let result = Result { try work(url) }
            if urls.count > 1 { say(progress(index + 1, of: urls.count)) }
            return result
        }
    }

    static func copy(_ items: [ShelfItem], to folder: URL, on controller: ShelfController, then: (() -> Void)? = nil) {
        let urls = sources(items).map(\.url)
        guard !urls.isEmpty else {
            then?()
            return
        }
        ActionRunner.run(on: controller, saying: "COPYING", work: { say in
            oneByOne(urls, say) { try ActionEngine.copy($0, to: folder) }
        }, finish: { outcome in
            defer { then?() }
            guard case .success(let results) = outcome else { return .failed }
            return .counted("COPIED", failures: results.filter { (try? $0.get()) == nil }.count, of: results.count)
        })
    }

    /// Moves the files. They leave the shelf, as files dragged out of it do, and Undo puts them back, pointing
    /// at where they are now. `keepOnShelf` nil goes by the shelf and the settings: a shelf that keeps its
    /// items keeps these, following them to their new place.
    static func move(_ items: [ShelfItem], to folder: URL, on controller: ShelfController, keepOnShelf: Bool? = nil, then: (() -> Void)? = nil) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        ActionRunner.run(on: controller, saying: "MOVING", work: { say in
            oneByOne(urls, say) { try ActionEngine.move($0, to: folder) }
        }, finish: { [weak controller] outcome in
            defer { then?() }
            guard case .success(let results) = outcome, let controller else { return .failed }
            var moved = Set<UUID>()
            for (source, result) in zip(sources, results) {
                guard case .success(let url?) = result else { continue }
                follow(source.item, to: url, on: controller.shelfID)
                moved.insert(source.item.id)
            }
            let keep = keepOnShelf ?? (controller.shelf.pinned || Preferences.shared.keepAfterDragOut)
            if !keep, !moved.isEmpty {
                ShelfStore.shared.remove(moved, from: controller.shelfID)
                closeIfEmptied(controller)
            }
            return .counted("MOVED", failures: results.count - moved.count, of: results.count)
        })
    }

    /// Renames the files to `base` and a number each, in order. All or none.
    static func rename(_ items: [ShelfItem], base: String, on controller: ShelfController, then: (() -> Void)? = nil) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        let shelf = controller.shelfID
        ActionRunner.run(on: controller, saying: "RENAMING", work: { _ in try ActionEngine.rename(urls, base: base) }, finish: { outcome in
            defer { then?() }
            guard case .success(let renamed) = outcome else { return .failed }
            for (source, url) in zip(sources, renamed) { follow(source.item, to: url, on: shelf) }
            return ActionSaid(words: "RENAMED")
        })
    }

    /// Moves the files to the Trash. They leave the shelf, and not by a removal Undo would bring back: there
    /// would be nothing where they pointed.
    static func trash(_ items: [ShelfItem], on controller: ShelfController, then: (() -> Void)? = nil) {
        let sources = sources(items)
        guard !sources.isEmpty else {
            then?()
            return
        }
        let urls = sources.map(\.url)
        ActionRunner.run(on: controller, saying: "TRASHING", work: { say in
            oneByOne(urls, say) { try ActionEngine.trash($0) ?? $0 }
        }, finish: { [weak controller] outcome in
            defer { then?() }
            guard case .success(let results) = outcome, let controller else { return .failed }
            let gone = Set(zip(sources, results).filter { (try? $0.1.get()) != nil }.map(\.0.item.id))
            if !gone.isEmpty {
                ShelfStore.shared.remove(gone, from: controller.shelfID, undoable: false)
                closeIfEmptied(controller)
            }
            return .counted("TRASHED", failures: results.count - gone.count, of: results.count)
        })
    }

    /// Points an item at where its file is now, the way a rename on the shelf does.
    private static func follow(_ item: ShelfItem, to url: URL, on shelf: UUID) {
        guard url.standardizedFileURL.path != item.path else { return }
        // A held file that was moved out of the holding folder is the user's own from then on.
        let held = item.owned && url.standardizedFileURL.path.hasPrefix(ShelfStore.shared.holding.standardizedFileURL.path + "/")
        var moved = ShelfItem.file(url, owned: held)
        moved.id = item.id
        moved.added = item.added
        Thumbnails.shared.forget(item)
        ShelfStore.shared.replace(item.id, in: shelf, with: moved)
    }

    /// A shelf emptied by an action closes like one emptied by dragging, once its last word has been read.
    private static func closeIfEmptied(_ controller: ShelfController) {
        guard controller.shelf.isEmpty, !controller.shelf.pinned, Preferences.shared.closeWhenEmpty else { return }
        let id = controller.shelfID
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak controller] in
            guard let controller, controller.shelf.isEmpty, !controller.shelf.pinned, !ActionRunner.isBusy(id) else { return }
            ShelfManager.shared.close(id)
        }
    }

    // MARK: Asking

    /// Adds a folder to the favourites, once. Returns true when it was new.
    @discardableResult
    static func addFavourite(_ folder: URL) -> Bool {
        // Kept as the panel spells it; two spellings of one folder are still one folder.
        let same = folder.standardizedFileURL.path
        guard !Preferences.shared.favouriteFolders.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == same }) else { return false }
        Preferences.shared.favouriteFolders.append(folder.path)
        return true
    }

    /// Asks for a folder, then copies or moves the files there. A tick in the panel keeps the folder as a
    /// favourite, which the menu then offers directly.
    static func chooseFolder(for items: [ShelfItem], moving: Bool, on controller: ShelfController) {
        let keep = moving && keepsOriginals
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = moving ? "Move" : "Copy"
        panel.message = "Choose where to \(moving ? "move" : "copy") \(items.count == 1 ? "“\(items[0].name)”" : Words.items(items.count))"
        let remember = NSButton(checkboxWithTitle: "Add this folder to favourites", target: nil, action: nil)
        remember.toolTip = "Favourite folders are listed in the Copy to and Move to menus"
        remember.sizeToFit()
        let holder = NSView(frame: CGRect(x: 0, y: 0, width: remember.frame.width + 40, height: remember.frame.height + 20))
        remember.setFrameOrigin(CGPoint(x: 20, y: 10))
        holder.addSubview(remember)
        panel.accessoryView = holder
        panel.isAccessoryViewDisclosed = true
        // Above the shelves, which float over ordinary windows and would cover it.
        panel.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak controller] response in
            guard response == .OK, let folder = panel.url, let controller else { return }
            if remember.state == .on { addFavourite(folder) }
            if moving { move(items, to: folder, on: controller, keepOnShelf: keep ? true : nil) } else { copy(items, to: folder, on: controller) }
        }
    }

    /// Asks for the name the files are to share, then renames them.
    static func askRename(_ items: [ShelfItem], on controller: ShelfController) {
        let prompt = RenamePrompt(names: items.map(\.name))
        NSApp.activate(ignoringOtherApps: true)
        guard prompt.alert.runModal() == .alertFirstButtonReturn, !prompt.base.isEmpty else { return }
        rename(items, base: prompt.base, on: controller)
    }
}

/// The small window that asks for the name of a batch: a field, and under it the names the files will get.
@MainActor
final class RenamePrompt: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    private let field = NSTextField(string: "")
    private let preview = NSTextField(labelWithString: "")
    private let names: [String]

    var base: String { ActionEngine.clean(field.stringValue) }

    init(names: [String]) {
        self.names = names
        super.init()
        alert.messageText = "Rename \(names.count) Items"
        alert.informativeText = "Each gets this name and a number, in the order they have on the shelf."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let width: CGFloat = 228
        field.stringValue = ActionEngine.commonBase(names)
        field.placeholderString = "Name"
        field.delegate = self
        field.frame = CGRect(x: 0, y: 24, width: width, height: 22)
        preview.font = .systemFont(ofSize: 11)
        preview.textColor = .secondaryLabelColor
        preview.lineBreakMode = .byTruncatingMiddle
        // Under the field's own words: alerts are set from the left since macOS 26, about the middle before.
        if #available(macOS 26, *) {
            preview.frame = CGRect(x: 4, y: 0, width: width - 8, height: 16)
        } else {
            preview.alignment = .center
            preview.frame = CGRect(x: 0, y: 0, width: width, height: 16)
        }
        let holder = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 46))
        holder.addSubview(field)
        holder.addSubview(preview)
        alert.accessoryView = holder
        alert.window.initialFirstResponder = field
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    /// Shows the first and last names as they will be, and lets Rename be pressed only when there is a name.
    private func update() {
        let base = base
        alert.buttons.first?.isEnabled = !base.isEmpty
        guard !base.isEmpty, let first = names.first, let last = names.last else {
            preview.stringValue = " "
            return
        }
        let one = ActionEngine.join("\(base) 1", ActionEngine.split(first).ext)
        let end = ActionEngine.join("\(base) \(names.count)", ActionEngine.split(last).ext)
        preview.stringValue = names.count > 2 ? "\(one) … \(end)" : "\(one), \(end)"
    }
}
