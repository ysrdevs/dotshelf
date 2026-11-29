import AppKit
import Observation
import SwiftUI

extension Notification.Name {
    /// A choice in Settings changed. Posted on the main thread once the change is kept and the parts of the app
    /// that Settings knows of have been told.
    static let settingsChanged = Notification.Name("SettingsChanged")
}

/// Changes a choice and tells the app, so that every change takes effect at once.
@MainActor
enum Choices {
    static func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<Preferences, Value>, to value: Value) {
        let preferences = Preferences.shared
        guard preferences[keyPath: keyPath] != value else { return }
        preferences[keyPath: keyPath] = value
        changed(keyPath)
    }

    /// Says that a choice was changed (by `set`, or directly).
    static func changed(_ keyPath: AnyKeyPath) {
        if keyPath == \Preferences.accent {
            ShelfManager.shared.accentChanged()
        } else if keyPath == \Preferences.menuBarIcon {
            StatusItemController.shared.update()
        } else if keyPath == \Preferences.newShelfKey || keyPath == \Preferences.clipboardKey {
            AppDelegate.shared?.registerHotKeys()
        }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

/// The parts of Settings.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, summon, shelves, actions, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .summon: return "Summon"
        case .shelves: return "Shelves"
        case .actions: return "Actions"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .summon: return "hand.draw"
        case .shelves: return "tray.full"
        case .actions: return "wand.and.stars"
        case .about: return "info.circle"
        }
    }

    var toolbarID: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }
}

/// What the panes show that is not a kept choice.
@MainActor
@Observable
final class SettingsModel {
    var login = LoginItem.State.off
    var loginError: String?
    var selectedApp: String?
    var selectedFolder: String?

    /// Looks again at what macOS says, which the user may have changed in System Settings meanwhile.
    func refresh() {
        login = LoginItem.state
        if login != .off { loginError = nil }
    }

    func setLogin(_ on: Bool) {
        loginError = LoginItem.set(on)
        refresh()
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    /// The things that change how tall a pane is. A slider that moves does not; a list that grows does.
    var shape: String {
        let preferences = Preferences.shared
        return "\(preferences.excludedApps.count)|\(preferences.favouriteFolders.count)|\(preferences.menuBarIcon)|\(login)|\(loginError ?? "")"
    }
}

/// A window that can be kept off every screen, for pictures and checks.
final class SettingsPanelWindow: NSWindow {
    var staysOffScreen = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        staysOffScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// The Settings window: a strip of tabs in the toolbar, as Mac apps have, and a form under it. It is made
/// when asked for and let go of when closed, so an app that mostly sits in the menu bar carries none of it.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let shared = SettingsWindow()
    static let width: CGFloat = 520

    private(set) var window: SettingsPanelWindow?
    private var host: NSHostingView<SettingsPane>?
    private var model = SettingsModel()
    private var observer: NSObjectProtocol?
    private var shape = ""
    private(set) var tab = SettingsTab.general

    /// Opens Settings in front of everything. The app has no Dock icon, so it is made the active app here:
    /// the window needs the keyboard.
    func show() {
        show(nil)
    }

