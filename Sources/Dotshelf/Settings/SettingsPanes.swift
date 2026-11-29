import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A binding to one choice: reading shows what is kept, writing keeps it and tells the app at once.
@MainActor
func choice<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<Preferences, Value>) -> Binding<Value> {
    // Read here, while the pane is being put together, so that the pane is put together again when the
    // choice changes, from wherever it was changed.
    _ = Preferences.shared[keyPath: keyPath]
    return Binding(get: { Preferences.shared[keyPath: keyPath] }, set: { Choices.set(keyPath, to: $0) })
}

/// The form of one tab.
struct SettingsPane: View {
    let tab: SettingsTab
    let model: SettingsModel

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralPane(model: model)
            case .summon: SummonPane(model: model)
            case .shelves: ShelvesPane()
            case .actions: ActionsPane(model: model)
            case .about: AboutPane()
            }
        }
        .frame(width: SettingsWindow.width)
    }
}

// MARK: General

private struct GeneralPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.login != .off }, set: { model.setLogin($0) })) {
                    Text("Launch at login")
                    if model.login == .needsApproval {
                        Text("Waiting to be allowed under Login Items in System Settings")
                    } else if let error = model.loginError {
                        Text(error)
                    }
                }
                if model.login == .needsApproval {
                    LabeledContent("") {
                        Button("Open Login Items…") { LoginItem.openSystemSettings() }
                    }
                }
                Toggle(isOn: choice(\.menuBarIcon)) {
                    Text("Show in menu bar")
                    if !Preferences.shared.menuBarIcon {
                        Text("Open \(App.name) again from Spotlight or Launchpad to reach Settings")
                    }
                }
            }
            Section {
                LabeledContent("Dot color") {
                    AccentSwatches()
                }
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: choice(\.checksForUpdates))
                LabeledContent("\(App.name) \(App.version)") {
                    Button("Check Now") { Updates.check(byHand: true) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The colours the dots can be lit in, as round swatches with a ring round the chosen one.
private struct AccentSwatches: View {
    var body: some View {
        let chosen = Preferences.shared.accent
        HStack(spacing: 6) {
            ForEach(Accent.allCases) { accent in
                let color = Color(nsColor: accent.rgb.ns())
                Button {
                    Choices.set(\.accent, to: accent)
                } label: {
                    ZStack {
                        Circle().fill(color).frame(width: 18, height: 18)
                        // A hairline, so the pale swatch does not melt into a pale window.
                        Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5).frame(width: 18, height: 18)
                        Circle().strokeBorder(accent == .white ? AnyShapeStyle(Color.primary.opacity(0.45)) : AnyShapeStyle(color), lineWidth: 2)
                            .frame(width: 26, height: 26)
                            .opacity(accent == chosen ? 1 : 0)
                    }
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(accent.title)
                .accessibilityLabel(accent.title)
                .accessibilityAddTraits(accent == chosen ? .isSelected : [])
            }
        }
    }
}

// MARK: Summon

struct SummonPane: View {
    let model: SettingsModel

    var body: some View {
        let preferences = Preferences.shared
        Form {
            Section {
                Toggle("Shake while dragging", isOn: choice(\.shake))
                LabeledContent("Sensitivity") {
                    Slider(value: choice(\.shakeSensitivity), in: 0...1) {
                        EmptyView()
                    } minimumValueLabel: {
                        Text("Hard shake").font(.callout).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Slight shake").font(.callout).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Shake sensitivity")
                }
                .disabled(!preferences.shake)
                ShakePad(enabled: preferences.shake)
                    .frame(height: 88)
            }
            Section {
                // The key and its switch share a row: one thing to decide, not two.
                LabeledContent("Hold a key while dragging") {
                    Picker("Key to hold", selection: choice(\.summonKey)) {
                        ForEach(SummonKey.allCases) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!preferences.holdKey)
                    Toggle("Hold a key while dragging", isOn: choice(\.holdKey))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            Section("Notch") {
                Toggle("Tray in the notch", isOn: choice(\.notch))
                Toggle("Also on screens without a notch", isOn: choice(\.notchEverywhere))
                    .disabled(!preferences.notch)
                Toggle("Glow when a drag starts", isOn: choice(\.notchGlow))
                    .disabled(!preferences.notch)
            }
            Section("Shortcuts") {
                LabeledContent("New shelf") {
                    ShortcutRecorder(name: "New shelf", keyPath: \.newShelfKey, other: \.clipboardKey)
                }
                LabeledContent("New shelf from clipboard") {
                    ShortcutRecorder(name: "New shelf from clipboard", keyPath: \.clipboardKey, other: \.newShelfKey)
                }
            }
            Section {
                EntryList(
                    entries: preferences.excludedApps.map(Self.entry),
                    empty: "No apps",
                    selection: Binding(get: { model.selectedApp }, set: { model.selectedApp = $0 }),
                    addHelp: "Add an app",
                    removeHelp: "Remove the selected app",
                    add: chooseApps,
                    drop: Self.add(apps:),
                    remove: { id in
                        Choices.set(\.excludedApps, to: preferences.excludedApps.filter { $0 != id })
                        model.selectedApp = nil
                    }
                )
            } header: {
                ListHeading(title: "Ignored apps", caption: "No shelf is offered for a drag while one of these is in front")
            }
        }
        .formStyle(.grouped)
    }

    /// An app as a row: its icon and name when it is installed, and something readable when it is not.
    private static func entry(_ bundleID: String) -> ListEntry {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            return ListEntry(id: bundleID, icon: NSWorkspace.shared.icon(forFile: url.path), title: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, detail: nil)
        }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return ListEntry(id: bundleID, icon: NSWorkspace.shared.icon(for: .applicationBundle), title: last.prefix(1).uppercased() + last.dropFirst(), detail: "Not installed")
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Ignore"
        panel.message = "Choose apps in which shaking and the key should do nothing"
        choose(with: panel, then: Self.add(apps:))
    }

    /// Adds the apps among these files to the list, each once. Other files are passed over.
    static func add(apps urls: [URL]) {
        var apps = Preferences.shared.excludedApps
        for url in urls where url.pathExtension == "app" {
            guard let id = Bundle(url: url)?.bundleIdentifier, !apps.contains(id), id != App.bundleID else { continue }
            apps.append(id)
        }
        Choices.set(\.excludedApps, to: apps)
    }
}

/// Shows an open panel on the Settings window and hands over what was chosen.
@MainActor
private func choose(with panel: NSOpenPanel, then done: @escaping ([URL]) -> Void) {
    let finish: (NSApplication.ModalResponse) -> Void = { response in
        if response == .OK { done(panel.urls) }
    }
    if let window = SettingsWindow.shared.window {
        panel.beginSheetModal(for: window, completionHandler: finish)
    } else {
        panel.begin(completionHandler: finish)
    }
}

// MARK: Shelves

private struct ShelvesPane: View {
    var body: some View {
        Form {
            Section {
                Picker("After dragging items out", selection: choice(\.keepAfterDragOut)) {
                    Text("Remove them").tag(false)
                    Text("Keep them").tag(true)
                }
                Toggle(isOn: choice(\.alwaysCopy)) {
                    Text("Always copy, never move")
                    Text("Otherwise the Finder moves files that stay on the same disk")
                }
                Toggle("Close a shelf when it is empty", isOn: choice(\.closeWhenEmpty))
            }
            Section {
                Toggle("Haptic feedback", isOn: choice(\.haptics))
                Toggle(isOn: choice(\.screenshots)) {
                    Text("Put new screenshots on a shelf")
                    Text("macOS will ask for access to the folder screenshots are saved in")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Actions

struct ActionsPane: View {
    let model: SettingsModel

    var body: some View {
        let preferences = Preferences.shared
        // PNG and TIFF keep every pixel as it is: there is no quality to choose.
        let lossless = preferences.imageFormat == .png || preferences.imageFormat == .tiff
        Form {
            Section {
                Picker("Convert images to", selection: choice(\.imageFormat)) {
                    ForEach(ImageFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
                LabeledContent("Quality") {
                    HStack(spacing: 8) {
                        Slider(value: choice(\.imageQuality), in: 0.1...1)
                            .accessibilityLabel("Quality")
                        Text(lossless ? "100%" : "\(Int((preferences.imageQuality * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(lossless)
                .help(lossless ? "\(preferences.imageFormat.title) keeps every pixel as it is" : "Smaller files at the low end, finer pictures at the high end")
            }
            Section {
                EntryList(
                    entries: preferences.favouriteFolders.map(Self.entry),
                    empty: "No folders",
                    selection: Binding(get: { model.selectedFolder }, set: { model.selectedFolder = $0 }),
                    addHelp: "Add a folder",
                    removeHelp: "Remove the selected folder",
                    add: chooseFolders,
                    drop: Self.add(folders:),
                    remove: { path in
                        Choices.set(\.favouriteFolders, to: preferences.favouriteFolders.filter { $0 != path })
                        model.selectedFolder = nil
                    }
                )
            } header: {
                ListHeading(title: "Favourite folders", caption: "Places a shelf can send its items to")
            }
        }
        .formStyle(.grouped)
    }

    /// A folder as a row. The plain folder picture, not the folder's own: asking for that reads inside the
    /// folder, and for Desktop, Documents or Downloads macOS would stop to ask the user.
    private static func entry(_ path: String) -> ListEntry {
        let url = URL(fileURLWithPath: path)
        let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return ListEntry(id: path, icon: NSWorkspace.shared.icon(for: .folder), title: url.lastPathComponent, detail: parent)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        choose(with: panel, then: Self.add(folders:))
    }

    /// Adds the folders among these files to the list, each once. Other files, and apps, are passed over.
    static func add(folders urls: [URL]) {
        var folders = Preferences.shared.favouriteFolders
        for url in urls {
            let path = url.standardizedFileURL.path
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue, url.pathExtension != "app", !folders.contains(path) else { continue }
            folders.append(path)
        }
        Choices.set(\.favouriteFolders, to: folders)
    }
}

// MARK: About

private struct AboutPane: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
            Text(App.name)
                .font(.system(size: 26, weight: .semibold))
                .padding(.top, 6)
            Text("Version \(App.version)")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Text("A shelf for whatever you are dragging.\nShake, drop, carry on, and pick it up again.")
                .multilineTextAlignment(.center)
                .padding(.top, 14)
            HStack(spacing: 10) {
                Button("GitHub Repository") { Self.open("https://github.com/\(App.repository)") }
                Button("Releases") { Self.open("https://github.com/\(App.repository)/releases") }
            }
            .padding(.top, 18)
            Text("Free and open source, MIT licence")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 16)
        }
        .padding(.top, 22)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
    }

    private static func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

// MARK: Lists

/// A row of a list of apps or folders.
struct ListEntry: Identifiable {
    let id: String
    let icon: NSImage
    let title: String
    let detail: String?
}

/// The heading of a list, with a line under it saying what the list is for.
private struct ListHeading: View {
    let title: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(caption)
                .font(.subheadline)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
        }
    }
}

/// A small list with "+" and "−" under it, as System Settings has for such things.
private struct EntryList: View {
    let entries: [ListEntry]
    let empty: String
    @Binding var selection: String?
    let addHelp: String
    let removeHelp: String
    let add: () -> Void
    /// Files dragged onto the list from the Finder.
    let drop: ([URL]) -> Void
    let remove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                Text(empty)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            ForEach(entries) { entry in
                let selected = selection == entry.id
                HStack(spacing: 8) {
                    Image(nsImage: entry.icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                    Text(entry.title)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    if let detail = entry.detail {
                        Text(detail)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                    }
                }
                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 6)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .selectedContentBackgroundColor)).opacity(selected ? 1 : 0))
                .contentShape(Rectangle())
                .onTapGesture { selection = selected ? nil : entry.id }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider()
                .padding(.top, 6)
                .padding(.bottom, 4)
            HStack(spacing: 2) {
                Button(action: add) {
                    Image(systemName: "plus").frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .help(addHelp)
                .accessibilityLabel(addHelp)
                Button {
                    if let selection { remove(selection) }
                } label: {
                    Image(systemName: "minus").frame(width: 24, height: 20).contentShape(Rectangle())
                }
                .disabled(selection == nil || !entries.contains { $0.id == selection })
                .help(removeHelp)
                .accessibilityLabel(removeHelp)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls.filter(\.isFileURL))
            return urls.contains(where: \.isFileURL)
        }
    }
}
