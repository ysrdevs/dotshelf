import AppKit
import Observation

/// Where the app keeps what it must remember, and what it is called.
enum App {
    static let name = "Dotshelf"
    static let bundleID = "com.ysr.dotshelf"
    static let repository = "ysrdevs/dotshelf"

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static let environment = ProcessInfo.processInfo.environment

    /// Debug: DOTSHELF_HOME=<folder> keeps a run's shelves, held files and settings in that folder, away from the
    /// real ones. Every automated run sets it.
    static let scratchHome: URL? = environment["DOTSHELF_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// The folder for shelves and held files.
    static let home: URL = {
        let folder = scratchHome ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

/// Settings as keys and values: the user's defaults, or a file in the scratch folder for a test run.
final class SettingsStore {
    private let defaults: UserDefaults?
    private let file: URL?
    private var values: [String: Any] = [:]

    init() {
        if let scratch = App.scratchHome {
            defaults = nil
            file = scratch.appendingPathComponent("settings.plist")
            if let data = try? Data(contentsOf: file!), let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                values = read
            }
        } else {
            defaults = .standard
            file = nil
        }
    }

    func object(_ key: String) -> Any? {
        defaults?.object(forKey: key) ?? values[key]
    }

    func set(_ value: Any?, for key: String) {
        if let defaults {
            defaults.set(value, forKey: key)
            return
        }
        values[key] = value
        if let file, let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// A key held while dragging that asks for a shelf.
enum SummonKey: String, CaseIterable, Identifiable {
    case shift, control, option, command

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shift: return "Shift ⇧"
        case .control: return "Control ⌃"
        case .option: return "Option ⌥"
        case .command: return "Command ⌘"
        }
    }

    var flag: NSEvent.ModifierFlags {
        switch self {
        case .shift: return .shift
        case .control: return .control
        case .option: return .option
        case .command: return .command
        }
    }
}

/// The picture format images are converted to.
enum ImageFormat: String, CaseIterable, Identifiable {
    case jpeg, png, heic, tiff

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }
}

/// Everything the user can choose. A change is kept at once.
///
/// Debug: DOTSHELF_SET="key=value,key=value" sets choices for one run without keeping them, so a test never
/// changes what the user chose.
@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let store = SettingsStore()
    @ObservationIgnored private var fixed: [String: String] = [:]

    var accent: Accent { didSet { save("accent", accent.rawValue) } }

    // Asking for a shelf
    var shake: Bool { didSet { save("shake", shake) } }
    /// 0 needs a hard shake, 1 a slight one.
    var shakeSensitivity: Double { didSet { save("shakeSensitivity", shakeSensitivity) } }
    var holdKey: Bool { didSet { save("holdKey", holdKey) } }
    var summonKey: SummonKey { didSet { save("summonKey", summonKey.rawValue) } }
    var notch: Bool { didSet { save("notch", notch) } }
    /// A tray at the top of screens that have no notch, too.
    var notchEverywhere: Bool { didSet { save("notchEverywhere", notchEverywhere) } }
    var notchGlow: Bool { didSet { save("notchGlow", notchGlow) } }
    var menuBarIcon: Bool { didSet { save("menuBarIcon", menuBarIcon) } }
    var excludedApps: [String] { didSet { save("excludedApps", excludedApps) } }

    // What a shelf does
    var alwaysCopy: Bool { didSet { save("alwaysCopy", alwaysCopy) } }
    var keepAfterDragOut: Bool { didSet { save("keepAfterDragOut", keepAfterDragOut) } }
    var closeWhenEmpty: Bool { didSet { save("closeWhenEmpty", closeWhenEmpty) } }
    var haptics: Bool { didSet { save("haptics", haptics) } }
    var screenshots: Bool { didSet { save("screenshots", screenshots) } }

    // Actions
    var imageFormat: ImageFormat { didSet { save("imageFormat", imageFormat.rawValue) } }
    var imageQuality: Double { didSet { save("imageQuality", imageQuality) } }
    var favouriteFolders: [String] { didSet { save("favouriteFolders", favouriteFolders) } }

    // Shortcuts, as "keyCode:modifiers" or empty for none.
    var newShelfKey: String { didSet { save("newShelfKey", newShelfKey) } }
    var clipboardKey: String { didSet { save("clipboardKey", clipboardKey) } }

    var checksForUpdates: Bool { didSet { save("checksForUpdates", checksForUpdates) } }
    var welcomed: Bool { didSet { save("welcomed", welcomed) } }

    private init() {
        var fixed: [String: String] = [:]
        for pair in (App.environment["DOTSHELF_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fixed[parts[0]] = parts[1] }
        }
        let store = store
        func text(_ key: String) -> String? { fixed[key] ?? store.object(key) as? String }
        func flag(_ key: String, _ usual: Bool) -> Bool {
            if let value = fixed[key] { return value == "on" || value == "true" || value == "1" }
            return store.object(key) as? Bool ?? usual
        }
        func number(_ key: String, _ usual: Double) -> Double {
            if let value = fixed[key].flatMap(Double.init) { return value }
            return store.object(key) as? Double ?? usual
        }
        func list(_ key: String) -> [String] {
            if let value = fixed[key] { return value.split(separator: "|").map(String.init) }
            return store.object(key) as? [String] ?? []
        }
        accent = text("accent").flatMap(Accent.init(rawValue:)) ?? .amber
        shake = flag("shake", true)
        shakeSensitivity = min(max(number("shakeSensitivity", 0.5), 0), 1)
        holdKey = flag("holdKey", false)
        summonKey = text("summonKey").flatMap(SummonKey.init(rawValue:)) ?? .shift
        notch = flag("notch", true)
        notchEverywhere = flag("notchEverywhere", false)
        notchGlow = flag("notchGlow", true)
        menuBarIcon = flag("menuBarIcon", true)
        excludedApps = list("excludedApps")
        alwaysCopy = flag("alwaysCopy", false)
        keepAfterDragOut = flag("keepAfterDragOut", false)
        closeWhenEmpty = flag("closeWhenEmpty", true)
        haptics = flag("haptics", true)
        screenshots = flag("screenshots", false)
        imageFormat = text("imageFormat").flatMap(ImageFormat.init(rawValue:)) ?? .jpeg
        imageQuality = min(max(number("imageQuality", 0.82), 0.1), 1)
        favouriteFolders = list("favouriteFolders")
        newShelfKey = text("newShelfKey") ?? KeyCombo.usualNewShelf.stored
        clipboardKey = text("clipboardKey") ?? KeyCombo.usualClipboard.stored
        checksForUpdates = flag("checksForUpdates", true)
        welcomed = flag("welcomed", false)
        self.fixed = fixed
    }

    private func save(_ key: String, _ value: Any) {
        guard fixed[key] == nil else { return }
        store.set(value, for: key)
    }

    /// Other things kept beside the choices: when an update was last looked for, and the like.
    func note(_ key: String) -> Any? { store.object(key) }
    func setNote(_ value: Any?, for key: String) { store.set(value, for: key) }
}