    func show(_ wanted: SettingsTab?) {
        let fresh = window == nil
        let window = window ?? make()
        if let wanted { select(wanted, animated: false) }
        if fresh { place(window) }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens Settings far off every screen and without making the app active: for pictures and checks only.
    @discardableResult
    func openOffScreen(_ wanted: SettingsTab, appearance: NSAppearance? = nil) -> NSWindow {
        close()
        let window = make(offScreen: true)
        window.appearance = appearance
        select(wanted, animated: false)
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        // Only if it truly stayed out there: nothing may flash up in front of anyone.
        if window.frame.maxX < -10_000 { window.orderFrontRegardless() }
        return window
    }

    func close() {
        window?.close()
    }

    var isOpen: Bool { window != nil }

    // MARK: Making the window

    private func make(offScreen: Bool = false) -> SettingsPanelWindow {
        let window = SettingsPanelWindow(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 360), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.staysOffScreen = offScreen
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.moveToActiveSpace]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.toolbarStyle = .preference
        let toolbar = NSToolbar(identifier: "DotshelfSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = false }
        window.toolbar = toolbar

        model.refresh()
        let remembered = (Preferences.shared.note("settingsTab") as? String).flatMap(SettingsTab.init(rawValue:))
        tab = remembered ?? .general
        let host = NSHostingView(rootView: SettingsPane(tab: tab, model: model))
        // The window is sized here, from what a pane needs; the hosting view must not also try.
        host.sizingOptions = []
        window.contentView = host
        self.host = host
        self.window = window
        toolbar.selectedItemIdentifier = tab.toolbarID
        window.title = tab.title
        fit(animated: false)

        // A list that grew or a caption that appeared changes what the pane needs. Most changes do not, and
        // measuring a pane is not free: a slider being dragged must not set it off.
        shape = model.shape
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.shape != self.shape else { return }
                self.shape = self.model.shape
                self.fit(animated: true)
            }
        }
        return window
    }

    /// Where it was last time, if that is still on a screen; otherwise the upper middle of the main screen.
    private func place(_ window: NSWindow) {
        if let corner = Preferences.shared.note("settingsCorner") as? [Double], corner.count == 2 {
            let frame = CGRect(x: corner[0], y: corner[1] - window.frame.height, width: window.frame.width, height: window.frame.height)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(frame).width > 120 && $0.visibleFrame.contains(CGPoint(x: frame.midX, y: frame.maxY - 20)) }) {
                window.setFrame(frame, display: false)
                return
            }
        }
        window.center()
    }

    // MARK: Tabs

    func select(_ wanted: SettingsTab, animated: Bool) {
        guard let window, let host else { return }
        tab = wanted
        window.toolbar?.selectedItemIdentifier = wanted.toolbarID
        window.title = wanted.title
        host.rootView = SettingsPane(tab: wanted, model: model)
        fit(animated: animated)
        Preferences.shared.setNote(wanted.rawValue, for: "settingsTab")
    }

    /// How tall the form of a tab is when nothing of it has to scroll.
    func height(of tab: SettingsTab) -> CGFloat {
        let probe = NSHostingView(rootView: SettingsPane(tab: tab, model: model).fixedSize(horizontal: false, vertical: true))
        return probe.fittingSize.height.rounded(.up)
    }

    /// Sizes the window to the tab, keeping its top left corner where it is. A form taller than the screen
    /// is left to scroll.
    private func fit(animated: Bool) {
        guard let window else { return }
        var height = height(of: tab)
        if !window.staysOffScreen, let screen = window.screen ?? NSScreen.main {
            let chrome = window.frame.height - window.contentLayoutRect.height
            height = min(height, screen.visibleFrame.height - chrome - 16)
        }
        var frame = window.frameRect(forContentRect: CGRect(x: 0, y: 0, width: Self.width, height: max(height, 120)))
        guard abs(frame.height - window.frame.height) > 0.5 || abs(frame.width - window.frame.width) > 0.5 else { return }
        frame.origin = CGPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true, animate: animated && window.isVisible && !window.staysOffScreen && !DotField.still)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarID)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarID)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarID)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: itemIdentifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(tabChosen(_:))
        return item
    }

    @objc private func tabChosen(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: sender.itemIdentifier.rawValue) else { return }
        select(tab, animated: true)
    }

    // MARK: The window's life

    func windowDidBecomeKey(_ notification: Notification) {
        refresh()
    }

    /// Looks again at what macOS says about the login item, and gives the pane the room that needs.
    private func refresh() {
        model.refresh()
        guard model.shape != shape else { return }
        shape = model.shape
        fit(animated: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let window, !window.staysOffScreen {
            Preferences.shared.setNote([Double(window.frame.minX), Double(window.frame.maxY)], for: "settingsCorner")
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // Taking the form away ends a shortcut that was being typed; the views go with the window.
        window?.contentView = nil
        host = nil
        window = nil
        model = SettingsModel()
    }
}
