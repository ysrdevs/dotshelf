import AppKit

/// Things a shelf can do to its items beyond holding them.
@MainActor
enum Actions {
    /// The menu entries that fit these items.
    static func entries(for items: [ShelfItem], on controller: ShelfController) -> [NSMenuItem] {
        []
    }
}
