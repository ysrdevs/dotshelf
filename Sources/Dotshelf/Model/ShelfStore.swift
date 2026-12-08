import AppKit

extension Notification.Name {
    /// A shelf's items or settings changed. The object is the shelf's id.
    static let shelfChanged = Notification.Name("ShelfChanged")
    /// Shelves were opened or closed.
    static let shelvesChanged = Notification.Name("ShelvesChanged")
}

/// Every shelf there is: the open ones, the tray in the notch, and the last few that were closed.
///
/// The one place items are added and removed. It is kept on disk after each change, so shelves survive a
/// restart, and it owns the holding folder for files the app keeps itself.
@MainActor
final class ShelfStore {
    static let shared = ShelfStore()

    private(set) var shelves: [Shelf] = []
    private(set) var recent: [Shelf] = []
    /// The tray in the notch: one shelf that is always there.
    private(set) var notch = Shelf(place: .notch)
    /// What the last removal took away, for Undo.
    private(set) var lastRemoved: (shelf: UUID, items: [(index: Int, item: ShelfItem)])?

    static let recentLimit = 10

    private let file = App.home.appendingPathComponent("shelves.json")
    let holding = App.home.appendingPathComponent("Holding", isDirectory: true)
    private var saveScheduled = false

    private struct Saved: Codable {
        var shelves: [Shelf]
        var recent: [Shelf]
        var notch: Shelf
    }

    init() {
        try? FileManager.default.createDirectory(at: holding, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            var upgraded = false
            func restore(_ savedShelf: Shelf) -> Shelf {
                var shelf = savedShelf
                for index in shelf.items.indices {
                    if shelf.items[index].upgradeBookmark() { upgraded = true }
                }
                return shelf
            }
            shelves = saved.shelves.map(restore)
            recent = saved.recent.map(restore)
            notch = restore(saved.notch)
            notch.place = .notch
            if upgraded { saveNow() }
        }
        sweepHolding()
    }

    // MARK: Looking things up

    func shelf(_ id: UUID) -> Shelf? {
        if notch.id == id { return notch }
        return shelves.first { $0.id == id }
    }

    var everyShelf: [Shelf] { shelves + [notch] }

    private func change(_ id: UUID, _ body: (inout Shelf) -> Void) {
        if notch.id == id {
            body(&notch)
        } else if let index = shelves.firstIndex(where: { $0.id == id }) {
            body(&shelves[index])
        } else {
            return
        }
        scheduleSave()
        NotificationCenter.default.post(name: .shelfChanged, object: id)
    }

    // MARK: Shelves

    @discardableResult
    func open(items: [ShelfItem] = [], at corner: CGPoint? = nil) -> Shelf {
        var shelf = Shelf(items: [])
        shelf.x = corner.map { Double($0.x) }
        shelf.y = corner.map { Double($0.y) }
        for item in items where !shelf.items.contains(where: { $0.sameThing(as: item) }) { shelf.items.append(item) }
        shelves.append(shelf)
        scheduleSave()
        NotificationCenter.default.post(name: .shelvesChanged, object: shelf.id)
        return shelf
    }

    /// Closes a shelf. One with items is kept among the recent ones so it can be opened again.
    func close(_ id: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else { return }
        var shelf = shelves.remove(at: index)
        if !shelf.isEmpty {
            shelf.closed = Date()
            shelf.pinned = false
            recent.insert(shelf, at: 0)
            if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        }
        scheduleSave()
        NotificationCenter.default.post(name: .shelvesChanged, object: id)
        sweepHolding()
    }

    /// Opens a recently closed shelf again, where it was.
    @discardableResult
    func reopen(_ id: UUID) -> Shelf? {
        guard let index = recent.firstIndex(where: { $0.id == id }) else { return nil }
        var shelf = recent.remove(at: index)
        shelf.closed = nil
        shelf.items.removeAll(where: \.isMissing)
        shelves.append(shelf)
        scheduleSave()
        NotificationCenter.default.post(name: .shelvesChanged, object: shelf.id)
        return shelf
    }

    func clearRecent() {
        recent.removeAll()
        scheduleSave()
        NotificationCenter.default.post(name: .shelvesChanged, object: nil)
        sweepHolding()
    }

