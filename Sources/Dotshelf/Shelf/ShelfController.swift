import AppKit
import Quartz

/// What is being dragged off a shelf right now, so another shelf can take it over whole.
@MainActor
enum ShelfDrag {
    struct Info {
        var shelf: UUID
        var items: [ShelfItem]
        /// Set by a shelf that took the items.
        var takenBy: UUID?
    }

    static var current: Info?
}

/// The window of a shelf: floats above everything, on every Space, and never takes the keyboard away from
/// the app in front unless it is clicked.
final class ShelfPanel: NSPanel {
    weak var controller: ShelfController?

    init(size: CGSize, style: ShelfView.Style = .floating) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        // The tray in the notch sits over the menu bar and stays put when Spaces change.
        level = style == .notch ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
        collectionBehavior = style == .notch ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle] : [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = style == .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = style == .floating
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // A window over the menu bar must be allowed to stay there.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if controller?.handleKey(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.escape()
    }

    // Quick Look asks the window in front who its items come from.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        controller?.hasPreview ?? false
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(_ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true, checked: Bool = false, _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
        self.handler = enabled ? handler : nil
        isEnabled = enabled
        if !enabled { action = nil }
        state = checked ? .on : .off
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @objc private func run() { handler?() }

    static func submenu(_ title: String, symbol: String? = nil, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        item.submenu = menu
        item.isEnabled = !items.isEmpty
        return item
    }
}

