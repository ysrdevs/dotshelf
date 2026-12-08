import AppKit

/// A stand-in for a drag over a view, carrying a pasteboard of the check's own.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    weak var window: NSWindow?

    init(_ pasteboard: NSPasteboard, window: NSWindow?) {
        self.pasteboard = pasteboard
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// Checks of the heart of the app: items, the store, taking things in, letting them go, the shake, the notch.
/// Everything happens in the scratch folder and on pasteboards made for the purpose; the clipboard, the real
/// drag pasteboard and the screen are left alone.
@MainActor
enum CoreSelfTest {
    private static var folder: URL { App.home.appendingPathComponent("Check", isDirectory: true) }

    private static func file(_ name: String, _ words: String = "words") -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try? words.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func board() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("dotshelf.check.\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    private static func controller(_ items: [ShelfItem] = []) -> ShelfController {
        let shelf = ShelfStore.shared.open(items: items)
        let controller = ShelfController(shelf: shelf)
        controller.panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        ShelfManager.shared.adopt(controller)
        return controller
    }

    static func run() async -> Int {
        let check = SelfTest.check
        try? FileManager.default.removeItem(at: folder)
        let store = ShelfStore.shared
        // A scratch folder may hold shelves from an earlier run or a picture: the checks start from nothing.
        for shelf in store.shelves { store.close(shelf.id) }
        store.clearRecent()
        store.remove(Set(store.notch.items.map(\.id)), from: store.notch.id, undoable: false)

        // MARK: Items
        let report = file("Report.txt", "a report")
        var item = ShelfItem.file(report)
        check(item.name == "Report.txt" && item.kind == .file && !item.isMissing && !item.owned, "a file item knows its name and that it is there")
        check(item.byteCount() == 8, "its size is the file's (\(item.byteCount()) bytes)")
        let savedItem = try? JSONEncoder().encode(item)
        var legacy = item
        legacy.bookmark = try? report.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var pathOnly = item
        pathOnly.bookmark = nil
        check(legacy.fileURL?.path == item.fileURL?.path && pathOnly.fileURL?.path == item.fileURL?.path, "older file items still open the original")
        let openLegacy = store.open(items: [legacy])
        let closedLegacy = store.open(items: [legacy])
        store.close(closedLegacy.id)
        store.add([legacy], to: store.notch.id)
        store.saveNow()
        _ = ShelfStore() // Reopen the saved shelves while the old bookmark still identifies the original.
        let moved = folder.appendingPathComponent("Moved report.txt")
        try? FileManager.default.moveItem(at: report, to: moved)
        check(item.fileURL?.lastPathComponent == "Moved report.txt" && item.name == "Moved report.txt", "a file that was renamed elsewhere is followed by its bookmark")
        check(legacy.isMissing && pathOnly.isMissing, "an old file reference that moved before it could be upgraded stays unavailable")
        let replacement = ShelfItem.file(file("Report.txt", "a different report"))
        let reopened = savedItem.flatMap { try? JSONDecoder().decode(ShelfItem.self, from: $0) }
        check(item.fileURL?.lastPathComponent == moved.lastPathComponent && reopened?.fileURL == item.fileURL, "reusing the old name leaves the shelf pointing at the original, even after reloading")
        check(!item.sameThing(as: replacement) && item.sameThing(as: .file(moved)), "the original and its replacement are distinct shelf items")
        check(legacy.isMissing && !legacy.upgradeBookmark() && !pathOnly.upgradeBookmark() && pathOnly.fileURL == replacement.fileURL, "an ambiguous old bookmark is unavailable, while an item saved with only a path still uses that path")
        let restored = ShelfStore()
        let migrated = [restored.shelf(openLegacy.id), restored.recent.first, restored.notch]
        check(migrated.allSatisfy { $0?.items.first?.fileURL == item.fileURL }, "open, recent and notch shelves save their upgraded bookmarks across launches")
        store.close(openLegacy.id)
        store.clearRecent()
        store.remove([legacy.id], from: store.notch.id, undoable: false)
        try? FileManager.default.removeItem(at: moved)
        check(reopened?.isMissing == true && !item.sameThing(as: replacement), "deleting the original never substitutes the new file at its old name")
        check(item.isMissing && item.fileURL == nil && item.name == "Report.txt", "a deleted file is known to be missing, and keeps its last name")
        item = .text("  First line\nsecond line")
        check(item.name == "First line" && item.kindWords == "Text", "a text is named by its first line")
        item = .link(URL(string: "https://example.com/a/b")!, title: "  A page  ")
        check(item.name == "A page" && item.kindWords == "example.com" && item.linkURL?.host == "example.com", "a link carries its title and its site")
        check(ShelfItem.link(URL(string: "https://example.com/x")!, title: " ").name == "example.com", "a link without a title is named by its site")
        check(Intake.item(forText: " https://example.com/page ").kind == .link && Intake.item(forText: "see https://example.com").kind == .text && Intake.item(forText: "file.txt").kind == .text, "bare text that is only a web address becomes a link, anything else stays text")
        let a = file("A.txt"), b = file("B.txt"), c = file("C.txt")
        check(ShelfItem.file(a).sameThing(as: .file(a)) && !ShelfItem.file(a).sameThing(as: .file(b)) && ShelfItem.text("x").sameThing(as: .text("x")) && !ShelfItem.text("x").sameThing(as: .link(URL(string: "x:y")!, title: nil)), "two items are the same thing when they point at the same file or hold the same words")
        let inner = folder.appendingPathComponent("Folder/inner", isDirectory: true)
        try? FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try? "12345".write(to: inner.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try? "1234567".write(to: inner.deletingLastPathComponent().appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)
        let child = inner.appendingPathComponent("one.txt")
        var oldChild = ShelfItem.file(child)
        oldChild.bookmark = try? child.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let originalFolder = inner.deletingLastPathComponent()
        let folderItem = ShelfItem.file(originalFolder)
        check(folderItem.isFolder && folderItem.byteCount() == 12 && folderItem.kindWords == "Folder", "a folder's size is everything inside it (\(folderItem.byteCount()) bytes)")
        let movedFolder = folder.appendingPathComponent("Moved folder", isDirectory: true)
        try? FileManager.default.moveItem(at: originalFolder, to: movedFolder)
        _ = file("Folder")
        check(folderItem.fileURL?.lastPathComponent == movedFolder.lastPathComponent && folderItem.fileURL?.hasDirectoryPath == true && folderItem.byteCount() == 12, "a renamed folder stays a usable directory when a file takes its old name")
        let reusedChild = movedFolder.appendingPathComponent("inner/one.txt")
        let renamedChild = movedFolder.appendingPathComponent("inner/renamed.txt")
        try? FileManager.default.moveItem(at: reusedChild, to: renamedChild)
        try? "replacement".write(to: reusedChild, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: renamedChild)
        check(oldChild.isMissing && !oldChild.upgradeBookmark(), "a stale old bookmark cannot adopt the replacement inside a renamed parent")
        check(Intake.clean("a/b:c ") == "a-b-c" && Intake.clean("  ") == "Untitled", "names are cleaned of what a file name may not hold")

        // MARK: The store
        let shelf = store.open(items: [.file(a), .file(a), .file(b)])
        check(store.shelf(shelf.id)?.items.count == 2, "a new shelf leaves out a thing given twice")
        let added = store.add([.file(b), .file(c), .text("note"), .text("note")], to: shelf.id)
        check(added.count == 2 && store.shelf(shelf.id)?.items.map(\.name) == ["A.txt", "B.txt", "C.txt", "note"], "adding skips what the shelf has and what the same call repeats")
        let ids = store.shelf(shelf.id)!.items.map(\.id)
        store.remove([ids[1], ids[3]], from: shelf.id)
        check(store.shelf(shelf.id)?.items.map(\.name) == ["A.txt", "C.txt"], "removing takes exactly what was named")
        check(store.undoRemove() && store.shelf(shelf.id)?.items.map(\.name) == ["A.txt", "B.txt", "C.txt", "note"], "undo puts the removed items back where they were")
        check(!store.undoRemove(), "there is nothing to undo twice")
        store.move([ids[3]], in: shelf.id, to: 0)
        check(store.shelf(shelf.id)?.items.map(\.name) == ["note", "A.txt", "B.txt", "C.txt"], "an item can be moved to the front")
        store.sort(shelf.id) { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        check(store.shelf(shelf.id)?.items.map(\.name) == ["A.txt", "B.txt", "C.txt", "note"], "a shelf can be sorted by name")
        store.setPinned(true, shelf.id)
        store.setExpanded(true, shelf.id)
        store.setCorner(CGPoint(x: 120, y: 640), shelf.id)
        store.saveNow()
        let saved = (try? Data(contentsOf: App.home.appendingPathComponent("shelves.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let savedShelf = (saved?["shelves"] as? [[String: Any]])?.first { ($0["id"] as? String) == shelf.id.uuidString }
        check(savedShelf?["pinned"] as? Bool == true && savedShelf?["expanded"] as? Bool == true && savedShelf?["x"] as? Double == 120 && (savedShelf?["items"] as? [Any])?.count == 4, "the shelf is kept on disk with its items, its pin and its place")
        var changes = 0
        let watcher = NotificationCenter.default.addObserver(forName: .shelfChanged, object: nil, queue: nil) { note in
            if note.object as? UUID == shelf.id { changes += 1 }
        }
        store.add([.text("another")], to: shelf.id)
        NotificationCenter.default.removeObserver(watcher)
        check(changes == 1, "a change to a shelf is announced once")
        let recentBefore = store.recent.count
        store.close(shelf.id)
        check(store.shelf(shelf.id) == nil && store.recent.count == recentBefore + 1 && store.recent.first?.id == shelf.id && store.recent.first?.pinned == false, "closing a shelf with items keeps it among the recent ones")
        let again = store.reopen(shelf.id)
        check(again?.items.count == 5 && store.shelf(shelf.id) != nil && !store.recent.contains { $0.id == shelf.id }, "a recent shelf opens again with its items")
        let empty = store.open()
        store.close(empty.id)
        check(!store.recent.contains { $0.id == empty.id }, "an empty shelf leaves nothing behind when it closes")
        for _ in 0..<(ShelfStore.recentLimit + 3) {
            let extra = store.open(items: [.text(UUID().uuidString)])
            store.close(extra.id)
        }
        check(store.recent.count == ShelfStore.recentLimit, "only the last \(ShelfStore.recentLimit) closed shelves are kept")
        store.clearRecent()
        check(store.recent.isEmpty, "the recent shelves can be cleared")

        // Held files
        let held = store.holdingFolder().appendingPathComponent("held.txt")
        try? "held".write(to: held, atomically: true, encoding: .utf8)
        let orphan = store.holdingFolder().appendingPathComponent("orphan.txt")
        try? "orphan".write(to: orphan, atomically: true, encoding: .utf8)
        let holder = store.open(items: [.file(held, owned: true)])
        store.sweepHolding()
        check(FileManager.default.fileExists(atPath: held.path) && !FileManager.default.fileExists(atPath: orphan.path), "a held file nothing refers to is deleted, one on a shelf is kept")
        store.remove(Set(store.shelf(holder.id)!.items.map(\.id)), from: holder.id)
        store.sweepHolding()
        check(FileManager.default.fileExists(atPath: held.path), "a held file just removed is kept while the removal can be undone")
        store.close(holder.id)
        check(FileManager.default.fileExists(atPath: a.path) && FileManager.default.fileExists(atPath: b.path), "sweeping never touches a file outside the holding folder")
        store.close(shelf.id)
        store.clearRecent()

        // MARK: Taking things in
        var paste = board()
        paste.writeObjects([a as NSURL, b as NSURL])
        check(Intake.accepts(paste) && Intake.count(paste) == 2 && Intake.read(paste).map(\.name) == ["A.txt", "B.txt"], "files on a pasteboard become file items, in order")
        paste = board()
        paste.setString("plain words", forType: .string)
        check(Intake.read(paste).first?.kind == .text && Intake.read(paste).first?.text == "plain words", "text becomes a text item")
        paste = board()
        let entry = NSPasteboardItem()
        entry.setString("https://example.com/islands", forType: .URL)
        entry.setString("Small islands", forType: NSPasteboard.PasteboardType("public.url-name"))
        entry.setString("https://example.com/islands", forType: .string)
        paste.writeObjects([entry])
        let link = Intake.read(paste).first
        check(link?.kind == .link && link?.title == "Small islands" && link?.text == "https://example.com/islands", "a web address with a title becomes a link that keeps both")
        paste = board()
        let picture = NSPasteboardItem()
        let png = Dots.bitmap(size: CGSize(width: 8, height: 8), scale: 1) { $0.setFillColor(NSColor.red.cgColor); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        picture.setData(png ?? Data(), forType: .png)
        picture.setString("https://example.com/pictures/Red%20square.png", forType: .URL)
        paste.writeObjects([picture])
        let pictureItem = Intake.read(paste).first
        check(pictureItem?.kind == .file && pictureItem?.owned == true && pictureItem?.name == "Red square.png" && pictureItem?.fileURL?.path.contains("/Holding/") == true, "a picture that came as bare data is written into the holding folder, named after its address")
        paste = board()
        check(!Intake.accepts(paste) && Intake.read(paste).isEmpty, "an empty pasteboard gives nothing")
        paste = board()
        paste.setString("   \n ", forType: .string)
        check(Intake.read(paste).isEmpty, "blank text gives nothing")
        check(AppDelegate.items(fromLink: URL(string: "dotshelf://add?path=\(a.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)&text=hello%20there&url=https://example.com&path=/nowhere/at/all")!).map(\.kind) == [.file, .text, .link], "a dotshelf:// link adds files that exist, text and links")

        // MARK: A shelf's window, with a made-up drag
        let one = controller()
        check(one.view.displayedWords == "EMPTY" && one.panel.frame.size == ShelfView.size(for: one.shelf), "an empty shelf says so and is the compact size")
        paste = board()
        paste.writeObjects([a as NSURL, b as NSURL, c as NSURL])
        let drag = FakeDrag(paste, window: one.panel)
        check(one.view.draggingEntered(drag) == .copy && one.view.displayedWords == "DROP" && one.view.field.hovering, "a drag over the shelf lights the field and says DROP")
        one.view.draggingExited(drag)
        check(one.view.displayedWords == "EMPTY" && !one.view.field.hovering, "and stops when the drag leaves")
        if !DotField.still {
            // Motion needs a window that is really there. It is far off every screen.
            one.panel.orderFrontRegardless()
            one.view.layoutSubtreeIfNeeded()
        }
        _ = one.view.draggingEntered(drag)
        if !DotField.still {
            // Only when motion is on: the render server took the rings and has them somewhere new by now.
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let first = one.view.field.debugRingPlaces ?? []
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let second = one.view.field.debugRingPlaces ?? []
            check(one.view.field.debugSpreading && first.count > 4 && first.count == second.count && first != second, "the rings of a lit field are moving")
        }
        // The rings themselves: circles a fixed distance apart, whatever the field's shape.
        for size in [CGSize(width: 204, height: 150), CGSize(width: 458, height: 126)] {
            let ripple = Ripple(size: size)
            let corner = Double(hypot(size.width, size.height) / 2)
            let places = { (phase: CGFloat) in ripple.locations(phase).map(\.doubleValue) }
            let rising = [0, 0.35, 0.7, 1].allSatisfy { phase in zip(places(phase), places(phase).dropFirst()).allSatisfy { $0 <= $1 } && places(phase).allSatisfy { (0...1).contains($0) } }
            check(rising && places(0).count == ripple.count * 3 + 2 && ripple.colors(0, Look.accent).count == places(0).count, "a \(Int(size.width)) wide field has \(ripple.count) rings in order, with a colour for each stop")
            // The end of a round is the start of the next: each ring is where the one outside it was.
            let seamless = (0..<ripple.count - 1).allSatisfy { abs(ripple.radius($0, 1) - ripple.radius($0 + 1, 0)) < 0.001 && abs(Ripple.strength(CGFloat($0) + 1) - Ripple.strength(CGFloat($0 + 1))) < 0.001 }
            check(seamless && Ripple.strength(0) == 0 && Double(ripple.radius(ripple.count - 1, 1) - Ripple.half) >= corner, "a round of rings ends where the next begins: a new ring comes up from nothing and the last is past the corners")
            let arrow = hypot(CGFloat(Dots.dropGlyph[0].count), CGFloat(Dots.dropGlyph.count)) * Look.fieldPitch / 2
            check(ripple.radius(0, 0.35) - Ripple.half >= arrow, "a ring is clear of the arrow by the time it is at its brightest")
        }
        check(one.view.performDragOperation(drag) && one.shelf.items.count == 3 && one.view.displayedWords == "+3" && !one.view.field.hovering, "dropping adds the files and says how many")
        check(one.view.performDragOperation(drag) && one.shelf.items.count == 3 && one.view.displayedWords == "HAVE IT", "dropping the same files again adds nothing and says so")
        let emptyDrag = FakeDrag(board(), window: one.panel)
        check(one.view.draggingEntered(emptyDrag) == [] && !one.view.performDragOperation(emptyDrag), "a drag with nothing a shelf takes is refused")
        check(ShelfView.size(for: one.shelf).width == ShelfView.compactWidth, "a pile is the compact size")
        one.toggleExpanded()
        check(one.shelf.expanded && one.panel.frame.size == ShelfView.size(for: one.shelf) && one.panel.frame.width > ShelfView.compactWidth, "showing every item widens the window")
        check(one.targets.count == 3, "with nothing chosen a command is about everything")
        one.view.grid.select([one.shelf.items[1].id])
        check(one.targets.map(\.name) == ["B.txt"], "with something chosen a command is about that")
        let out = board()
        one.copy(one.targets, to: out)
        check((out.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent) == ["B.txt"] && one.view.displayedWords == "COPIED", "Copy puts the chosen file on the pasteboard")
        one.view.grid.select([])
        one.copyPaths(one.targets, to: out)
        check(out.string(forType: .string) == [a, b, c].map(\.standardizedFileURL.path).joined(separator: "\n"), "Copy Path gives one path a line")
        check(ShelfController.writer(for: one.shelf.items[0]) is NSURL && ShelfController.writer(for: .text("t")) is NSString && ShelfController.writer(for: .link(URL(string: "https://example.com")!, title: nil)) is NSURL && ShelfController.writer(for: .file(URL(fileURLWithPath: "/nowhere/at/all"))) == nil, "items go out as what they are: files, text, links; a missing file does not go")

        // Letting go
        ShelfDrag.current = .init(shelf: one.shelfID, items: [one.shelf.items[0]])
        one.finishDrag(operation: [], shiftHeld: false)
        check(one.shelf.items.count == 3 && ShelfDrag.current == nil, "a drag that was cancelled changes nothing")
        ShelfDrag.current = .init(shelf: one.shelfID, items: [one.shelf.items[0]])
        one.finishDrag(operation: .move, shiftHeld: true)
        check(one.shelf.items.count == 3, "Shift at the drop keeps the item on the shelf")
        ShelfDrag.current = .init(shelf: one.shelfID, items: [one.shelf.items[0]])
        one.finishDrag(operation: .copy, shiftHeld: false)
        check(one.shelf.items.map(\.name) == ["B.txt", "C.txt"], "an item dragged out leaves the shelf")
        check(store.undoRemove() && one.shelf.items.count == 3, "and can be put back")
        store.setPinned(true, one.shelfID)
        ShelfDrag.current = .init(shelf: one.shelfID, items: one.shelf.items)
        one.finishDrag(operation: .copy, shiftHeld: false)
        check(one.shelf.items.count == 3, "a pinned shelf keeps what is dragged out of it")
        try? FileManager.default.removeItem(at: c)
        ShelfDrag.current = .init(shelf: one.shelfID, items: one.shelf.items)
        one.finishDrag(operation: .move, shiftHeld: false)
        check(one.shelf.items.map(\.name) == ["A.txt", "B.txt"], "but lets go of a file that is no longer there")
        store.setPinned(false, one.shelfID)

        // From shelf to shelf
        let two = controller()
        let heldFile = store.holdingFolder().appendingPathComponent("made here.txt")
        try? "made".write(to: heldFile, atomically: true, encoding: .utf8)
        store.add([.file(heldFile, owned: true)], to: one.shelfID)
        ShelfDrag.current = .init(shelf: one.shelfID, items: one.shelf.items)
        check(one.view.draggingEntered(FakeDrag(board(), window: one.panel)) == [], "a shelf does not take its own items back")
        let carried = board()
        carried.writeObjects(one.shelf.items.compactMap(ShelfController.writer))
        check(two.view.performDragOperation(FakeDrag(carried, window: two.panel)) && two.shelf.items.count == 3 && two.shelf.items.last?.owned == true && ShelfDrag.current?.takenBy == two.shelfID, "another shelf takes them whole, held files still held")
        one.finishDrag(operation: .copy, shiftHeld: false)
        check(store.shelf(one.shelfID) == nil && ShelfManager.shared.controllers[one.shelfID] == nil, "the shelf they left closes once it is empty")
        store.sweepHolding()
        check(FileManager.default.fileExists(atPath: heldFile.path), "and the held file is still there, since the other shelf has it")

        // Renaming
        let target = two.shelf.items[0]
        two.rename(target, to: "Renamed.txt")
        check(two.shelf.items[0].name == "Renamed.txt" && two.shelf.items[0].id == target.id && FileManager.default.fileExists(atPath: folder.appendingPathComponent("Renamed.txt").path) && !FileManager.default.fileExists(atPath: a.path), "renaming moves the file and the item follows")
        two.rename(two.shelf.items[0], to: "B.txt")
        check(two.shelf.items[0].name == "Renamed.txt" && two.view.displayedWords == "TAKEN", "a name that is taken is refused and nothing is overwritten")

        // Pasting, and words
        paste = board()
        paste.setString("https://example.com/pasted", forType: .string)
        two.paste(from: paste)
        check(two.shelf.items.last?.kind == .link, "pasting a web address adds a link")
        two.paste(from: board())
        check(two.view.displayedWords == "NOTHING", "pasting nothing says so")
        let many = store.open(items: (0..<120).map { .text("item \($0)") })
        let big = ShelfController(shelf: many)
        big.panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        big.view.layoutSubtreeIfNeeded()
        check(big.view.displayedWords == "120 ITEMS" || big.view.displayedWords == "120", "a long count still fits the display (\(big.view.displayedWords))")
        store.close(many.id)
        store.close(two.shelfID)
        store.clearRecent()

        // A shelf asked for mid-drag that gets nothing goes away again
        let waiting = controller()
        waiting.waitingForDrop = true
        ShelfManager.shared.dragEnded()
        try? await Task.sleep(nanoseconds: 700_000_000)
        check(store.shelf(waiting.shelfID) == nil, "a shelf summoned during a drag closes by itself if nothing is dropped on it")
        let kept = controller()
        kept.waitingForDrop = true
        paste = board()
        paste.writeObjects([b as NSURL])
        _ = kept.take(paste)
        ShelfManager.shared.dragEnded()
        try? await Task.sleep(nanoseconds: 700_000_000)
        check(store.shelf(kept.shelfID) != nil && !kept.waitingForDrop, "one that got something stays")
        store.close(kept.shelfID)
        store.clearRecent()

        // MARK: The shake
        func shakes(_ points: [(Double, Double, Double)], sensitivity: Double = 0.5) -> Int {
            var detector = ShakeDetector()
            detector.sensitivity = sensitivity
            return points.filter { detector.feed(x: $0.0, y: $0.1, at: $0.2) }.count
        }
        func zigzag(stroke: Double, strokes: Int, seconds: Double, vertical: Bool = false) -> [(Double, Double, Double)] {
            var points: [(Double, Double, Double)] = []
            let steps = 8
            for index in 0...(strokes * steps) {
                let phase = Double(index) / Double(steps)
                let leg = Int(phase)
                let along = phase - Double(leg)
                let value = leg % 2 == 0 ? along * stroke : (1 - along) * stroke
                let time = seconds * Double(index) / Double(strokes * steps)
                points.append(vertical ? (500, 500 + value, time) : (500 + value, 500, time))
            }
            return points
        }
        check(shakes(zigzag(stroke: 110, strokes: 5, seconds: 0.6)) == 1, "four quick strokes back and forth are a shake")
        check(shakes(zigzag(stroke: 110, strokes: 5, seconds: 0.6, vertical: true)) == 1, "up and down counts as well")
        check(shakes(zigzag(stroke: 110, strokes: 5, seconds: 4)) == 0, "the same movement done slowly is not")
        check(shakes(zigzag(stroke: 20, strokes: 12, seconds: 0.8)) == 0, "a small tremble is not")
        check(shakes((0...60).map { (Double($0) * 14, 300, Double($0) * 0.01) }) == 0, "a long drag one way is not")
        check(shakes(zigzag(stroke: 110, strokes: 2, seconds: 0.2)) == 0, "one turn back is not")
        check(shakes(zigzag(stroke: 45, strokes: 5, seconds: 0.5), sensitivity: 1) == 1 && shakes(zigzag(stroke: 45, strokes: 5, seconds: 0.5), sensitivity: 0) == 0, "the setting decides how small a shake counts")
        check(ShakeDetector(sensitivity: 0).stroke == 100 && ShakeDetector(sensitivity: 1).stroke == 30 && ShakeDetector(sensitivity: 0.5).stroke == 65, "strokes of 100 points at the hardest, 30 at the slightest")

        // The watcher: a shake only counts while something a shelf takes is being dragged
        let dragBoard = board()
        let watch = DragWatcher(pasteboard: dragBoard)
        var summons: [CGPoint] = []
        watch.summon = { summons.append($0) }
        watch.frontApp = { "com.example.editor" }
        func play(_ points: [(Double, Double, Double)], flags: NSEvent.ModifierFlags = []) {
            for point in points { watch.mouseDragged(to: CGPoint(x: point.0, y: point.1), at: 100 + point.2, flags: flags) }
        }
        watch.mouseDown()
        play(zigzag(stroke: 110, strokes: 6, seconds: 0.7))
        watch.mouseUp()
        check(summons.isEmpty && !watch.dragging, "shaking the pointer with nothing being dragged asks for nothing")
        watch.mouseDown()
        dragBoard.clearContents()
        dragBoard.writeObjects([b as NSURL])
        play(zigzag(stroke: 110, strokes: 9, seconds: 1.0))
        check(summons.count == 1 && watch.dragging, "shaking while a file is dragged asks for one shelf, however long the shaking goes on")
        watch.mouseUp()
        check(!watch.dragging, "the drag is over when the button comes up")
        watch.mouseDown()
        play(zigzag(stroke: 110, strokes: 6, seconds: 0.7))
        watch.mouseUp()
        check(summons.count == 1, "the next press starts afresh: an old drag does not count")
        Preferences.shared.excludedApps = ["com.example.editor"]
        watch.mouseDown()
        dragBoard.clearContents()
        dragBoard.writeObjects([b as NSURL])
        play(zigzag(stroke: 110, strokes: 6, seconds: 0.7))
        watch.mouseUp()
        check(summons.count == 1, "nothing is asked for while an ignored app is in front")
        Preferences.shared.excludedApps = []
        Preferences.shared.shake = false
        Preferences.shared.holdKey = true
        Preferences.shared.summonKey = .shift
        watch.mouseDown()
        dragBoard.clearContents()
        dragBoard.writeObjects([b as NSURL])
        play([(100, 100, 0), (120, 100, 0.1), (140, 100, 0.2)])
        check(summons.count == 1, "with shaking off and no key held, dragging asks for nothing")
        play([(160, 100, 0.3)], flags: .shift)
        check(summons.count == 2 && summons.last == CGPoint(x: 160, y: 100), "holding the chosen key while dragging asks for a shelf at the pointer")
        watch.mouseUp()
        Preferences.shared.shake = true
        Preferences.shared.holdKey = false

        // MARK: The notch
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let real = NotchGeometry.place(frame: screen, safeTop: 32, left: CGRect(x: 0, y: 950, width: 661, height: 32), right: CGRect(x: 851, y: 950, width: 661, height: 32), everywhere: false)
        check(real?.isReal == true && real?.width == 190 && real?.clear == 32 && real?.top == CGPoint(x: 756, y: 982), "a MacBook's notch is found between the two halves of its menu bar")
        check(NotchGeometry.place(frame: screen, safeTop: 0, left: nil, right: nil, everywhere: false) == nil, "a screen without a notch has no tray unless one is wanted")
        let tab = NotchGeometry.place(frame: screen, safeTop: 0, left: nil, right: nil, everywhere: true)
        check(tab?.isReal == false && tab?.clear == 0 && tab?.width == NotchPlace.tabWidth && tab?.top.x == 756, "when wanted it gets a tab in the middle of the top edge")
        if let real, let tab {
            check(real.frame(.rest, holding: false) == CGRect(x: 661, y: 950, width: 190, height: 32), "at rest with nothing held the window is exactly the notch, so nothing beside it is covered")
            check(real.frame(.rest, holding: true).height == 32 + NotchPlace.lip && real.frame(.rest, holding: true).width == 190, "holding something, the notch grows a lip and no wider")
            check(tab.frame(.rest, holding: false).size == CGSize(width: NotchPlace.tabWidth, height: NotchPlace.lip) && tab.frame(.rest, holding: false).maxY == 982, "a tab is always there, flat against the top")
            let open = real.frame(.open, holding: true)
            check(open.midX == 756 && open.maxY == 982 && open.width == ShelfView.traySize(notch: 32).width + NotchPlace.margin * 2, "open, the tray hangs centred from the notch")
            check(real.reach.contains(CGPoint(x: 756, y: 930)) && !real.reach.contains(CGPoint(x: 756, y: 880)) && !real.reach.contains(CGPoint(x: 400, y: 975)), "a drag opens it only when it comes near")
        }
        func elements(_ path: CGPath) -> Int {
            var count = 0
            path.applyWithBlock { _ in count += 1 }
            return count
        }
        check(elements(NotchGeometry.outline(width: 190, height: 32, centre: 300)) == elements(NotchGeometry.outline(width: 484, height: 206, centre: 300)), "every outline has the same points, so one can turn into another")
        let trayPlace = NotchPlace(top: CGPoint(x: -29_000, y: -29_000), width: 190, clear: 32, isReal: true, screen: CGRect(x: -30_000, y: -30_000, width: 1512, height: 982))
        let tray = NotchController(place: trayPlace)
        check(tray.state == .rest && tray.panel.frame == trayPlace.frame(.rest, holding: tray.holding), "a tray starts at rest")
        tray.dragBegan()
        check(tray.state == .lip && tray.panel.frame == trayPlace.frame(.lip, holding: tray.holding), "a drag anywhere brings out the lip")
        tray.dragMoved(to: CGPoint(x: -29_000, y: -29_600))
        check(tray.state == .lip, "a drag far from it leaves it alone")
        tray.dragMoved(to: CGPoint(x: -29_000, y: -29_040))
        check(tray.state == .open, "a drag coming near opens it")
        paste = board()
        paste.writeObjects([b as NSURL])
        check(tray.view.performDragOperation(FakeDrag(paste, window: tray.panel)) && store.notch.items.count == 1 && tray.holding, "a drop lands in the tray")
        tray.dragMoved(to: CGPoint(x: -29_000, y: -29_700))
        check(tray.state == .lip, "moving away with the drag closes it to the lip again")
        tray.dragEnded()
        try? await Task.sleep(nanoseconds: 900_000_000)
        check(tray.state == .rest && tray.panel.frame == trayPlace.frame(.rest, holding: true), "when the drag ends it rests, with a lip because it holds something")
        tray.clicked()
        check(tray.state == .open, "a click opens it")
        tray.escape()
        check(tray.state == .rest, "Escape closes it")
        store.remove(Set(store.notch.items.map(\.id)), from: store.notch.id, undoable: false)
        try? await Task.sleep(nanoseconds: 600_000_000)
        check(tray.panel.frame == trayPlace.frame(.rest, holding: false), "emptied, it is exactly the notch again")
        tray.tearDown()

        print(SelfTest.failed == 0 ? "all \(SelfTest.count) checks pass" : "\(SelfTest.failed) of \(SelfTest.count) FAILED")
        return SelfTest.failed
    }
}
