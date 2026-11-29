import AppKit
import Carbon.HIToolbox

/// Pictures of the Settings and welcome windows, taken from the windows' own views while they sit far off
/// every screen:
///
///     DOTSHELF_HOME=<scratch> DOTSHELF_CAPTURE_SETTINGS=out.png DOTSHELF_SETTINGS_TAB=summon Dotshelf
///     DOTSHELF_HOME=<scratch> DOTSHELF_CAPTURE_WELCOME=out.png Dotshelf
///
/// DOTSHELF_APPEARANCE=light or dark chooses how Settings is drawn (the system's way otherwise);
/// DOTSHELF_BACKDROP=none leaves the made-up desktop out; DOTSHELF_PAD=shake shows the try-it pad mid-shake.
/// Lists are filled with DOTSHELF_SET, so a picture never shows what the user really chose.
@MainActor
enum SettingsDebug {
    static func runIfAsked() -> Bool {
        let settings = App.environment["DOTSHELF_CAPTURE_SETTINGS"]
        let welcome = App.environment["DOTSHELF_CAPTURE_WELCOME"]
        guard settings != nil || welcome != nil else { return false }
        guard App.scratchHome != nil else {
            print("Set DOTSHELF_HOME to a scratch folder first.")
            exit(2)
        }
        DispatchQueue.main.async {
            if let settings { captureSettings(to: settings) } else if let welcome { captureWelcome(to: welcome) }
        }
        return true
    }

    private static var wait: Double { Double(App.environment["DOTSHELF_CAPTURE_DELAY"] ?? "") ?? 1.0 }
    private static var plain: Bool { App.environment["DOTSHELF_BACKDROP"] == "none" }

