import AppKit

extension Notification.Name {
    /// Something a shelf could take started being dragged, anywhere on the Mac.
    static let dragBegan = Notification.Name("DragBegan")
    static let dragEnded = Notification.Name("DragEnded")
}

/// Watches drags all over the Mac for the signs that a shelf is wanted: a shake, or a key held down.
///
/// It listens to mouse movement only, which macOS lets any app do without asking, and only while the button
/// is down. What is being dragged is never read here: the drag pasteboard's counter says a drag began, and its
/// list of kinds says whether a shelf could take it.
@MainActor
final class DragWatcher {
    static let shared = DragWatcher()

    private var monitors: [Any] = []
    private var detector = ShakeDetector()
    private var countAtMouseDown = 0
    private(set) var dragging = false
    private var summoned = false
    private var lastLook: TimeInterval = 0
    private let pasteboard: NSPasteboard
    /// What a shake or a held key asks for. The checks put their own in.
    var summon: (CGPoint) -> Void = { ShelfManager.shared.newShelf(at: $0, waitingForDrop: true) }
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    init(pasteboard: NSPasteboard = NSPasteboard(name: .drag)) {
        self.pasteboard = pasteboard
    }

    /// Debug: DOTSHELF_SUMMON=off leaves the watcher out, so a test run never reacts to the real pointer.
    static let disabled = App.environment["DOTSHELF_SUMMON"] == "off"

    func start() {
        guard monitors.isEmpty, !Self.disabled else { return }
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        }
        let moved = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDragged(to: NSEvent.mouseLocation, at: event.timestamp, flags: event.modifierFlags) }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseUp() }
        }
        monitors = [down, moved, up].compactMap { $0 }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func mouseDown() {
        countAtMouseDown = pasteboard.changeCount
        dragging = false
        summoned = false
        lastLook = 0
        detector.reset()
        detector.sensitivity = Preferences.shared.shakeSensitivity
    }

    func mouseDragged(to point: CGPoint, at time: TimeInterval, flags: NSEvent.ModifierFlags) {
        if !dragging, time - lastLook > 0.06 {
            lastLook = time
            lookForDrag()
        }
        if dragging { NotchManager.shared.dragMoved(to: point) }
        guard !summoned else { return }
        let preferences = Preferences.shared
        var wanted = false
        if preferences.shake, detector.feed(x: point.x, y: point.y, at: time) { wanted = true }
        if preferences.holdKey, dragging, flags.contains(preferences.summonKey.flag) { wanted = true }
        guard wanted else { return }
        // A shake can come before the look above has seen the drag.
        if !dragging { lookForDrag() }
        guard dragging, !isExcluded else { return }
        summoned = true
        summon(point)
    }

    private func lookForDrag() {
        guard pasteboard.changeCount != countAtMouseDown, Intake.accepts(pasteboard) else { return }
        dragging = true
        NotificationCenter.default.post(name: .dragBegan, object: nil)
    }

    func mouseUp() {
        guard dragging else { return }
        dragging = false
        NotificationCenter.default.post(name: .dragEnded, object: nil)
        ShelfManager.shared.dragEnded()
    }

    /// True when the app in front is one the user said to leave alone.
    private var isExcluded: Bool {
        guard let id = frontApp() else { return false }
        return Preferences.shared.excludedApps.contains(id)
    }
}