/// One open shelf: its window, and everything that can be done to it.
@MainActor
class ShelfController: NSObject, ShelfHost, NSDraggingSource, NSWindowDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let shelfID: UUID
    let panel: ShelfPanel
    let view: ShelfView
    private let store = ShelfStore.shared
    /// True for a shelf asked for mid-drag that nothing has been dropped on yet: it goes away by itself if
    /// the drag ends somewhere else.
    var waitingForDrop = false
    private(set) var closing = false
    private var previewItems: [ShelfItem] = []
    private var previewFiles: [URL] = []
    private var observer: NSObjectProtocol?

    var shelf: Shelf { store.shelf(shelfID) ?? Shelf() }
    var hasPreview: Bool { !previewFiles.isEmpty }

    init(shelf: Shelf, style: ShelfView.Style = .floating) {
        shelfID = shelf.id
        let size = ShelfView.size(for: shelf)
        panel = ShelfPanel(size: size, style: style)
        view = ShelfView(frame: CGRect(origin: .zero, size: size), style: style)
        super.init()
        panel.controller = self
        panel.delegate = self
        if style == .floating { panel.contentView = view }
        view.controller = self
        view.render(shelf)
        observer = NotificationCenter.default.addObserver(forName: .shelfChanged, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, note.object as? UUID == self.shelfID else { return }
                self.refresh()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Showing and placing

    /// Puts the shelf on screen. With a point, the middle of the field of dots lands on it, so something
    /// held there can be let go at once.
    func show(at point: CGPoint? = nil, animated: Bool = true) {
        let size = ShelfView.size(for: shelf)
        var corner: CGPoint
        if let point {
            corner = CGPoint(x: point.x - size.width / 2, y: point.y + ShelfView.headerHeight + ShelfView.compactField.height / 2)
        } else if let x = shelf.x, let y = shelf.y {
            corner = CGPoint(x: x, y: y)
        } else {
            let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            corner = CGPoint(x: frame.maxX - size.width - 24, y: frame.maxY - 24)
        }
        corner = Self.clamp(corner, size: size, near: point ?? CGPoint(x: corner.x + size.width / 2, y: corner.y - size.height / 2))
        panel.setFrame(CGRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height), display: true)
        store.setCorner(corner, shelfID)
        guard animated, !DotField.still else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        if let layer = view.layer {
            // Grows from a little smaller, about its own middle.
            let grow = CASpringAnimation(keyPath: "transform")
            let middle = CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)
            grow.fromValue = CATransform3DConcat(CATransform3DConcat(CATransform3DInvert(middle), CATransform3DMakeScale(0.82, 0.82, 1)), middle)
            grow.toValue = CATransform3DIdentity
            grow.mass = 1
            grow.stiffness = 380
            grow.damping = 24
            grow.duration = grow.settlingDuration
            layer.add(grow, forKey: "appear")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    /// Keeps a shelf wholly on the screen it is on.
    static func clamp(_ corner: CGPoint, size: CGSize, near point: CGPoint) -> CGPoint {
        // A check or a picture keeps its shelves far off every screen.
        if ShelfManager.offScreen { return CGPoint(x: -20_000, y: -20_000) }
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let x = min(max(corner.x, frame.minX), max(frame.maxX - size.width, frame.minX))
        let y = max(min(corner.y, frame.maxY), min(frame.minY + size.height, frame.maxY))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Shows the shelf as the store has it now, growing or shrinking the window about the middle of its top.
    func refresh() {
        guard !closing else { return }
        guard view.style == .floating else { view.render(shelf); return }
        let shelf = shelf
        view.render(shelf)
        let size = ShelfView.size(for: shelf)
        let old = panel.frame
        guard size != old.size else { return }
        let corner = Self.clamp(CGPoint(x: old.midX - size.width / 2, y: old.maxY), size: size, near: CGPoint(x: old.midX, y: old.midY))
        let frame = CGRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height)
        panel.setFrame(frame, display: true, animate: panel.isVisible && !DotField.still)
        store.setCorner(corner, shelfID)
    }

    func windowDidMove(_ notification: Notification) {
        store.setCorner(CGPoint(x: panel.frame.minX, y: panel.frame.maxY), shelfID)
    }

    // MARK: Closing

    func closeFromButton() {
        // Option empties the shelf and keeps it, as closing a shelf with Option does elsewhere.
        if NSEvent.modifierFlags.contains(.option), !shelf.isEmpty {
            store.remove(Set(shelf.items.map(\.id)), from: shelfID)
            return
        }
        ShelfManager.shared.close(shelfID)
    }

    /// Fades the window away. The manager calls this; it does not change the store.
    func dismiss(animated: Bool, then done: @escaping () -> Void) {
        guard !closing else { return }
        closing = true
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible, QLPreviewPanel.shared().dataSource === self {
            QLPreviewPanel.shared().orderOut(nil)
        }
        guard animated, !DotField.still, panel.isVisible else {
            panel.orderOut(nil)
            done()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in
            panel.orderOut(nil)
            done()
        })
    }

    func escape() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else if shelf.expanded, !view.grid.selection.isEmpty {
            view.grid.select([])
        } else if shelf.isEmpty {
            ShelfManager.shared.close(shelfID)
        }
    }

    func togglePinned() {
        store.setPinned(!shelf.pinned, shelfID)
        view.flash(shelf.pinned ? "PINNED" : "UNPINNED")
    }

    func toggleExpanded() {
        guard !shelf.isEmpty else { return }
        store.setExpanded(!shelf.expanded, shelfID)
    }

    func selectionChanged() {
        view.updateWords()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible, QLPreviewPanel.shared().dataSource === self {
            preparePreview()
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: Taking things in

    /// Adds what a pasteboard holds. True when the shelf took it (or will, for files that are still coming).
    @discardableResult
    func take(_ pasteboard: NSPasteboard) -> Bool {
        if let drag = ShelfDrag.current, drag.shelf != shelfID {
            // From another shelf: the same items, held files and all, under new ids.
            let copies = drag.items.map { item -> ShelfItem in
                var copy = item
                copy.id = UUID()
                return copy
            }
            ShelfDrag.current?.takenBy = shelfID
            landed(store.add(copies, to: shelfID), expected: true)
            return true
        }
        guard Intake.accepts(pasteboard) else { return false }
        var late = 0
        let items = Intake.read(pasteboard) { [weak self] item in
            guard let self else { return }
            late += 1
            self.landed(self.store.add([item], to: self.shelfID), expected: true)
        }
        landed(store.add(items, to: shelfID), expected: !items.isEmpty)
        return true
    }

    func add(_ items: [ShelfItem]) {
        landed(store.add(items, to: shelfID), expected: !items.isEmpty)
    }

    /// Says what arrived. `expected` is false while promised files are still on their way.
    private func landed(_ added: [ShelfItem], expected: Bool) {
        waitingForDrop = false
        if !added.isEmpty {
            view.field.burst()
            view.flash("+\(added.count)")
            if Preferences.shared.haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
            }
        } else if expected {
            view.flash("HAVE IT")
        } else {
            view.hold("GETTING")
            // Never left saying it for good if a promised file fails to come.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.view.displayedWords == "GETTING" else { return }
                self.view.hold(nil)
            }
        }
    }

    func paste(from pasteboard: NSPasteboard = .general) {
        if !take(pasteboard) { view.flash("NOTHING") }
    }

    // MARK: Dragging out

    /// The items a command is about: the selection when items are side by side and some are chosen,
    /// everything otherwise.
    var targets: [ShelfItem] {
        let shelf = shelf
        if shelf.expanded {
            let chosen = view.grid.selectedItems
            if !chosen.isEmpty { return chosen }
        }
        return shelf.items
    }

    static func writer(for item: ShelfItem) -> NSPasteboardWriting? {
        switch item.kind {
        case .file: return item.fileURL.map { $0 as NSURL }
        case .text: return item.text.map { $0 as NSString }
        case .link: return item.linkURL.map { $0 as NSURL }
        }
    }

    func beginDrag(_ items: [ShelfItem], from source: NSView, frames: [UUID: CGRect], event: NSEvent) {
        var dragging: [NSDraggingItem] = []
        var taken: [ShelfItem] = []
        for item in items {
            guard let writer = Self.writer(for: item) else { continue }
            let entry = NSDraggingItem(pasteboardWriter: writer)
            let frame = frames[item.id] ?? source.bounds.insetBy(dx: source.bounds.width / 4, dy: source.bounds.height / 4)
            entry.setDraggingFrame(frame, contents: Thumbnails.shared.quick(item))
            dragging.append(entry)
            taken.append(item)
        }
        guard !dragging.isEmpty else {
            view.flash("MISSING")
            store.dropMissing(shelfID)
            return
        }
        ShelfDrag.current = .init(shelf: shelfID, items: taken)
        NotificationCenter.default.post(name: .dragBegan, object: self)
        let session = source.beginDraggingSession(with: dragging, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = taken.count > 1 ? .pile : .none
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .withinApplication { return [.copy, .generic] }
        return MainActor.assumeIsolated { Preferences.shared.alwaysCopy } ? .copy : [.copy, .move, .link, .generic]
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated { finishDrag(operation: operation, shiftHeld: NSEvent.modifierFlags.contains(.shift)) }
    }

    /// What happens to the dragged items once they have been let go somewhere.
    func finishDrag(operation: NSDragOperation, shiftHeld: Bool) {
        do {
            guard let drag = ShelfDrag.current, drag.shelf == shelfID else { return }
            ShelfDrag.current = nil
            NotificationCenter.default.post(name: .dragEnded, object: self)
            guard !operation.isEmpty else { return }
            let shelf = shelf
            // Shift at the moment of letting go keeps everything where it is, this once.
            let keep = shelf.pinned || Preferences.shared.keepAfterDragOut || shiftHeld
            if keep, drag.takenBy == nil {
                // A file the Finder moved is followed to its new place by its bookmark; one that is gone goes.
                store.dropMissing(shelfID)
                view.render(self.shelf)
                return
            }
            store.remove(Set(drag.items.map(\.id)), from: shelfID)
            if self.shelf.isEmpty { emptiedByDragOut() }
        }
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        // Mouse movement in this app's own drags is not seen by the watcher of other apps' drags.
        MainActor.assumeIsolated { NotchManager.shared.dragMoved(to: screenPoint) }
    }

    /// The last item was dragged away.
    func emptiedByDragOut() {
        if !shelf.pinned, Preferences.shared.closeWhenEmpty { ShelfManager.shared.close(shelfID) }
    }

    // MARK: Things done to items

    func remove(_ items: [ShelfItem]) {
        guard !items.isEmpty else { return }
        store.remove(Set(items.map(\.id)), from: shelfID)
    }

    func open(_ items: [ShelfItem]) {
        for item in items {
            switch item.kind {
            case .file:
                if let url = item.fileURL { NSWorkspace.shared.open(url) }
            case .link:
                if let url = item.linkURL { NSWorkspace.shared.open(url) }
            case .text:
                quickLook([item])
            }
        }
    }

    func reveal(_ items: [ShelfItem]) {
        let urls = items.compactMap(\.fileURL)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func copy(_ items: [ShelfItem], to pasteboard: NSPasteboard = .general) {
        let writers = items.compactMap(Self.writer)
        guard !writers.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(writers)
        view.flash("COPIED")
    }

    func copyPaths(_ items: [ShelfItem], to pasteboard: NSPasteboard = .general) {
        let lines = items.compactMap { $0.fileURL?.path ?? $0.linkURL?.absoluteString ?? ($0.kind == .text ? $0.text : nil) }
        guard !lines.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        view.flash("COPIED")
    }

    func undo() {
        if !store.undoRemove() { NSSound.beep() }
    }

    func sort(_ areInOrder: @escaping (ShelfItem, ShelfItem) -> Bool) {
        store.sort(shelfID, by: areInOrder)
    }

    /// Renames one file where it lies. The item follows it.
    func rename(_ item: ShelfItem, to name: String) {
        let name = Intake.clean(name)
        guard item.kind == .file, let url = item.fileURL, name != url.lastPathComponent else { return }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            view.flash("TAKEN")
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            var renamed = ShelfItem.file(target, owned: item.owned)
            renamed.id = item.id
            renamed.added = item.added
            Thumbnails.shared.forget(item)
            store.replace(item.id, in: shelfID, with: renamed)
        } catch {
            view.flash("CAN'T")
        }
    }

    func beginRename(_ item: ShelfItem) {
        guard item.kind == .file, !item.isMissing else { return }
        if !shelf.expanded { store.setExpanded(true, shelfID) }
        view.layoutSubtreeIfNeeded()
        guard let tile = view.grid.tile(for: item.id) else { return }
        view.grid.select([item.id])
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        let field = tile.beginRename { [weak self] name in self?.rename(item, to: name) }
        panel.makeFirstResponder(field)
        // The name without its extension is what is usually retyped.
        let stem = (item.name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
    }

    // MARK: Keys

    /// Handles a key meant for the shelf. True when it was one.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !(panel.firstResponder is NSTextView) else { return false }
        let command = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if command {
            switch key {
            case "a": if shelf.expanded { view.grid.selectAll() } else { toggleExpanded(); view.grid.selectAll() }
            case "c": shift ? copyPaths(targets) : copy(targets)
            case "v": paste()
            case "z": undo()
            case "w": ShelfManager.shared.close(shelfID)
            case "o": open(targets)
            case "y": quickLook(targets)
            case "r": reveal(targets)
            case "p": togglePinned()
            case "g": toggleExpanded()
            case ",": AppDelegate.shared?.showSettings()
            default: return false
            }
            return true
        }
        switch event.keyCode {
        case 49: quickLook(targets) // space
        case 51, 117: // delete
            if shelf.expanded, !view.grid.selection.isEmpty { remove(view.grid.selectedItems) } else if !shelf.expanded { remove(shelf.items) } else { return false }
        case 36, 76: // return
            let chosen = targets
            if chosen.count == 1 { beginRename(chosen[0]) } else { return false }
        case 123: view.grid.moveSelection(dx: -1, dy: 0, extend: shift)
        case 124: view.grid.moveSelection(dx: 1, dy: 0, extend: shift)
        case 125: view.grid.moveSelection(dx: 0, dy: 1, extend: shift)
        case 126: view.grid.moveSelection(dx: 0, dy: -1, extend: shift)
        default: return false
        }
        return true
    }

    // MARK: Quick Look

    func quickLook(_ items: [ShelfItem]) {
        guard !items.isEmpty, let preview = QLPreviewPanel.shared() else { return }
        if preview.isVisible, preview.dataSource === self {
            preview.orderOut(nil)
            return
        }
        previewItems = items
        preparePreview()
        guard !previewFiles.isEmpty else { return }
        // Quick Look belongs to the app in front, so for as long as it shows, that is this one.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        preview.updateController()
        if preview.dataSource !== self {
            preview.dataSource = self
            preview.delegate = self
        }
        preview.reloadData()
        preview.makeKeyAndOrderFront(nil)
    }

    /// Files to look at: the items' own, and for text a small file written for the purpose.
    private func preparePreview() {
        if shelf.expanded, !view.grid.selectedItems.isEmpty { previewItems = view.grid.selectedItems }
        let folder = App.home.appendingPathComponent("Preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        previewFiles = previewItems.compactMap { item in
            switch item.kind {
            case .file: return item.fileURL
            case .text, .link:
                let url = folder.appendingPathComponent(item.id.uuidString).appendingPathExtension(item.kind == .link ? "webloc" : "txt")
                if item.kind == .link {
                    let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": item.text ?? ""], format: .xml, options: 0)
                    try? data?.write(to: url)
                } else {
                    try? (item.text ?? "").write(to: url, atomically: true, encoding: .utf8)
                }
                return url
            }
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewFiles.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { previewFiles[index] as NSURL }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard event.type == .keyDown else { return false }
            return handleKey(event)
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        MainActor.assumeIsolated { self.panel.convertToScreen(view.convert(view.field.frame.insetBy(dx: 40, dy: 20), to: nil)) }
    }

    // MARK: Menus

    func showShelfMenu(from button: NSView) {
        shelfMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 6), in: button)
    }

    /// The menu of the whole shelf: what can be done with everything on it, then the shelf itself.
    func shelfMenu() -> NSMenu {
        let shelf = shelf
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !shelf.isEmpty {
            let heading = NSMenuItem(title: shelf.items.count == 1 ? shelf.items[0].name : "All \(shelf.items.count) Items", action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            itemEntries(for: shelf.items).forEach(menu.addItem)
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("Paste", symbol: "doc.on.clipboard", key: "v", enabled: Intake.accepts(.general)) { [weak self] in self?.paste() })
        if store.lastRemoved?.shelf == shelfID {
            menu.addItem(ActionItem("Put Back What Was Removed", symbol: "arrow.uturn.backward", key: "z") { [weak self] in self?.undo() })
        }
        if shelf.items.count > 1 {
            menu.addItem(ActionItem(shelf.expanded ? "Show as a Pile" : "Show Every Item", symbol: shelf.expanded ? "square.stack" : "square.grid.2x2", key: "g") { [weak self] in self?.toggleExpanded() })
            menu.addItem(ActionItem.submenu("Sort By", symbol: "arrow.up.arrow.down", [
                ActionItem("Name") { [weak self] in self?.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } },
                ActionItem("Kind") { [weak self] in self?.sort { ($0.kindWords, $0.name) < ($1.kindWords, $1.name) } },
                ActionItem("Size") { [weak self] in self?.sort { $0.byteCount(limit: 2000) > $1.byteCount(limit: 2000) } },
                ActionItem("Date Added") { [weak self] in self?.sort { $0.added < $1.added } },
            ]))
        }
        menu.addItem(ActionItem("Keep Items When Dragged Out", symbol: "pin", key: "p", checked: shelf.pinned) { [weak self] in self?.togglePinned() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("New Shelf", symbol: "plus.rectangle") { ShelfManager.shared.newShelf() })
        menu.addItem(ActionItem("Close Shelf", symbol: "xmark", key: "w") { [weak self] in
            guard let self else { return }
            ShelfManager.shared.close(self.shelfID)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Settings…", symbol: "gearshape", key: ",") { AppDelegate.shared?.showSettings() })
        return menu
    }

    func menu(for items: [ShelfItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        itemEntries(for: items).forEach(menu.addItem)
        return menu
    }

    /// What can be done with these items.
    private func itemEntries(for items: [ShelfItem]) -> [NSMenuItem] {
        let files = items.filter { $0.kind == .file && !$0.isMissing }
        var entries: [NSMenuItem] = []
        entries.append(ActionItem("Open", symbol: "arrow.up.forward.square", key: "o") { [weak self] in self?.open(items) })
        if files.count == 1, let url = files[0].fileURL {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: url).prefix(12)
            entries.append(ActionItem.submenu("Open With", symbol: "square.and.arrow.up.on.square", apps.map { app in
                let entry = ActionItem(FileManager.default.displayName(atPath: app.path)) {
                    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                entry.image = icon
                return entry
            }))
        }
        entries.append(ActionItem("Quick Look", symbol: "eye", key: "y") { [weak self] in self?.quickLook(items) })
        if !files.isEmpty {
            entries.append(ActionItem("Show in Finder", symbol: "folder", key: "r") { [weak self] in self?.reveal(files) })
        }
        entries.append(.separator())
        entries.append(ActionItem("Copy", symbol: "doc.on.doc", key: "c") { [weak self] in self?.copy(items) })
        if !files.isEmpty || items.contains(where: { $0.kind == .link }) {
            entries.append(ActionItem(files.isEmpty ? "Copy Address" : "Copy Path", symbol: "point.topleft.down.to.point.bottomright.curvepath", key: "c", modifiers: [.command, .shift]) { [weak self] in self?.copyPaths(items) })
        }
        if files.count == 1, items.count == 1 {
            entries.append(ActionItem("Rename", symbol: "pencil") { [weak self] in self?.beginRename(files[0]) })
        }
        entries.append(contentsOf: Actions.entries(for: items, on: self))
        entries.append(.separator())
        entries.append(ActionItem(items.count == 1 ? "Remove from Shelf" : "Remove \(items.count) from Shelf", symbol: "minus.circle") { [weak self] in self?.remove(items) })
        return entries
    }
}