    private static func captureSettings(to path: String) {
        let tab = SettingsTab(rawValue: App.environment["DOTSHELF_SETTINGS_TAB"] ?? "") ?? .general
        var appearance: NSAppearance?
        switch App.environment["DOTSHELF_APPEARANCE"] {
        case "light": appearance = NSAppearance(named: .aqua)
        case "dark": appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        let window = SettingsWindow.shared.openOffScreen(tab, appearance: appearance)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            // The window's frame view holds the title bar and the tabs as well as the form.
            let view = window.contentView?.superview ?? window.contentView!
            view.layoutSubtreeIfNeeded()
            let ok = write(Capture.image(of: view), to: path, backdrop: plain ? nil : .desk)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }

    private static func captureWelcome(to path: String) {
        let view = WelcomeWindow.shared.openOffScreen()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            view.layoutSubtreeIfNeeded()
            let ok = Capture.write(view, to: path, backdrop: plain ? nil : .desk)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }

    /// Writes a picture of a whole window, on a made-up desktop with the shadow a window has.
    private static func write(_ image: CGImage?, to path: String, backdrop: Capture.Backdrop?, margin: CGFloat = 56) -> Bool {
        guard let image else { return false }
        let scale = Look.fixedScale ?? 2
        var result = image
        if let backdrop {
            let inner = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            let size = CGSize(width: inner.width + margin * 2, height: inner.height + margin * 2)
            guard let composed = Dots.bitmap(size: size, scale: scale, { context in
                Capture.draw(backdrop, in: context, size: size)
                // The frame view is square: the round corners of a window on screen are cut by the window
                // server, so here they are cut by hand.
                let rect = CGRect(x: margin, y: margin, width: inner.width, height: inner.height)
                let shape = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale, color: NSColor.black.withAlphaComponent(0.45).cgColor)
                context.setFillColor(NSColor.black.cgColor)
                context.addPath(shape)
                context.fillPath()
                context.restoreGState()
                context.addPath(shape)
                context.clip()
                // The bitmap's first row is the top of the window; this context counts downwards too.
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: inner))
            }) else { return false }
            result = composed
        }
        let rep = NSBitmapImageRep(cgImage: result)
        rep.size = CGSize(width: CGFloat(result.width) / scale, height: CGFloat(result.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}

/// Checks of Settings and the welcome: `Dotshelf --self-test settings`, in a scratch home.
@MainActor
enum SettingsSelfTest {
    /// The choices the second run is started with, to see that they win and are not kept.
    private static let fixedForChild = "accent=pink,haptics=off,imageQuality=0.55,shakeSensitivity=0.9,summonKey=option,favouriteFolders=/Users/demo/Projects|/Users/demo/Invoices"

    static func run() async -> Int {
        switch App.environment["DOTSHELF_SETTINGS_CHILD"] {
        case "fixed":
            fixedChoices()
            return SelfTest.failed
        case "recording":
            await liveRecorders()
            return SelfTest.failed
        default: break
        }
        roundTrip()
        fixedChoicesInSecondRun()
        liveRecordersInSecondRun()
        keyCombos()
        recorder()
        keyCatcher()
        pad()
        await windows()
        await release()
        await welcome()
        print(SelfTest.failed == 0 ? "settings: all \(SelfTest.count) checks passed" : "settings: \(SelfTest.failed) of \(SelfTest.count) checks FAILED")
        return SelfTest.failed
    }

    /// What a store made now reads from the scratch home: what was really kept.
    private static func kept(_ key: String) -> Any? { SettingsStore().object(key) }

    // MARK: Choices

    private static func roundTrip() {
        let preferences = Preferences.shared
        let file = App.scratchHome!.appendingPathComponent("settings.plist")
        var posted = 0
        let observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: nil) { _ in posted += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        Choices.set(\.closeWhenEmpty, to: !preferences.closeWhenEmpty)
        SelfTest.check(kept("closeWhenEmpty") as? Bool == preferences.closeWhenEmpty, "a switch is kept and a new store reads it back")
        SelfTest.check(FileManager.default.fileExists(atPath: file.path), "settings are kept inside the scratch home")
        SelfTest.check(posted == 1, "a change posts settingsChanged once")
        Choices.set(\.closeWhenEmpty, to: preferences.closeWhenEmpty)
        SelfTest.check(posted == 1, "setting a choice to what it already is posts nothing")
        Choices.set(\.closeWhenEmpty, to: !preferences.closeWhenEmpty)

        Choices.set(\.shakeSensitivity, to: 0.25)
        SelfTest.check(kept("shakeSensitivity") as? Double == 0.25, "a slider's value is kept")
        Choices.set(\.shakeSensitivity, to: 0.5)

        Choices.set(\.accent, to: .green)
        SelfTest.check(kept("accent") as? String == "green" && Look.accent == Accent.green.rgb, "the dot colour is kept and is the colour drawn with at once")
        Choices.set(\.accent, to: .blue)

        Choices.set(\.imageFormat, to: .heic)
        Choices.set(\.summonKey, to: .command)
        SelfTest.check(kept("imageFormat") as? String == "heic" && kept("summonKey") as? String == "command", "picker choices are kept by name")
        Choices.set(\.imageFormat, to: .jpeg)
        Choices.set(\.summonKey, to: .shift)

        Choices.set(\.excludedApps, to: ["com.example.sketchpad", "com.example.terminal"])
        Choices.set(\.favouriteFolders, to: ["/Users/demo/Projects"])
        SelfTest.check(kept("excludedApps") as? [String] == ["com.example.sketchpad", "com.example.terminal"] && kept("favouriteFolders") as? [String] == ["/Users/demo/Projects"], "lists of apps and folders are kept in order")
        Choices.set(\.excludedApps, to: [])
        Choices.set(\.favouriteFolders, to: [])
        SelfTest.check((kept("excludedApps") as? [String])?.isEmpty == true, "an emptied list is kept empty")

        Choices.set(\.newShelfKey, to: "")
        SelfTest.check(kept("newShelfKey") as? String == "" && KeyCombo(stored: preferences.newShelfKey) == nil, "a cleared shortcut is kept as none")
        Choices.set(\.newShelfKey, to: KeyCombo.usualNewShelf.stored)
        SelfTest.check(kept("newShelfKey") as? String == KeyCombo.usualNewShelf.stored, "a shortcut is kept in its stored form")
    }

    /// Starts this program again with DOTSHELF_SET, in the same scratch home, and lets it check itself.
    private static func fixedChoicesInSecondRun() {
        guard App.environment["DOTSHELF_SET"] == nil else {
            // This run was itself given choices: check those here, as the second run would.
            fixedChoices()
            return
        }
        // Known values on disk first, different from the fixed ones. A choice is only written when it
        // changes, so each is changed twice.
        Choices.set(\.accent, to: .green)
        Choices.set(\.accent, to: .blue)
        Choices.set(\.haptics, to: false)
        Choices.set(\.haptics, to: true)
        Choices.set(\.imageQuality, to: 0.6)
        Choices.set(\.imageQuality, to: 0.7)
        let passed = secondRun("fixed", adding: ["DOTSHELF_SET": fixedForChild])
        SelfTest.check(passed, "DOTSHELF_SET values win in a second run and that run's checks pass")
        SelfTest.check(kept("accent") as? String == "blue" && kept("haptics") as? Bool == true && kept("imageQuality") as? Double == 0.7, "after that run the kept choices are what they were")
        SelfTest.check(kept("summonKey") as? String != "option" && (kept("favouriteFolders") as? [String])?.contains("/Users/demo/Projects") != true, "nothing of DOTSHELF_SET was written to the settings")
    }

    /// Runs this program again in the same scratch home, with more switches, to check what only a fresh run
    /// can show. Its lines are printed with ours; true if it ran its checks and all passed.
    private static func secondRun(_ kind: String, adding switches: [String: String]) -> Bool {
        guard let program = Bundle.main.executableURL else { return false }
        let child = Process()
        child.executableURL = program
        child.arguments = ["--self-test", "settings"]
        var environment = App.environment
        environment["DOTSHELF_SETTINGS_CHILD"] = kind
        environment.merge(switches) { $1 }
        child.environment = environment
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return false }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        child.waitUntilExit()
        for line in output.split(separator: "\n") { print("     second run: \(line)") }
        return child.terminationStatus == 0 && output.contains("ok   ") && !output.contains("FAILED")
    }

    /// The shortcut fields of the real Summon tab, from a key press to the kept choice. Their state lives
    /// inside the form, where a check cannot click, so a second run starts with both fields recording.
    private static func liveRecordersInSecondRun() {
        Choices.set(\.newShelfKey, to: KeyCombo.usualNewShelf.stored)
        Choices.set(\.clipboardKey, to: KeyCombo.usualClipboard.stored)
        let passed = secondRun("recording", adding: ["DOTSHELF_RECORDER": "on"])
        SelfTest.check(passed, "the shortcut fields of the real form record, refuse and clear in a second run")
        SelfTest.check(kept("newShelfKey") as? String == "40:786432:K" && kept("clipboardKey") as? String == "", "what was typed there is what is kept")
        Choices.set(\.newShelfKey, to: KeyCombo.usualNewShelf.stored)
        Choices.set(\.clipboardKey, to: KeyCombo.usualClipboard.stored)
    }

    private static func liveRecorders() async {
        let preferences = Preferences.shared
        let window = SettingsWindow.shared.openOffScreen(.summon)
        await pause(0.4)
        let catchers = views(KeyCatcherView.self, in: window.contentView)
        SelfTest.check(catchers.count == 2 && catchers.allSatisfy(\.recording), "both fields of the form are recording")
        guard catchers.count == 2 else { return }
        // Which field is which shows in what a key changes: hand each press to the views in turn.
        let before = (preferences.newShelfKey, preferences.clipboardKey)
        catchers.forEach { $0.keyDown(with: key(kVK_ANSI_K, "k", [])) }
        await pause(0.1)
        SelfTest.check((preferences.newShelfKey, preferences.clipboardKey) == before && catchers.allSatisfy(\.recording), "a bare key changes nothing and the fields go on recording")
        catchers.forEach { $0.keyDown(with: key(kVK_ANSI_V, "v", [.control, .option])) }
        await pause(0.1)
        SelfTest.check(preferences.newShelfKey == before.0 && preferences.clipboardKey == before.1, "the keys of the other shortcut are not given to New shelf")
        // One field took ⌃⌥V as its own again and stopped; the other refused it and still records.
        let open = catchers.filter(\.recording)
        SelfTest.check(open.count == 1, "the field that was given its own keys again is done")
        open.first?.keyDown(with: key(kVK_ANSI_K, "k", [.control, .option]))
        await pause(0.1)
        SelfTest.check(preferences.newShelfKey == "40:786432:K" && KeyCombo(stored: preferences.newShelfKey)?.display == "⌃⌥K", "⌃⌥K typed into New shelf is the shortcut now (\(preferences.newShelfKey))")
        SelfTest.check(catchers.allSatisfy { !$0.recording }, "and the field has stopped recording")
        SelfTest.check(kept("newShelfKey") as? String == "40:786432:K", "and it is kept")
        // Clearing has its own way in: the cross calls the same thing Delete does.
        Choices.set(\.clipboardKey, to: "")
        SelfTest.check(KeyCombo(stored: preferences.clipboardKey) == nil && kept("clipboardKey") as? String == "", "a cleared shortcut is none, and kept so")
        SettingsWindow.shared.close()
    }

    /// In a run with DOTSHELF_SET: every value given is the one in use, and changing it is not kept.
    private static func fixedChoices() {
        var fixed: [String: String] = [:]
        for pair in (App.environment["DOTSHELF_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fixed[parts[0]] = parts[1] }
        }
        let preferences = Preferences.shared
        if let value = fixed["accent"] {
            let before = kept("accent") as? String
            SelfTest.check(preferences.accent.rawValue == value, "DOTSHELF_SET accent=\(value) is the colour in use")
            Choices.set(\.accent, to: value == "green" ? .amber : .green)
            SelfTest.check(kept("accent") as? String == before && preferences.accent.rawValue != value, "changing it takes effect for the run but is not kept")
        }
        if let value = fixed["haptics"] {
            let before = kept("haptics") as? Bool
            let on = value == "on" || value == "true" || value == "1"
            SelfTest.check(preferences.haptics == on, "DOTSHELF_SET haptics=\(value) wins over the kept value")
            Choices.set(\.haptics, to: !on)
            SelfTest.check(kept("haptics") as? Bool == before, "a fixed switch is not kept when flipped")
        }
        if let value = fixed["imageQuality"].flatMap(Double.init) {
            let before = kept("imageQuality") as? Double
            SelfTest.check(preferences.imageQuality == value, "DOTSHELF_SET imageQuality=\(value) wins over the kept value")
            Choices.set(\.imageQuality, to: 0.33)
            SelfTest.check(kept("imageQuality") as? Double == before, "a fixed number is not kept when changed")
        }
        if let value = fixed["shakeSensitivity"].flatMap(Double.init) {
            SelfTest.check(preferences.shakeSensitivity == value, "DOTSHELF_SET shakeSensitivity=\(value) is in use")
        }
        if let value = fixed["summonKey"] {
            SelfTest.check(preferences.summonKey.rawValue == value, "DOTSHELF_SET summonKey=\(value) is in use")
        }
        if let value = fixed["favouriteFolders"] {
            let before = kept("favouriteFolders") as? [String]
            SelfTest.check(preferences.favouriteFolders == value.split(separator: "|").map(String.init), "DOTSHELF_SET favouriteFolders gives the list, split at |")
            Choices.set(\.favouriteFolders, to: preferences.favouriteFolders + ["/Users/demo/Scans"])
            SelfTest.check(kept("favouriteFolders") as? [String] == before, "a fixed list is not kept when added to")
        }
        let unfixed = fixed["closeWhenEmpty"] == nil
        if unfixed {
            Choices.set(\.closeWhenEmpty, to: !preferences.closeWhenEmpty)
            SelfTest.check(kept("closeWhenEmpty") as? Bool == preferences.closeWhenEmpty, "a choice DOTSHELF_SET does not name is still kept")
            Choices.set(\.closeWhenEmpty, to: !preferences.closeWhenEmpty)
        }
    }

    // MARK: Shortcuts

    private static func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
    }

    private static func keyCombos() {
        let usual = KeyCombo.usualNewShelf
        SelfTest.check(usual.stored == "1:786432:S", "⌃⌥S is stored as keyCode:modifiers:label (\(usual.stored))")
        SelfTest.check(KeyCombo(stored: usual.stored) == usual, "the stored form parses back to the same shortcut")
        SelfTest.check(usual.display == "⌃⌥S" && KeyCombo.usualClipboard.display == "⌃⌥V", "the usual shortcuts display as ⌃⌥S and ⌃⌥V")
        let all = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.command, .shift, .option, .control], label: "K")
        SelfTest.check(all.display == "⌃⌥⇧⌘K", "modifiers display in the order macOS writes them (\(all.display))")
        SelfTest.check(KeyCombo(stored: "") == nil && KeyCombo(stored: "junk") == nil && KeyCombo(stored: "1:2") == nil, "an empty or broken stored form is no shortcut")
        let colon = KeyCombo(keyCode: UInt32(kVK_ANSI_Semicolon), modifiers: [.command, .shift], label: ":")
        SelfTest.check(KeyCombo(stored: colon.stored) == colon, "a key whose name is the separator survives storing")
        let stray = KeyCombo(keyCode: 1, modifiers: [.control, .capsLock, .function], label: "S")
        SelfTest.check(stray.modifiers == .control && stray.stored == "1:262144:S", "Caps Lock and Fn are left out of a shortcut")

        SelfTest.check(KeyCombo(event: key(kVK_ANSI_S, "s", [])) == nil, "a bare key is refused")
        SelfTest.check(KeyCombo(event: key(kVK_ANSI_S, "S", .shift)) == nil, "Shift alone is not enough")
        SelfTest.check(KeyCombo(event: key(kVK_ANSI_S, "s", [.control, .option]))?.display == "⌃⌥S", "⌃⌥S is taken from a key press")
        SelfTest.check(KeyCombo(event: key(kVK_Space, " ", .option))?.display == "⌥Space", "the space bar is named")
        SelfTest.check(KeyCombo(event: key(kVK_F5, "\u{F708}", .command))?.display == "⌘F5", "function keys are named")
        SelfTest.check(KeyCombo(event: key(kVK_ANSI_S, "s", [.control, .option])).map { KeyCombo(stored: $0.stored) == $0 } == true, "a shortcut from a key press stores and parses back")
    }

    private static func recorder() {
        var state = ShortcutRecorderState()
        let combo = KeyCombo.usualNewShelf
        SelfTest.check(state.words(for: combo) == "⌃⌥S" && state.words(for: nil) == "Record Shortcut", "the field shows the shortcut, or asks for one")
        SelfTest.check(state.press(key(kVK_ANSI_K, "k", [.control, .option])) == .nothing && !state.recording, "keys do nothing before the field is clicked")

        state.begin()
        SelfTest.check(state.recording && state.words(for: combo) == "Type shortcut", "clicking starts recording")
        state.hold([.control, .option])
        SelfTest.check(state.words(for: combo) == "⌃⌥…", "held modifiers show while the key is still to come")
        SelfTest.check(state.press(key(kVK_ANSI_K, "k", [])) == .nothing && state.recording && state.hint == .needsModifier, "a bare key is refused and recording goes on")
        SelfTest.check(state.words(for: combo) == "Add ⌘, ⌃ or ⌥", "the field says what is missing")
        SelfTest.check(state.press(key(kVK_ANSI_K, "K", .shift)) == .nothing && state.recording, "Shift with a key is refused too")
        let taken = KeyCombo.usualClipboard
        SelfTest.check(state.press(key(kVK_ANSI_V, "v", [.control, .option]), taken: taken) == .nothing && state.hint == .taken, "the other shortcut's keys are refused")
        let pressed = state.press(key(kVK_ANSI_K, "k", [.control, .option]), taken: taken)
        var recorded: KeyCombo?
        if case .recorded(let combo) = pressed { recorded = combo }
        SelfTest.check(recorded?.display == "⌃⌥K" && !state.recording && state.hint == .none, "a full combination is recorded and ends the recording")

        state.begin()
        SelfTest.check(state.press(key(kVK_Escape, "\u{1B}", [])) == .cancelled && !state.recording, "Escape cancels")
        state.begin()
        SelfTest.check(state.press(key(kVK_Delete, "\u{7F}", [])) == .cleared && !state.recording, "Delete clears")
        state.begin()
        var withEscape: KeyCombo?
        if case .recorded(let combo) = state.press(key(kVK_Escape, "\u{1B}", [.control, .command])) { withEscape = combo }
        SelfTest.check(withEscape?.display == "⌃⌘⎋", "Escape with modifiers is a shortcut like any other")
        state.begin()
        state.cancel()
        SelfTest.check(!state.recording && state.held.isEmpty, "losing the keyboard ends the recording")
    }

    /// The view that has the keyboard during a recording, in a window that is never shown.
    private static func keyCatcher() {
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let catcher = KeyCatcherView(frame: CGRect(x: 0, y: 0, width: 140, height: 24))
        window.contentView?.addSubview(catcher)
        var pressed: [NSEvent] = []
        var held: NSEvent.ModifierFlags = []
        var lost = 0
        catcher.onPress = { pressed.append($0) }
        catcher.onFlags = { held = $0 }
        catcher.onLost = { lost += 1 }

        let quit = key(kVK_ANSI_Q, "q", .command)
        SelfTest.check(!window.performKeyEquivalent(with: quit) && pressed.isEmpty, "a field that is not recording lets key equivalents pass")
        catcher.recording = true
        SelfTest.check(window.firstResponder === catcher, "a recording field takes the keyboard")
        SelfTest.check(window.performKeyEquivalent(with: quit) && pressed.count == 1, "⌘Q typed while recording goes to the field, not to the menus")
        catcher.keyDown(with: key(kVK_ANSI_S, "s", [.control, .option]))
        SelfTest.check(pressed.count == 2 && pressed.last?.keyCode == UInt16(kVK_ANSI_S), "plain key presses reach the field")
        let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [.option], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Option))
        if let flags { catcher.flagsChanged(with: flags) }
        SelfTest.check(held.contains(.option), "modifier keys reach the field as they go down")
        window.makeFirstResponder(nil)
        SelfTest.check(lost == 1, "the field is told when the keyboard goes elsewhere")
        catcher.recording = false
        SelfTest.check(!window.performKeyEquivalent(with: quit) && pressed.count == 2, "after recording, key equivalents pass again")
        catcher.removeFromSuperview()
        window.close()
    }

    // MARK: The pad

    /// The pointer going back and forth between two places `turns` times, a stroke taking `stroke` seconds.
    private static func zigzag(from: Double, to: Double, strokes: Int, stroke: TimeInterval, start: TimeInterval = 10) -> [(CGPoint, TimeInterval)] {
        var path: [(CGPoint, TimeInterval)] = []
        let steps = 8
        for index in 0..<strokes {
            let a = index % 2 == 0 ? from : to
            let b = index % 2 == 0 ? to : from
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                path.append((CGPoint(x: a + (b - a) * t, y: 44), start + (Double(index) + t) * stroke))
            }
        }
        return path
    }

    @discardableResult
    private static func drag(_ pad: ShakePadView, _ path: [(CGPoint, TimeInterval)]) -> Int {
        let before = pad.shakes
        pad.begin(at: path[0].0)
        for (point, time) in path { pad.move(to: point, at: time) }
        pad.end()
        return pad.shakes - before
    }

    private static func stroke(_ sensitivity: Double) -> Double {
        var detector = ShakeDetector()
        detector.sensitivity = sensitivity
        return detector.stroke
    }

    private static func pad() {
        let preferences = Preferences.shared
        // The pad clicks the trackpad at a shake when haptics are on; not in a check.
        Choices.set(\.haptics, to: false)
        let pad = ShakePadView(frame: CGRect(x: 0, y: 0, width: 456, height: 88))
        pad.layoutSubtreeIfNeeded()
        SelfTest.check(pad.displayedWords == ShakePadView.restingWords && ShakePadView.restingWords.count <= 9 && ShakePadView.shakeWords.count <= 9, "the pad says DRAG HERE while it waits")

        Choices.set(\.shakeSensitivity, to: 0.5)
        SelfTest.check(!pad.move(to: CGPoint(x: 200, y: 40), at: 1) && pad.shakes == 0, "movement without the button down is not followed")
        SelfTest.check(drag(pad, zigzag(from: 120, to: 320, strokes: 6, stroke: 0.12)) >= 1, "a wide quick back-and-forth is a shake")
        SelfTest.check(pad.displayedWords == ShakePadView.shakeWords, "the pad lights SHAKE! at a shake")
        SelfTest.check(DotSign.nudge(for: "SHAKE!") == 1 && DotSign.nudge(for: "DRAG HERE") == 0 && DotSign.nudge(for: App.name) == 0, "words are centred by their lit dots")
        SelfTest.check(drag(pad, zigzag(from: 200, to: 215, strokes: 10, stroke: 0.08)) == 0, "a tremble is not a shake")
        SelfTest.check(drag(pad, zigzag(from: 120, to: 320, strokes: 6, stroke: 0.6)) == 0, "a slow back-and-forth is not a shake")
        SelfTest.check(drag(pad, [(CGPoint(x: 20, y: 44), 30), (CGPoint(x: 220, y: 44), 30.1), (CGPoint(x: 430, y: 44), 30.2)]) == 0, "a straight drag across is not a shake")

        // The same middling movement, 50 points each way, with the slider at each end.
        let middling = zigzag(from: 200, to: 250, strokes: 8, stroke: 0.09)
        Choices.set(\.shakeSensitivity, to: 1)
        SelfTest.check(stroke(1) == 30 && drag(pad, middling) >= 1, "with the slider at slight, 50 points each way is a shake")
        Choices.set(\.shakeSensitivity, to: 0)
        SelfTest.check(stroke(0) == 100 && drag(pad, middling) == 0, "with the slider at hard, the same movement is not")
        // The slider moved in the middle of a drag counts from the next movement on.
        let before = pad.shakes
        pad.begin(at: middling[0].0)
        for (point, time) in middling.prefix(16) { pad.move(to: point, at: time) }
        Choices.set(\.shakeSensitivity, to: 1)
        for (point, time) in middling { pad.move(to: point, at: time + 5) }
        pad.end()
        SelfTest.check(pad.shakes > before, "the pad reads the slider at every movement")
        Choices.set(\.shakeSensitivity, to: 0.5)

        // The real path of a press: events handed to the view, not posted to the system.
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ time: TimeInterval) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let path = zigzag(from: 120, to: 320, strokes: 6, stroke: 0.12, start: 50)
        var count = pad.shakes
        pad.mouseDown(with: mouse(.leftMouseDown, path[0].0, 50))
        for (point, time) in path { pad.mouseDragged(with: mouse(.leftMouseDragged, point, time)) }
        pad.mouseUp(with: mouse(.leftMouseUp, path.last!.0, 51))
        SelfTest.check(pad.shakes > count, "mouse events in the pad reach the detector")
        count = pad.shakes
        pad.isEnabled = false
        pad.mouseDown(with: mouse(.leftMouseDown, path[0].0, 60))
        for (point, time) in path { pad.mouseDragged(with: mouse(.leftMouseDragged, point, time + 10)) }
        pad.mouseUp(with: mouse(.leftMouseUp, path.last!.0, 61))
        SelfTest.check(pad.shakes == count, "a pad that is switched off follows nothing")
        Choices.set(\.haptics, to: preferences.haptics)
    }

    // MARK: Windows

    private static func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        if let found = view as? T { return [found] }
        return view.subviews.flatMap { views(type, in: $0) }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func windows() async {
        let settings = SettingsWindow.shared
        let loginBefore = LoginItem.state
        var heights: [SettingsTab: CGFloat] = [:]
        var offScreen = true
        var titles = true
        for tab in SettingsTab.allCases {
            let window = settings.openOffScreen(tab)
            await pause(0.25)
            heights[tab] = window.contentLayoutRect.height
            offScreen = offScreen && window.frame.maxX < -10_000 && !NSScreen.screens.contains { $0.frame.intersects(window.frame) }
            titles = titles && window.title == tab.title && window.toolbar?.selectedItemIdentifier == tab.toolbarID
            if tab == .summon {
                SelfTest.check(views(ShakePadView.self, in: window.contentView).count == 1, "the Summon tab holds the try-it pad")
                SelfTest.check(views(KeyCatcherView.self, in: window.contentView).count == 2, "the Summon tab holds two shortcut fields")
                // The form on show follows a choice changed elsewhere: the pad goes off with its switch.
                let pad = views(ShakePadView.self, in: window.contentView).first
                let was = Preferences.shared.shake
                Choices.set(\.shake, to: false)
                await pause(0.2)
                let off = pad?.isEnabled == false && pad?.displayedWords == ""
                Choices.set(\.shake, to: true)
                await pause(0.2)
                SelfTest.check(off && pad?.isEnabled == true && pad?.displayedWords == ShakePadView.restingWords, "the form on show follows a choice as it changes")
                Choices.set(\.shake, to: was)
            }
        }
        print("     heights: " + SettingsTab.allCases.map { "\($0.rawValue) \(Int(heights[$0] ?? 0))" }.joined(separator: ", "))
        SelfTest.check(offScreen, "Settings opened for a check stays off every screen")
        SelfTest.check(titles, "each tab names the window and is the one selected in the toolbar")
        SelfTest.check(heights.values.allSatisfy { $0 > 150 && $0 < 900 } && abs((settings.window?.frame.width ?? 0) - SettingsWindow.width) < 1, "every tab sizes the window to its form")
        SelfTest.check(NSApp.keyWindow !== settings.window, "opening Settings for a check does not take the keyboard")

        // A list that grows makes its tab taller, and the window follows.
        let window = settings.openOffScreen(.actions)
        let short = settings.height(of: .actions)
        let top = window.frame.maxY
        Choices.set(\.favouriteFolders, to: ["/Users/demo/Projects", "/Users/demo/Invoices", "/Users/demo/Scans"])
        await pause(0.1)
        SelfTest.check(settings.height(of: .actions) > short + 40 && window.contentLayoutRect.height > short + 40, "the window grows with a list")
        SelfTest.check(abs(window.frame.maxY - top) < 1, "its top edge stays where it is")
        Choices.set(\.favouriteFolders, to: [])

        // Things dropped on the lists: made-up files inside the scratch home, and one of macOS's own apps.
        let folder = App.home.appendingPathComponent("Demo/Dropped folder", isDirectory: true)
        let file = App.home.appendingPathComponent("Demo/Dropped file.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "dropped".write(to: file, atomically: true, encoding: .utf8)
        ActionsPane.add(folders: [folder, file, folder])
        SelfTest.check(Preferences.shared.favouriteFolders == [folder.standardizedFileURL.path], "a dropped folder is added once, and a dropped file is not")
        Choices.set(\.favouriteFolders, to: [])
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        SummonPane.add(apps: [calculator, folder, calculator])
        SelfTest.check(Preferences.shared.excludedApps == ["com.apple.calculator"], "a dropped app is added once by its identifier, and a folder is not")
        Choices.set(\.excludedApps, to: [])

        // Dragging a slider must not set off a measuring of the pane.
        let frame = window.frame
        Choices.set(\.imageQuality, to: 0.42)
        Choices.set(\.imageQuality, to: 0.82)
        SelfTest.check(window.frame == frame, "a slider that moves leaves the window's size alone")

        Choices.set(\.menuBarIcon, to: false)
        let general = settings.openOffScreen(.general)
        let hidden = general.contentLayoutRect.height
        Choices.set(\.menuBarIcon, to: true)
        await pause(0.1)
        SelfTest.check(hidden > general.contentLayoutRect.height + 8, "hiding the menu bar item adds the line that says how to get back")

        SelfTest.check(LoginItem.requests == 0, "opening Settings asks nothing of the login items (\(LoginItem.requests) requests)")
        SelfTest.check(LoginItem.state == loginBefore, "the login item is as it was")

        settings.close()
        SelfTest.check(!settings.isOpen, "closing Settings lets go of the window")
        SelfTest.check((Preferences.shared.note("settingsTab") as? String) == "general", "the tab last shown is remembered")
    }

    /// On its own, so that nothing here holds on to the window while it should be going away.
    private static func release() async {
        weak var window: NSWindow?
        weak var pad: ShakePadView?
        window = SettingsWindow.shared.openOffScreen(.summon)
        await pause(0.25)
        pad = views(ShakePadView.self, in: window?.contentView).first
        SelfTest.check(window != nil && pad != nil, "Settings is open, with its pad")
        SettingsWindow.shared.close()
        await pause(0.4)
        SelfTest.check(window == nil, "a closed Settings window is released")
        SelfTest.check(pad == nil, "and its views with it")
    }

    private static func welcome() async {
        let welcome = WelcomeWindow.shared
        Choices.set(\.welcomed, to: false)
        SelfTest.check(!welcome.showIfNeeded() || WelcomeWindow.allowedInScratch, "a run in a scratch home shows no welcome by itself")
        welcome.close()
        let view = welcome.openOffScreen()
        await pause(0.25)
        let frame = welcome.window?.frame ?? .zero
        SelfTest.check(frame.maxX < -10_000 && !NSScreen.screens.contains { $0.frame.intersects(frame) }, "the welcome opened for a check stays off every screen")
        SelfTest.check(frame.size == CGSize(width: WelcomeView.width, height: WelcomeView.height), "the welcome is its own size (\(Int(frame.width)) by \(Int(frame.height)))")
        SelfTest.check(views(DotSign.self, in: view).count == 1 + WelcomeView.lines.count, "it shows the name in dots and a dot picture for each line")
        SelfTest.check(WelcomeView.lines.allSatisfy { $0.glyph.count == 7 && $0.glyph.allSatisfy { $0.count == 7 } }, "the pictures are seven dots square")
        SelfTest.check(view.loginSwitch.state == (LoginItem.state == .off ? .off : .on), "its switch shows the login item as macOS has it")
        SelfTest.check(LoginItem.requests == 0, "showing the welcome asks nothing of the login items")

        weak let released = welcome.window
        view.startButton.action?()
        SelfTest.check(Preferences.shared.welcomed && kept("welcomed") as? Bool == true, "Start using Dotshelf sets welcomed, and it is kept")
        SelfTest.check(!welcome.isOpen, "and closes the welcome")
        await pause(0.3)
        SelfTest.check(released == nil, "the welcome's window is released")
        SelfTest.check(!welcome.showIfNeeded() && !welcome.isOpen, "once welcomed, it is not shown again")

        // A click anywhere on the button is a click on the button, its words included.
        let button = welcome.openOffScreen().startButton
        button.superview?.layoutSubtreeIfNeeded()
        // A view is asked in the coordinates of the view it sits in.
        var middle = CGPoint(x: button.frame.midX, y: button.frame.midY)
        if let card = button.superview, let frame = card.superview { middle = frame.convert(middle, from: card) }
        SelfTest.check(button.superview?.hitTest(middle) === button, "the words on the button do not swallow a click")
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            let inWindow = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: 0, windowNumber: button.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        Choices.set(\.welcomed, to: false)
        button.mouseDown(with: mouse(.leftMouseDown))
        button.mouseUp(with: mouse(.leftMouseUp))
        SelfTest.check(Preferences.shared.welcomed && !welcome.isOpen, "a press and release on the button starts")

        // The other ways out count as having seen it too.
        let ways: [(String, (WelcomeView) -> Void)] = [
            ("Return", { $0.keyDown(with: key(kVK_Return, "\r", [])) }),
            ("Escape", { $0.window?.cancelOperation(nil) }),
            ("the cross", { $0.closeButton.action?() }),
            ("⌘W", { _ = $0.window?.performKeyEquivalent(with: key(kVK_ANSI_W, "w", .command)) }),
        ]
        for (name, leave) in ways {
            Choices.set(\.welcomed, to: false)
            leave(welcome.openOffScreen())
            SelfTest.check(Preferences.shared.welcomed && !welcome.isOpen, "\(name) closes the welcome for good")
        }
        Choices.set(\.welcomed, to: false)
        let again = welcome.openOffScreen()
        Choices.set(\.accent, to: .pink)
        SelfTest.check(views(DotSign.self, in: again).count == 4 && welcome.isOpen, "the welcome stays open through a change of colour")
        Choices.set(\.accent, to: .blue)
        welcome.close()
        SelfTest.check(!Preferences.shared.welcomed, "closing it from code is not the user having seen it")
    }
}
