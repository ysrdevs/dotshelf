import AppKit

/// The item in the menu bar: a menu of shelves, and a place to drop things.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate, NSMenuDelegate {
    static let shared = StatusItemController()

    private var item: NSStatusItem?
    private let store = ShelfStore.shared

    /// Debug: DOTSHELF_MENU=off keeps a test run out of the menu bar.
    static let disabled = App.environment["DOTSHELF_MENU"] == "off"

    func update() {
        let wanted = Preferences.shared.menuBarIcon && !Self.disabled
        if wanted, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = Self.icon()
            item.button?.toolTip = "\(App.name): drop something here to shelve it"
            item.button?.setAccessibilityLabel(App.name)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            item.menu = menu
            // The item's own window takes drops and passes them on to its delegate.
            item.button?.window?.registerForDraggedTypes(Intake.types)
            item.button?.window?.delegate = self
            self.item = item
        } else if !wanted, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    /// Three dots falling into a tray, as a template picture the menu bar inks itself.
    static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            for column in 0..<3 {
                for row in 0..<2 {
                    NSBezierPath(ovalIn: CGRect(x: 4.25 + CGFloat(column) * 3.5, y: 2.5 + CGFloat(row) * 3.5, width: 2.5, height: 2.5)).fill()
                }
            }
            let tray = NSBezierPath()
            tray.move(to: CGPoint(x: 2.25, y: 9.5))
            tray.line(to: CGPoint(x: 2.25, y: 12.5))
            tray.curve(to: CGPoint(x: 5, y: 15.25), controlPoint1: CGPoint(x: 2.25, y: 14.2), controlPoint2: CGPoint(x: 3.3, y: 15.25))
            tray.line(to: CGPoint(x: 13, y: 15.25))
            tray.curve(to: CGPoint(x: 15.75, y: 12.5), controlPoint1: CGPoint(x: 14.7, y: 15.25), controlPoint2: CGPoint(x: 15.75, y: 14.2))
            tray.line(to: CGPoint(x: 15.75, y: 9.5))
            tray.lineWidth = 1.5
            tray.lineCapStyle = .round
            tray.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        build().forEach(menu.addItem)
    }

    func build() -> [NSMenuItem] {
        let preferences = Preferences.shared
        var entries: [NSMenuItem] = []
        let newShelf = ActionItem("New Shelf", symbol: "plus.rectangle") { ShelfManager.shared.newShelf() }
        if let combo = KeyCombo(stored: preferences.newShelfKey) { Self.show(combo, on: newShelf) }
        entries.append(newShelf)
        let clipboard = ActionItem("New Shelf from Clipboard", symbol: "doc.on.clipboard", enabled: Intake.accepts(.general)) { ShelfManager.shared.shelfFromClipboard() }
        if let combo = KeyCombo(stored: preferences.clipboardKey) { Self.show(combo, on: clipboard) }
        entries.append(clipboard)

        let open = store.shelves.filter { !$0.isEmpty }
        if !open.isEmpty {
            entries.append(.separator())
            entries.append(Self.heading("Open Shelves"))
            for shelf in open {
                entries.append(ActionItem(Self.words(shelf), symbol: shelf.pinned ? "pin" : "square.stack") {
                    ShelfManager.shared.controllers[shelf.id]?.panel.orderFrontRegardless()
                })
            }
        }
        if !store.recent.isEmpty {
            entries.append(.separator())
            entries.append(Self.heading("Recently Closed"))
            for shelf in store.recent {
                entries.append(ActionItem(Self.words(shelf), symbol: "clock.arrow.circlepath") { ShelfManager.shared.reopen(shelf.id) })
            }
            entries.append(ActionItem("Clear Recently Closed") { ShelfStore.shared.clearRecent() })
        }
        entries.append(.separator())
        entries.append(ActionItem("Settings…", symbol: "gearshape", key: ",") { AppDelegate.shared?.showSettings() })
        entries.append(ActionItem(Updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…", symbol: "arrow.down.circle") { AppDelegate.shared?.checkForUpdates() })
        entries.append(.separator())
        entries.append(ActionItem("Quit \(App.name)", key: "q") { NSApp.terminate(nil) })
        return entries
    }

    private static func heading(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// A shelf in a few words: its first item and how many more.
    static func words(_ shelf: Shelf) -> String {
        guard let first = shelf.items.first else { return "Empty shelf" }
        let name = first.name.count > 34 ? String(first.name.prefix(32)) + "…" : first.name
        return shelf.items.count == 1 ? name : "\(name) and \(shelf.items.count - 1) more"
    }

    /// Shows a global shortcut beside a menu item. The item does not take the keys itself.
    private static func show(_ combo: KeyCombo, on item: NSMenuItem) {
        item.keyEquivalent = combo.label.count == 1 ? combo.label.lowercased() : ""
        item.keyEquivalentModifierMask = combo.modifiers
    }

    // MARK: Drops on the item

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Intake.accepts(sender.draggingPasteboard) ? .copy : []
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard Intake.accepts(sender.draggingPasteboard) else { return false }
        // The shelf opens just under the item, its middle below the pointer.
        var point = NSEvent.mouseLocation
        if let frame = item?.button?.window?.frame { point = CGPoint(x: frame.midX, y: frame.minY - 8 - ShelfView.headerHeight - ShelfView.compactField.height / 2) }
        let controller = ShelfManager.shared.newShelf(at: point)
        return controller.take(sender.draggingPasteboard)
    }
}
