import AppKit

/// Puts new screenshots on a shelf, when the user asked for that.
///
/// It asks Spotlight to say when a screenshot appears in the folder screenshots are saved to. Nothing is read
/// until then, and nothing at all while the setting is off.
@MainActor
final class ScreenshotWatcher {
    static let shared = ScreenshotWatcher()

    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var since = Date()
    /// The shelf screenshots are collected on, while it stays open.
    private(set) var shelfID: UUID?

    /// The folder macOS saves screenshots to: the one chosen in the Screenshot app, or the Desktop.
    static var folder: URL {
        if let chosen = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !chosen.isEmpty {
            return URL(fileURLWithPath: (chosen as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    /// Starts or stops watching to match the setting.
    func update() {
        let wanted = Preferences.shared.screenshots && App.scratchHome == nil
        if wanted, query == nil {
            since = Date()
            let query = NSMetadataQuery()
            query.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
            query.searchScopes = [Self.folder]
            observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidUpdate, object: query, queue: .main) { [weak self] note in
                let added = note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] ?? []
                let found = added.compactMap { item -> (URL, Date)? in
                    guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return nil }
                    let made = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date ?? Date()
                    return (URL(fileURLWithPath: path), made)
                }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for (url, made) in found where made >= self.since { self.arrived(url) }
                }
            }
            query.start()
            self.query = query
        } else if !wanted, let query {
            query.stop()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            self.query = nil
        }
    }

    /// A screenshot was taken: it goes on the screenshots' shelf, which opens in the corner if it is not there.
    func arrived(_ url: URL) {
        let item = ShelfItem.file(url)
        if let shelfID, let controller = ShelfManager.shared.controllers[shelfID] {
            controller.add([item])
            return
        }
        let controller = ShelfManager.shared.newShelf(items: [item], inCorner: true)
        shelfID = controller.shelfID
    }
}
