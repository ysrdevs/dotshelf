import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?

    private var pendingFiles: [URL] = []
    private var launched = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        launched = true
        NSApp.servicesProvider = self
        MainMenu.install()

        if DebugTools.runIfAsked() { return }

        StatusItemController.shared.update()
        DragWatcher.shared.start()
        NotchManager.shared.start()
        ScreenshotWatcher.shared.update()
        Updates.start()
        // A changed setting reaches the parts that are not asked each time they act.
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                NotchManager.shared.update()
                ScreenshotWatcher.shared.update()
            }
        }
        registerHotKeys()
        ShelfManager.shared.restore()
        if !pendingFiles.isEmpty {
            ShelfManager.shared.receive(pendingFiles.map { ShelfItem.file($0) })
            pendingFiles = []
        }
        WelcomeWindow.shared.showIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ShelfStore.shared.saveNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again while it runs (from Spotlight or the Finder) gives a new shelf.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // With the menu bar item switched off, this is the way back to Settings.
        if !Preferences.shared.menuBarIcon { showSettings(); return false }
        ShelfManager.shared.newShelf()
        return false
    }

    func registerHotKeys() {
        let preferences = Preferences.shared
        HotKeys.shared.set(1, KeyCombo(stored: preferences.newShelfKey)) { ShelfManager.shared.newShelf(at: NSEvent.mouseLocation) }
        HotKeys.shared.set(2, KeyCombo(stored: preferences.clipboardKey)) { ShelfManager.shared.shelfFromClipboard() }
    }

    // MARK: Things sent to the app

    /// Files opened with the app: `open -a Dotshelf file`, or dropped on its icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        var files: [URL] = []
        var items: [ShelfItem] = []
        for url in urls {
            if url.isFileURL {
                files.append(url)
            } else if url.scheme == "dotshelf" {
                items.append(contentsOf: Self.items(fromLink: url))
            }
        }
        items.append(contentsOf: files.map { ShelfItem.file($0) })
        if launched {
            ShelfManager.shared.receive(items)
        } else {
            pendingFiles.append(contentsOf: files)
        }
    }

    /// dotshelf://add?path=/a/file&path=/another&text=some%20words&url=https://example.com
    static func items(fromLink url: URL) -> [ShelfItem] {
        guard url.host == "add", let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        return query.compactMap { entry in
            guard let value = entry.value, !value.isEmpty else { return nil }
            switch entry.name {
            case "path": return FileManager.default.fileExists(atPath: value) ? ShelfItem.file(URL(fileURLWithPath: value)) : nil
            case "text": return ShelfItem.text(value)
            case "url": return URL(string: value).map { ShelfItem.link($0, title: nil) }
            default: return nil
            }
        }
    }

    /// The Services menu's "Add to Dotshelf".
    @objc func addToShelf(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let items = Intake.read(pasteboard) { ShelfManager.shared.receive([$0]) }
        ShelfManager.shared.receive(items)
    }

    func showSettings() {
        SettingsWindow.shared.show()
    }

    func checkForUpdates() {
        Updates.check(byHand: true)
    }
}