    func setPinned(_ pinned: Bool, _ id: UUID) { change(id) { $0.pinned = pinned } }
    func setExpanded(_ expanded: Bool, _ id: UUID) { change(id) { $0.expanded = expanded } }

    /// Where the shelf was left. Saved, but nobody needs telling.
    func setCorner(_ corner: CGPoint, _ id: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else { return }
        shelves[index].x = Double(corner.x)
        shelves[index].y = Double(corner.y)
        scheduleSave()
    }

    // MARK: Items

    /// Adds items, leaving out any the shelf already has. Returns the ones that went in.
    @discardableResult
    func add(_ items: [ShelfItem], to id: UUID, at position: Int? = nil) -> [ShelfItem] {
        var added: [ShelfItem] = []
        change(id) { shelf in
            for item in items where !shelf.items.contains(where: { $0.sameThing(as: item) }) && !added.contains(where: { $0.sameThing(as: item) }) {
                added.append(item)
            }
            let index = min(max(position ?? shelf.items.count, 0), shelf.items.count)
            shelf.items.insert(contentsOf: added, at: index)
        }
        return added
    }

    func remove(_ itemIDs: Set<UUID>, from id: UUID, undoable: Bool = true) {
        guard let shelf = shelf(id) else { return }
        let gone = shelf.items.enumerated().filter { itemIDs.contains($0.element.id) }.map { (index: $0.offset, item: $0.element) }
        guard !gone.isEmpty else { return }
        if undoable { lastRemoved = (id, gone) }
        change(id) { $0.items.removeAll { itemIDs.contains($0.id) } }
    }

    /// Puts back what the last removal took, if its shelf is still there.
    @discardableResult
    func undoRemove() -> Bool {
        guard let last = lastRemoved, shelf(last.shelf) != nil else { return false }
        lastRemoved = nil
        change(last.shelf) { shelf in
            for entry in last.items where !shelf.items.contains(where: { $0.id == entry.item.id }) {
                shelf.items.insert(entry.item, at: min(entry.index, shelf.items.count))
            }
        }
        return true
    }

    func replace(_ itemID: UUID, in id: UUID, with item: ShelfItem) {
        change(id) { shelf in
            if let index = shelf.items.firstIndex(where: { $0.id == itemID }) { shelf.items[index] = item }
        }
    }

    func move(_ itemIDs: [UUID], in id: UUID, to position: Int) {
        change(id) { shelf in
            let moving = shelf.items.filter { itemIDs.contains($0.id) }
            guard !moving.isEmpty else { return }
            let before = shelf.items.prefix(position).filter { !itemIDs.contains($0.id) }.count
            shelf.items.removeAll { itemIDs.contains($0.id) }
            shelf.items.insert(contentsOf: moving, at: min(before, shelf.items.count))
        }
    }

    func sort(_ id: UUID, by areInOrder: (ShelfItem, ShelfItem) -> Bool) {
        change(id) { $0.items.sort(by: areInOrder) }
    }

    /// Drops items whose files are gone: moved to the Trash, or dragged out by the Finder.
    func dropMissing(_ id: UUID) {
        guard let shelf = shelf(id), shelf.items.contains(where: \.isMissing) else { return }
        change(id) { $0.items.removeAll(where: \.isMissing) }
    }

    // MARK: The holding folder

    /// A new folder of its own for one file the app is to hold, so names never collide.
    func holdingFolder() -> URL {
        let folder = holding.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Deletes held files nothing refers to any more: not an open shelf, not a recent one, not the last removal.
    func sweepHolding() {
        var kept = Set<String>()
        let everything = shelves + recent + [notch]
        for item in everything.flatMap(\.items) + (lastRemoved?.items.map(\.item) ?? []) where item.owned {
            if let path = item.fileURL?.path ?? item.path { kept.insert(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent) }
        }
        let folders = (try? FileManager.default.contentsOfDirectory(at: holding, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !kept.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Saving

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [weak self] in self?.saveNow() }
    }

    func saveNow() {
        saveScheduled = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Saved(shelves: shelves, recent: recent, notch: notch)) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
