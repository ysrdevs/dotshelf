import AppKit

/// Every open shelf's window. Shelves are opened and closed here, never by a window on its own.
@MainActor
final class ShelfManager {
    static let shared = ShelfManager()

    private(set) var controllers: [UUID: ShelfController] = [:]
    private let store = ShelfStore.shared

    /// Brings back the shelves that were open when the app last quit.
    func restore() {
        for shelf in store.shelves where controllers[shelf.id] == nil {
            if shelf.isEmpty && !shelf.pinned {
                store.close(shelf.id)
                continue
            }
            let controller = ShelfController(shelf: shelf)
            controllers[shelf.id] = controller
            controller.show(animated: false)
        }
    }

    /// Opens a shelf. With a point it appears there, under the pointer; without, where shelves usually go.
    @discardableResult
    func newShelf(items: [ShelfItem] = [], at point: CGPoint? = nil, waitingForDrop: Bool = false, inCorner: Bool = false) -> ShelfController {
        let shelf = store.open(items: items)
        let controller = ShelfController(shelf: shelf)
        controller.waitingForDrop = waitingForDrop
        controllers[shelf.id] = controller
        // In the corner for things that arrive by themselves; otherwise by the pointer.
        controller.show(at: inCorner ? nil : (point ?? cascade()), animated: !Self.offScreen)
        return controller
    }

    /// Debug: a check or a picture keeps every shelf far from the real screen.
    static let offScreen = App.scratchHome != nil && App.environment["DOTSHELF_SHOW"] != "1"

    /// Where a shelf opened from a menu goes: by the pointer, stepping aside from shelves already there.
    private func cascade() -> CGPoint? {
        var point = NSEvent.mouseLocation
        point.y -= 150
        while controllers.values.contains(where: { abs($0.panel.frame.midX - point.x) < 24 && abs($0.panel.frame.midY - (point.y - 20)) < 60 }) {
            point.x += 36
            point.y -= 28
        }
        return point
    }

    /// Takes charge of a shelf whose window was made elsewhere: the checks and the pictures do this.
    func adopt(_ controller: ShelfController) {
        controllers[controller.shelfID] = controller
    }

    func close(_ id: UUID, animated: Bool = true) {
        guard let controller = controllers.removeValue(forKey: id) else { return }
        store.close(id)
        controller.dismiss(animated: animated) {}
    }

    /// Opens a recently closed shelf again.
    func reopen(_ id: UUID) {
        guard let shelf = store.reopen(id) else { return }
        let controller = ShelfController(shelf: shelf)
        controllers[shelf.id] = controller
        controller.show()
    }

    /// A shelf holding what is on the clipboard.
    func shelfFromClipboard() {
        let controller = newShelf()
        if !controller.take(.general) {
            controller.view.flash("NOTHING")
        }
    }

    /// Adds things that arrived from outside a drag (a service, the command, a link to the app): to the shelf
    /// last used if there is one, or a new one.
    func receive(_ items: [ShelfItem]) {
        guard !items.isEmpty else { return }
        if let controller = controllers.values.max(by: { $0.shelf.created < $1.shelf.created }) {
            controller.add(items)
            controller.panel.orderFrontRegardless()
        } else {
            newShelf(items: items)
        }
    }

    /// Shelves that were asked for during a drag and never got anything go away again.
    func dragEnded() {
        for (id, controller) in controllers where controller.waitingForDrop && controller.shelf.isEmpty && !controller.shelf.pinned {
            // A moment's grace: the drop itself arrives just after the mouse comes up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak controller] in
                guard let self, let controller, controller.waitingForDrop, controller.shelf.isEmpty else { return }
                self.close(id)
            }
        }
    }

    func accentChanged() {
        controllers.values.forEach { $0.view.accentChanged() }
        NotchManager.shared.accentChanged()
        Updates.accentChanged()
    }

    func closeAll() {
        for id in Array(controllers.keys) { close(id, animated: false) }
    }
}
