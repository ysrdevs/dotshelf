import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Checks every action for real, on files this check makes itself inside the scratch folder: pictures stored
/// on their sides with a place and a camera written into them, PDFs, text files, folders. Nothing of the
/// user's is read, nothing goes to the real Trash or the real clipboard, and no panel or share sheet opens.
///
///     DOTSHELF_HOME=<scratch> Dotshelf --self-test actions
///
/// Debug: DOTSHELF_ACTIONS_PICTURES=<folder> also writes pictures of a shelf at work and of the rename
/// window there. DOTSHELF_ACTIONS_BIG=0 leaves out the 24 megapixel timings. DOTSHELF_ACTIONS_HUGE=1 adds an
/// archive of more than 4 GB, which takes about 9 GB of disk for a minute.
@MainActor
enum ActionsSelfTest {
    private static let files = FileManager.default
    // Spelled the way items spell their paths, so the two can be compared.
    private static var root: URL { App.home.appendingPathComponent("ActionsTest", isDirectory: true).standardizedFileURL }
    private static var beeps = 0

    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    static func run() async -> Int {
        try? files.removeItem(at: root)
        ActionRunner.beep = { beeps += 1 }
        let board = NSPasteboard.withUniqueName()
        Actions.clipboard = board
        defer { board.releaseGlobally() }

        let made = makeFixtures()
        let before = snapshot(made.folder)
        names()
        zips(made)
        converting(made)
        resizing(made)
        cleaning(made)
        stitching(made)
        pdfs(made)
        reading(made)
        filing(made)
        check(snapshot(made.folder) == before, "originals: every file made for the checks is as it was, byte for byte")
        menus(made)
        await shelves(made, board)
        check(snapshot(made.folder) == before, "originals: still as they were after the shelf actions")
        if App.environment["DOTSHELF_ACTIONS_BIG"] != "0" { big() }
        if App.environment["DOTSHELF_ACTIONS_HUGE"] == "1" { huge() }
        pictures(made)
        // The app goes away the moment this returns: what the store has to say is written now, so the shelves
        // of this check are not found open by the next run in the same scratch folder.
        for open in ShelfStore.shared.shelves { ShelfStore.shared.close(open.id) }
        ShelfStore.shared.clearRecent()
        ShelfStore.shared.saveNow()
        print("actions: \(SelfTest.count) checks, \(SelfTest.failed) failed")
        return SelfTest.failed
    }

    // MARK: What the checks work on

    struct Fixtures {
        var folder: URL
        var harbour: URL    // 1200 x 800 seen, stored on its side, Display P3, full of metadata
        var tagged: URL     // 900 x 600, upright, full of metadata
        var plain: URL      // 640 x 480 PNG with a see-through corner
        var poster: URL     // 400 x 300 PNG
        var strip: URL      // 200 x 300 PNG
        var banner: URL     // 400 x 100 PNG
        var tile: URL       // 600 x 600 JPEG
        var words: URL      // a picture of words
        var wordsTurned: URL
        var twoPages: URL
        var onePage: URL
        var scan: URL       // a PDF that is only a picture of words
        var locked: URL
        var notes: URL
        var otherNotes: URL
        var budget: URL
        var project: URL
        var broken: URL
    }

    private static let secrets = ["DOTCAM", "SECRETCOMMENT", "SECRETKEYWORD", "SECRETCAPTION", "MARA ARTIST", "DOTLENS", "2031:02:03"]

    private static func makeFixtures() -> Fixtures {
        let folder = root.appendingPathComponent("Originals", isDirectory: true)
        let pictures = folder.appendingPathComponent("Pictures", isDirectory: true)
        let papers = folder.appendingPathComponent("Papers", isDirectory: true)
        let other = folder.appendingPathComponent("Elsewhere", isDirectory: true)
        let project = folder.appendingPathComponent("Project", isDirectory: true)
        for each in [pictures, papers, other, project.appendingPathComponent("sub/deep"), project.appendingPathComponent("empty")] {
            try? files.createDirectory(at: each, withIntermediateDirectories: true)
        }
        func at(_ parent: URL, _ name: String) -> URL { parent.appendingPathComponent(name) }

        let made = Fixtures(
            folder: folder, harbour: at(pictures, "Harbour.jpg"), tagged: at(pictures, "Tagged.jpg"), plain: at(pictures, "Plain.png"), poster: at(pictures, "Poster.png"),
            strip: at(pictures, "Strip.png"), banner: at(pictures, "Banner.png"), tile: at(pictures, "Tile.jpg"), words: at(pictures, "Words.png"), wordsTurned: at(pictures, "Words turned.jpg"),
            twoPages: at(papers, "Two pages.pdf"), onePage: at(papers, "One page.pdf"), scan: at(papers, "Scan.pdf"), locked: at(papers, "Locked.pdf"),
            notes: at(papers, "Notes.txt"), otherNotes: at(other, "Notes.txt"), budget: at(papers, "Budget.csv"), project: project, broken: at(pictures, "Broken.jpg"))

        write(quadrants(1200, 800, space: CGColorSpace.displayP3), orientation: 6, as: .jpeg, to: made.harbour, tagged: true)
        write(quadrants(900, 600), orientation: 1, as: .jpeg, to: made.tagged, tagged: true)
        write(quadrants(640, 480, hole: true), orientation: 1, as: .png, to: made.plain)
        write(quadrants(400, 300), orientation: 1, as: .png, to: made.poster)
        write(quadrants(200, 300), orientation: 1, as: .png, to: made.strip)
        write(quadrants(400, 100), orientation: 1, as: .png, to: made.banner)
        write(quadrants(600, 600), orientation: 1, as: .jpeg, to: made.tile)
        let text = wordPicture(["DOTSHELF READS", "LIGHTHOUSE 2718"])
        write(text, orientation: 1, as: .png, to: made.words)
        write(text, orientation: 8, as: .jpeg, to: made.wordsTurned)

        writePDF(to: made.twoPages, pages: [(CGSize(width: 612, height: 792), "First page alpha", nil), (CGSize(width: 500, height: 400), "Second page beta", nil)])
        writePDF(to: made.onePage, pages: [(CGSize(width: 300, height: 300), "Lone page gamma", nil)])
        writePDF(to: made.scan, pages: [(CGSize(width: 800, height: 250), nil, text)])
        writePDF(to: made.locked, pages: [(CGSize(width: 200, height: 200), "Behind a password", nil)], password: "open sesame")

        try? "Ship the icon set on Tuesday.\n".write(to: made.notes, atomically: true, encoding: .utf8)
        try? "A second file with the same name.\n".write(to: made.otherNotes, atomically: true, encoding: .utf8)
        try? "Item,Cost\nPrinting,1200\n".write(to: made.budget, atomically: true, encoding: .utf8)
        try? "not a picture at all".write(to: made.broken, atomically: true, encoding: .utf8)

        try? "alpha\n".write(to: at(project, "a.txt"), atomically: true, encoding: .utf8)
        try? "beta\n".write(to: project.appendingPathComponent("sub/b.txt"), atomically: true, encoding: .utf8)
        // Bytes with no pattern, which no zip can make smaller.
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try? noise.write(to: project.appendingPathComponent("sub/deep/c.bin"))
        try? String(repeating: "the same line again and again\n", count: 70_000).write(to: at(project, "log.txt"), atomically: true, encoding: .utf8)
        try? Data().write(to: at(project, "nothing.dat"))
        try? "junk the Finder leaves".write(to: at(project, ".DS_Store"), atomically: true, encoding: .utf8)
        try? "#!/bin/sh\necho hello\n".write(to: at(project, "run.sh"), atomically: true, encoding: .utf8)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: at(project, "run.sh").path)
        try? "accents\n".write(to: at(project, "Café ñandú.txt"), atomically: true, encoding: .utf8)
        try? files.createSymbolicLink(atPath: at(project, "link to a").path, withDestinationPath: "a.txt")
        // A date in the past, to the second, so the archive can be seen to keep it.
        try? files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_001)], ofItemAtPath: at(project, "a.txt").path)
        return made
    }

    /// Four fields of colour, so a picture's corners say which way up it is: red top left, green top right,
    /// blue bottom left, yellow bottom right.
    private static func quadrants(_ width: Int, _ height: Int, space: CFString = CGColorSpace.sRGB, hole: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = CGFloat(width) / 2, h = CGFloat(height) / 2
        let fields: [(CGRect, [CGFloat])] = [
            (CGRect(x: 0, y: h, width: w, height: h), [1, 0, 0, 1]), (CGRect(x: w, y: h, width: w, height: h), [0, 1, 0, 1]),
            (CGRect(x: 0, y: 0, width: w, height: h), [0, 0, 1, 1]), (CGRect(x: w, y: 0, width: w, height: h), [1, 1, 0, 1]),
        ]
        for (rect, color) in fields {
            context.setFillColor(CGColor(colorSpace: CGColorSpace(name: space)!, components: color)!)
            context.fill(rect)
        }
        // A see-through square in the yellow field.
        if hole { context.clear(CGRect(x: w, y: 0, width: w, height: h)) }
        return context.makeImage()!
    }

    private static func wordPicture(_ lines: [String]) -> CGImage {
        let size = CGSize(width: 1600, height: 500)
        return Dots.bitmap(size: size, scale: 1) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 80, y: 80 + CGFloat(index) * 170), withAttributes: [.font: NSFont(name: "Helvetica-Bold", size: 110) ?? .boldSystemFont(ofSize: 110), .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
        }!
    }

    /// Writes a picture so that it is seen as `upright` when the orientation is applied: the pixels are
    /// stored turned the other way, and the file says how.
    private static func write(_ upright: CGImage, orientation: Int, as type: UTType, to url: URL, tagged: Bool = false, dpi: Double? = nil) {
        var stored = upright
        if orientation != 1 {
            let turned = orientation >= 5
            let width = turned ? upright.height : upright.width, height = turned ? upright.width : upright.height
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: upright.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.concatenate(ActionEngine.uprightTransform(orientation: orientation, width: CGFloat(width), height: CGFloat(height)).inverted())
            context.draw(upright, in: CGRect(x: 0, y: 0, width: upright.width, height: upright.height))
            stored = context.makeImage()!
        }
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.9]
        if let dpi {
            properties[kCGImagePropertyDPIWidth] = dpi
            properties[kCGImagePropertyDPIHeight] = dpi
        }
        if tagged {
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 48.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.25, kCGImagePropertyGPSLongitudeRef: "E"]
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: "2031:02:03 04:05:06", kCGImagePropertyExifLensModel: "DOTLENS 50", kCGImagePropertyExifUserComment: "SECRETCOMMENT"]
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "DOTCAM", kCGImagePropertyTIFFModel: "DOTCAM 9000", kCGImagePropertyTIFFArtist: "MARA ARTIST"]
            properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCKeywords: ["SECRETKEYWORD"], kCGImagePropertyIPTCCaptionAbstract: "SECRETCAPTION"]
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, stored, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    private static func writePDF(to url: URL, pages: [(size: CGSize, text: String?, picture: CGImage?)], password: String? = nil) {
        var options: [CFString: Any] = [:]
        if let password {
            options[kCGPDFContextUserPassword] = password
            options[kCGPDFContextOwnerPassword] = password + " owner"
        }
        guard let context = CGContext(url as CFURL, mediaBox: nil, options as CFDictionary) else { return }
        for page in pages {
            var box = CGRect(origin: .zero, size: page.size)
            context.beginPage(mediaBox: &box)
            if let picture = page.picture { context.draw(picture, in: box) }
            if let text = page.text {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                (text as NSString).draw(at: CGPoint(x: 30, y: page.size.height - 60), withAttributes: [.font: NSFont(name: "Helvetica", size: 20) ?? .systemFont(ofSize: 20)])
                NSGraphicsContext.restoreGraphicsState()
            }
            context.endPage()
        }
        context.closePDF()
    }

    // MARK: Looking at results

    private static func folder(_ name: String) -> URL {
        let folder = root.appendingPathComponent("Results/\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func properties(_ url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [String: Any] ?? [:]
    }

    private static func type(_ url: URL) -> String {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? } ?? ""
    }

    /// The pixels as stored, with no orientation applied: so a check sees what a program that ignores the
    /// orientation mark would show.
    private static func pixels(_ url: URL) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) else { return nil }
        return pixels(image)
    }

    private static func pixels(_ image: CGImage) -> (width: Int, height: Int, bytes: [UInt8])? {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? (image.width, image.height, bytes) : nil
    }

    /// The name of the colour at a place given as shares of the width and of the height from the top.
    private static func colour(_ picture: (width: Int, height: Int, bytes: [UInt8]), _ x: Double, _ y: Double) -> String {
        let column = min(Int(Double(picture.width) * x), picture.width - 1), row = min(Int(Double(picture.height) * y), picture.height - 1)
        let at = (row * picture.width + column) * 4
        let r = Int(picture.bytes[at]), g = Int(picture.bytes[at + 1]), b = Int(picture.bytes[at + 2]), a = Int(picture.bytes[at + 3])
        if a < 40 { return "clear" }
        let named: [(String, Int, Int, Int)] = [("red", 255, 0, 0), ("green", 0, 255, 0), ("blue", 0, 0, 255), ("yellow", 255, 255, 0), ("white", 255, 255, 255), ("black", 0, 0, 0)]
        return named.min { abs($0.1 - r) + abs($0.2 - g) + abs($0.3 - b) < abs($1.1 - r) + abs($1.2 - g) + abs($1.3 - b) }!.0
    }

    /// The colours at the four corners: top left, top right, bottom left, bottom right.
    private static func corners(_ url: URL) -> String {
        guard let picture = pixels(url) else { return "unreadable" }
        return [(0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9)].map { colour(picture, $0.0, $0.1) }.joined(separator: " ")
    }

    private static let upright = "red green blue yellow"

    private static func size(_ url: URL) -> String {
        let found = properties(url)
        return "\(found["PixelWidth"] as? Int ?? 0)x\(found["PixelHeight"] as? Int ?? 0)"
    }

    private static func isUpright(_ url: URL) -> Bool { (properties(url)["Orientation"] as? Int ?? 1) == 1 }

    private static func holds(_ url: URL, _ words: [String]) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return ["unreadable"] }
        return words.filter { data.range(of: Data($0.utf8)) != nil }
    }

    private static func tool(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Everything in a folder as "what it is, how big, when changed, a sum of its bytes", to see that nothing changed.
    private static func snapshot(_ folder: URL, wholeSeconds: Bool = false) -> [String: String] {
        var found: [String: String] = [:]
        let walker = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey], options: [])
        while let url = walker?.nextObject() as? URL {
            let name = String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            if values?.isSymbolicLink == true {
                found[name] = "link \((try? files.destinationOfSymbolicLink(atPath: url.path)) ?? "?")"
            } else if values?.isDirectory == true {
                found[name] = "folder"
            } else {
                let data = (try? Data(contentsOf: url)) ?? Data()
                let changed = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                // An archive's own date counts in steps of two seconds, and that is what ditto reads.
                found[name] = "file \(data.count) \(wholeSeconds ? (changed / 2).rounded(.down) * 2 : changed) \(sum(data))"
            }
        }
        return found
    }

    private static func sum(_ data: Data) -> UInt64 {
        data.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        guard let one = try? Data(contentsOf: a), let two = try? Data(contentsOf: b) else { return false }
        return one == two
    }

    // MARK: Names

    private static func names() {
        let here = folder("names")
        check(ActionEngine.freeURL(for: "Report.pdf", in: here).lastPathComponent == "Report.pdf", "names: a free name is used as it is")
        try? "x".write(to: here.appendingPathComponent("Report.pdf"), atomically: true, encoding: .utf8)
        check(ActionEngine.freeURL(for: "Report.pdf", in: here).lastPathComponent == "Report 2.pdf", "names: a taken name gets 2 before its extension")
        try? "x".write(to: here.appendingPathComponent("Report 2.pdf"), atomically: true, encoding: .utf8)
        check(ActionEngine.freeURL(for: "Report.pdf", in: here).lastPathComponent == "Report 3.pdf", "names: then 3")
        try? files.createDirectory(at: here.appendingPathComponent("v1.2"), withIntermediateDirectories: true)
        check(ActionEngine.freeURL(for: "v1.2", in: here, isFolder: true).lastPathComponent == "v1.2 2", "names: a folder's name is not split at its dot")
        check(ActionEngine.split("archive.tar.gz").ext == "gz" && ActionEngine.split("No extension").ext == "" && ActionEngine.split(".hidden").stem == ".hidden", "names: extensions are told from stems")
        check(ActionEngine.distinct([("a.txt", false), ("A.txt", false), ("a.txt", false), ("b", true)]) == ["a.txt", "A 2.txt", "a 3.txt", "b"], "names: the same name twice in one archive is numbered, whatever its capitals")
        check(ActionEngine.clean(" a/b:c ") == "a-b-c", "names: slashes and colons are taken out of a name")
        check(ActionEngine.commonBase(["Holiday 01.jpg", "Holiday 02.jpg", "Holiday 10.png"]) == "Holiday", "names: the start names share is offered as the name of a batch")
        check(ActionEngine.commonBase(["Lighthouse.jpg", "Budget.csv"]) == "Lighthouse", "names: with nothing shared, the first name is offered")
        check(Actions.progress(3, of: 12) == "3 OF 12" && Actions.progress(10, of: 100) == "10/100" && Actions.progress(1000, of: 1000) == "1000", "names: progress is said in words that fit the display")
        check(ActionSaid.counted("DONE", failures: 0, of: 3).words == "DONE" && ActionSaid.counted("DONE", failures: 1, of: 3).words == "1 FAILED" && ActionSaid.counted("DONE", failures: 3, of: 3).words == "FAILED", "names: failures are counted in the last word")
    }

    // MARK: Compress

    private static func listing(_ archive: URL) -> [String] {
        tool("/usr/bin/unzip", ["-Z1", archive.path]).output.split(separator: "\n").map(String.init)
    }

    private static func zips(_ made: Fixtures) {
        do {
            let one = try ActionEngine.zip([made.notes], into: folder("zip"))
            check(one.lastPathComponent == "Notes.zip", "zip: one file gives Name.zip")
            check(listing(one) == ["Notes.txt"], "zip: and holds just that file, at the top (\(listing(one)))")

            let whole = try ActionEngine.zip([made.project], into: folder("zip"))
            let inside = listing(whole)
            check(whole.lastPathComponent == "Project.zip", "zip: one folder gives Folder.zip")
            for name in ["Project/", "Project/a.txt", "Project/sub/", "Project/sub/b.txt", "Project/sub/deep/c.bin", "Project/empty/", "Project/log.txt", "Project/run.sh", "Project/link to a", "Project/nothing.dat"] {
                check(inside.contains(name), "zip: the folder's archive lists \(name)")
            }
            check(inside.count == 12, "zip: twelve entries, no more (\(inside.count))")
            check(!inside.contains { $0.contains(".DS_Store") || $0.contains("__MACOSX") }, "zip: no .DS_Store and no __MACOSX")
            let test = tool("/usr/bin/unzip", ["-tq", whole.path])
            check(test.status == 0, "zip: unzip finds every entry sound (\(test.output.trimmingCharacters(in: .whitespacesAndNewlines)))")
            let detail = tool("/usr/bin/unzip", ["-lv", whole.path]).output.split(separator: "\n").map(String.init)
            check(detail.contains { $0.contains("Project/log.txt") && $0.contains("Defl") }, "zip: text is squeezed")
            check(detail.contains { $0.contains("Project/sub/deep/c.bin") && $0.contains("Stored") }, "zip: bytes that will not squeeze are stored as they are")
            let size = (try? whole.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            check(size > 300_000 && size < 340_000, "zip: 2.1 MB of repeated text and 300 KB of noise come to a little over 300 KB (\(size))")

            // Unpacked by the tool Archive Utility is built on, then compared with what went in.
            let out = folder("unzipped")
            let unpack = tool("/usr/bin/ditto", ["-x", "-k", whole.path, out.path])
            check(unpack.status == 0, "zip: ditto unpacks it")
            let copy = out.appendingPathComponent("Project")
            // Folders are made when unpacked, so only their being there is compared; files keep their dates.
            var original = snapshot(made.project, wholeSeconds: true)
            let unpacked = snapshot(copy, wholeSeconds: true)
            original["/.DS_Store"] = nil
            check(Set(original.keys) == Set(unpacked.keys), "zip: unpacked, the same names are there (\(Set(original.keys).symmetricDifference(unpacked.keys).sorted()))")
            check(original == unpacked, "zip: and every file has the same bytes and the same date (\(original.filter { unpacked[$0.key] != $0.value }.map { "\($0.key): \($0.value) / \(unpacked[$0.key] ?? "none")" }))")
            check((try? files.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("link to a").path)) == "a.txt", "zip: a link is still a link")
            check(((try? files.attributesOfItem(atPath: copy.appendingPathComponent("run.sh").path))?[.posixPermissions] as? NSNumber)?.int16Value == 0o755, "zip: a script can still be run")
            check(files.fileExists(atPath: copy.appendingPathComponent("Café ñandú.txt").path), "zip: a name with accents comes back as it was")

            let several = try ActionEngine.zip([made.notes, made.project, made.otherNotes, made.harbour], into: folder("zip"))
            let top = Set(listing(several).map { $0.split(separator: "/").first.map(String.init) ?? "" })
            check(several.lastPathComponent == "Archive.zip", "zip: several things give Archive.zip")
            check(top == ["Notes.txt", "Project", "Notes 2.txt", "Harbour.jpg"], "zip: each at the top, two files of one name told apart (\(top.sorted()))")
            let both = folder("unzipped")
            _ = tool("/usr/bin/unzip", ["-q", several.path, "-d", both.path])
            check(same(both.appendingPathComponent("Notes.txt"), made.notes) && same(both.appendingPathComponent("Notes 2.txt"), made.otherNotes) && same(both.appendingPathComponent("Harbour.jpg"), made.harbour),
                  "zip: unzip gives back each of them whole")
            let dated = (try? both.appendingPathComponent("Project/a.txt").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970
            check(dated == 1_700_000_001, "zip: and a file's date to the very second (\(dated ?? 0))")
            var heard: [Int] = []
            _ = try ActionEngine.zip([made.project], into: folder("zip")) { heard.append($0) }
            check(heard.last == 100 && heard == heard.sorted() && Set(heard).count == heard.count && heard.count > 2, "zip: progress is told in rising percent, ending at 100 (\(heard.count) steps)")

            // The form for archives past 4 GB, made to be used on small files so it can be checked.
            let large = try ActionEngine.zip([made.project, made.notes], into: folder("zip64"), forceZip64: true)
            let sound = tool("/usr/bin/unzip", ["-tq", large.path])
            check(sound.status == 0, "zip: the zip64 form is sound to unzip (\(sound.output.trimmingCharacters(in: .whitespacesAndNewlines)))")
            let far = folder("unzipped64")
            check(tool("/usr/bin/ditto", ["-x", "-k", large.path, far.path]).status == 0, "zip: and ditto unpacks it")
            check(snapshot(far.appendingPathComponent("Project"), wholeSeconds: true) == original, "zip: with every file the same")
            check(listing(large).count == 13, "zip: and thirteen entries listed")
        } catch {
            check(false, "zip: \(error)")
        }
        let missing = root.appendingPathComponent("not there.txt")
        let into = folder("zip")
        check((try? ActionEngine.zip([made.notes, missing], into: into)) == nil, "zip: a file that is gone fails the whole archive")
        check(((try? files.contentsOfDirectory(atPath: into.path)) ?? []).isEmpty, "zip: and leaves no half archive behind")
    }

    // MARK: Convert

    private static func converting(_ made: Fixtures) {
        let identifiers: [ImageFormat: String] = [.jpeg: "public.jpeg", .png: "public.png", .heic: "public.heic", .tiff: "public.tiff"]
        for format in ImageFormat.allCases {
            let name = format.title
            do {
                // The upright JPEG to itself is nothing to do; the one on its side is converted from, too.
                if format != .jpeg {
                    guard let out = try ActionEngine.convert(made.harbour, to: format, quality: 0.8, into: folder("convert")) else {
                        check(false, "convert \(name): made nothing")
                        continue
                    }
                    check(out.lastPathComponent == "Harbour.\(format.fileExtension)", "convert \(name): named Harbour.\(format.fileExtension)")
                    check(type(out) == identifiers[format], "convert \(name): the file is a \(name) (\(type(out)))")
                    check(size(out) == "1200x800", "convert \(name): 1200 x 800, the size it is seen at (\(size(out)))")
                    check(isUpright(out), "convert \(name): marked upright")
                    check(corners(out) == upright, "convert \(name): and its pixels are upright (\(corners(out)))")
                    check(properties(out)["ProfileName"] as? String == "Display P3", "convert \(name): the Display P3 profile is kept")
                    check((properties(out)["{GPS}"] as? [String: Any])?["Latitude"] as? Double == 48.5, "convert \(name): the place it was taken is kept")
                    let said = (properties(out)["{Exif}"] as? [String: Any])?["PixelXDimension"] as? Int
                    check(said == nil || said == 1200, "convert \(name): its EXIF gives the width as it is now (\(said.map(String.init) ?? "not given"))")
                }
                if format != .png {
                    guard let out = try ActionEngine.convert(made.plain, to: format, quality: 0.8, into: folder("convert")) else {
                        check(false, "convert \(name): made nothing from a PNG")
                        continue
                    }
                    check(type(out) == identifiers[format] && size(out) == "640x480", "convert \(name): a PNG becomes a \(name) of the same size")
                    let hole = pixels(out).map { colour($0, 0.75, 0.75) } ?? "?"
                    check(hole == (format == .jpeg ? "white" : "clear"), "convert \(name): what was see-through is \(format == .jpeg ? "white, not black" : "still see-through") (\(hole))")
                }
            } catch {
                check(false, "convert \(name): \(error)")
            }
        }
        check((try? ActionEngine.convert(made.plain, to: .png, quality: 0.8, into: folder("convert"))) == .some(nil), "convert: a PNG to PNG is nothing to do")
        check((try? ActionEngine.convert(made.broken, to: .png, quality: 0.8, into: folder("convert"))) == nil, "convert: a file that is no picture fails")
        let low = try? ActionEngine.convert(made.words, to: .jpeg, quality: 0.2, into: folder("convert"))
        let high = try? ActionEngine.convert(made.words, to: .jpeg, quality: 0.95, into: folder("convert"))
        let small = low.flatMap { $0 }.flatMap { try? Data(contentsOf: $0).count } ?? 0, large = high.flatMap { $0 }.flatMap { try? Data(contentsOf: $0).count } ?? 0
        check(small > 0 && small < large, "convert: lower quality gives a smaller JPEG (\(small) < \(large))")

        // Every way a picture can be stored: turned and mirrored.
        let turned = folder("orientations")
        for orientation in 1...8 {
            let source = turned.appendingPathComponent("Turned \(orientation).jpg")
            write(quadrants(60, 40), orientation: orientation, as: .jpeg, to: source)
            let out = (try? ActionEngine.convert(source, to: .png, quality: 0.8, into: folder("convert"))).flatMap { $0 }
            check(out.map { size($0) == "60x40" && corners($0) == upright && isUpright($0) } == true, "convert: orientation \(orientation) comes out upright (\(out.map(corners) ?? "nothing"))")
        }
    }

    // MARK: Resize

    private static func resizing(_ made: Fixtures) {
        func resized(_ url: URL, _ how: PictureResize) -> URL? { (try? ActionEngine.resize(url, how, quality: 0.8, into: folder("resize"))).flatMap { $0 } }
        let half = resized(made.harbour, .scale(0.5))
        check(half?.lastPathComponent == "Harbour 600px.jpg", "resize: half of 1200 x 800 is named Harbour 600px.jpg (\(half?.lastPathComponent ?? "nothing"))")
        check(half.map { size($0) == "600x400" && type($0) == "public.jpeg" } == true, "resize: 50% is 600 x 400, still a JPEG (\(half.map(size) ?? ""))")
        check(half.map { corners($0) == upright && isUpright($0) } == true, "resize: and upright")
        check(half.map { properties($0)["ProfileName"] as? String == "Display P3" } == true, "resize: the colour profile is kept")
        check(half.map { (properties($0)["{Exif}"] as? [String: Any])?["PixelXDimension"] as? Int == 600 } == true, "resize: EXIF gives the new width")
        check(half.map { (properties($0)["{TIFF}"] as? [String: Any])?["Model"] as? String == "DOTCAM 9000" } == true, "resize: the camera's name is kept")
        let quarter = resized(made.harbour, .scale(0.25))
        check(quarter.map { size($0) == "300x200" } == true, "resize: 25% is 300 x 200 (\(quarter.map(size) ?? ""))")
        let fit = resized(made.harbour, .fit(640))
        check(fit.map { ["640x427", "640x426"].contains(size($0)) } == true, "resize: fit within 640 is 640 on the long side (\(fit.map(size) ?? ""))")
        check(fit?.lastPathComponent == "Harbour 640px.jpg", "resize: and named for it")
        check((try? ActionEngine.resize(made.harbour, .fit(1200), quality: 0.8, into: folder("resize"))) == .some(nil), "resize: a picture that fits exactly is left alone")
        check((try? ActionEngine.resize(made.harbour, .fit(2560), quality: 0.8, into: folder("resize"))) == .some(nil), "resize: nothing is ever made bigger")
        let png = resized(made.plain, .fit(320))
        check(png.map { size($0) == "320x240" && type($0) == "public.png" && $0.pathExtension == "png" } == true, "resize: a PNG stays a PNG (\(png.map(size) ?? ""))")
        check(png.flatMap(pixels).map { colour($0, 0.75, 0.75) } == "clear", "resize: with its see-through part")
        // Formats macOS reads but is not asked to write back.
        let odd = folder("odd")
        write(quadrants(400, 200), orientation: 1, as: UTType("public.pbm")!, to: odd.appendingPathComponent("Chart.pbm"))
        write(quadrants(400, 200, hole: true), orientation: 1, as: UTType("com.truevision.tga-image")!, to: odd.appendingPathComponent("Sprite.tga"))
        write(quadrants(400, 200), orientation: 1, as: .gif, to: odd.appendingPathComponent("Loop.gif"))
        let chart = resized(odd.appendingPathComponent("Chart.pbm"), .scale(0.5))
        check(chart.map { type($0) == "public.jpeg" && $0.lastPathComponent == "Chart 200px.jpg" && size($0) == "200x100" } == true, "resize: a format that cannot be kept becomes a JPEG (\(chart?.lastPathComponent ?? "nothing"))")
        let sprite = resized(odd.appendingPathComponent("Sprite.tga"), .scale(0.5))
        check(sprite.map { type($0) == "public.png" && $0.lastPathComponent == "Sprite 200px.png" } == true, "resize: or a PNG when it has see-through parts (\(sprite?.lastPathComponent ?? "nothing"))")
        let loop = resized(odd.appendingPathComponent("Loop.gif"), .scale(0.5))
        check(loop.map { type($0) == "com.compuserve.gif" && size($0) == "200x100" } == true, "resize: a GIF stays a GIF")
        check((try? ActionEngine.resize(made.broken, .scale(0.5), quality: 0.8, into: folder("resize"))) == nil, "resize: a file that is no picture fails")
        check(PictureResize.scale(0.5).longEdge(from: 1) == nil && PictureResize.fit(100).longEdge(from: 101) == 100, "resize: sizes are worked out to the pixel")
    }

    // MARK: Remove metadata

    private static func cleaning(_ made: Fixtures) {
        check(holds(made.tagged, secrets).count == secrets.count && holds(made.harbour, secrets).count == secrets.count, "clean: the pictures made for this do hold a place, a camera, an author, a caption")
        check(!ActionEngine.metadataLeft(in: made.tagged).isEmpty, "clean: and are seen to (\(ActionEngine.metadataLeft(in: made.tagged).prefix(4).joined(separator: ", ")) …)")
        func clean(_ url: URL, _ what: String, lossless: Bool = false) {
            guard let out = try? ActionEngine.removeMetadata(url, quality: 0.9, into: folder("clean")) else {
                check(false, "clean \(what): made nothing")
                return
            }
            let stem = (url.lastPathComponent as NSString).deletingPathExtension
            check(out.lastPathComponent == "\(stem) clean.\(url.pathExtension)", "clean \(what): named \(stem) clean.\(url.pathExtension)")
            check(ActionEngine.metadataLeft(in: out).isEmpty, "clean \(what): no EXIF, GPS, IPTC, XMP or maker notes left (\(ActionEngine.metadataLeft(in: out)))")
            check(holds(out, secrets).isEmpty, "clean \(what): none of it anywhere in the file's bytes (\(holds(out, secrets)))")
            check(type(out) == type(url), "clean \(what): the same format")
            check(isUpright(out) && corners(out) == upright, "clean \(what): upright (\(corners(out)))")
            check(properties(out)["ProfileName"] as? String == properties(url)["ProfileName"] as? String, "clean \(what): the colour profile is kept (\(properties(out)["ProfileName"] as? String ?? "none"))")
            if lossless {
                check(pixels(out)?.bytes == pixels(url)?.bytes, "clean \(what): the picture itself is the same, pixel for pixel")
            }
        }
        clean(made.tagged, "an upright JPEG", lossless: true)
        clean(made.harbour, "a JPEG on its side")
        check((try? ActionEngine.removeMetadata(made.harbour, quality: 0.9, into: folder("clean"))).map { size($0) } == "1200x800", "clean a JPEG on its side: 1200 x 800 as it is seen")
        // The other formats, made from the tagged pictures, which carries the metadata over.
        let others = folder("tagged")
        for (format, lossless) in [(ImageFormat.png, true), (.tiff, true), (.heic, false)] {
            guard let source = (try? ActionEngine.convert(made.tagged, to: format, quality: 0.9, into: others)).flatMap({ $0 }) else {
                check(false, "clean: no \(format.title) to clean")
                continue
            }
            check(!ActionEngine.metadataLeft(in: source).isEmpty, "clean a \(format.title): it holds metadata to begin with")
            clean(source, "a \(format.title)", lossless: lossless)
        }
        if let turned = (try? ActionEngine.convert(made.harbour, to: .heic, quality: 0.9, into: folder("tagged"))).flatMap({ $0 }) { clean(turned, "a HEIC from a turned picture") }
        check((try? ActionEngine.removeMetadata(made.broken, quality: 0.9, into: folder("clean"))) == nil, "clean: a file that is no picture fails")
    }

    // MARK: Stitch

    private static func stitching(_ made: Fixtures) {
        func stitched(_ urls: [URL], _ direction: StitchDirection) -> URL? { try? ActionEngine.stitch(urls, direction, into: folder("stitch")) }
        let row = stitched([made.poster, made.strip], .sideBySide)
        check(row?.lastPathComponent == "Stitched.png" && row.map(type) == "public.png", "stitch: gives Stitched.png, a PNG")
        check(row.map(size) == "600x300", "stitch: 400 x 300 beside 200 x 300 is 600 x 300 (\(row.map(size) ?? ""))")
        let rowPixels = row.flatMap(pixels)
        check(rowPixels.map { [colour($0, 0.05, 0.1), colour($0, 0.6, 0.1), colour($0, 0.72, 0.9), colour($0, 0.95, 0.9)] } == ["red", "green", "blue", "yellow"], "stitch: the first on the left, the second on the right")
        let column = stitched([made.poster, made.banner], .stacked)
        check(column.map(size) == "400x400", "stitch: 400 x 300 above 400 x 100 is 400 x 400 (\(column.map(size) ?? ""))")
        let columnPixels = column.flatMap(pixels)
        check(columnPixels.map { [colour($0, 0.1, 0.05), colour($0, 0.1, 0.7), colour($0, 0.1, 0.8), colour($0, 0.9, 0.95)] } == ["red", "blue", "red", "yellow"], "stitch: the first on top, the second under it")
        let mixed = stitched([made.poster, made.tile], .sideBySide)
        check(mixed.map(size) == "700x300", "stitch: a taller picture is brought down to the shorter one's height, none made bigger (\(mixed.map(size) ?? ""))")
        let turned = stitched([made.harbour, made.tagged], .stacked)
        check(turned.map(size) == "900x1200", "stitch: a picture on its side is joined upright, and widths are matched (\(turned.map(size) ?? ""))")
        check(turned.flatMap(pixels).map { [colour($0, 0.1, 0.05), colour($0, 0.9, 0.05), colour($0, 0.1, 0.45), colour($0, 0.9, 0.95)] } == ["red", "green", "blue", "yellow"], "stitch: with its corners where they belong")
        let three = stitched([made.strip, made.strip, made.poster], .sideBySide)
        check(three.map(size) == "800x300", "stitch: three in a row (\(three.map(size) ?? ""))")
        check(stitched([made.plain, made.poster], .sideBySide).flatMap(pixels).map { colour($0, 0.4, 0.9) } == "clear", "stitch: a see-through part stays see-through")
        check(stitched([made.poster], .sideBySide) == nil, "stitch: one picture alone is nothing to stitch")
        check(stitched([made.poster, made.broken], .sideBySide) == nil, "stitch: a file that is no picture fails the whole")
    }

    // MARK: PDF

    private static func pageSizes(_ document: PDFDocument) -> [String] {
        (0..<document.pageCount).map { index in
            let box = document.page(at: index)?.bounds(for: .mediaBox) ?? .zero
            return "\(Int(box.width.rounded()))x\(Int(box.height.rounded()))"
        }
    }

    private static func pdfs(_ made: Fixtures) {
        do {
            let out = try ActionEngine.makePDF([made.harbour, made.twoPages, made.plain, made.onePage], into: folder("pdf"))
            guard let document = PDFDocument(url: out) else {
                check(false, "pdf: the result does not open")
                return
            }
            check(out.lastPathComponent == "Combined.pdf", "pdf: several things give Combined.pdf")
            check(document.pageCount == 5, "pdf: a picture, two pages, a picture and a page make five pages (\(document.pageCount))")
            check(pageSizes(document) == ["1200x800", "612x792", "500x400", "640x480", "300x300"], "pdf: in shelf order, each page its own size (\(pageSizes(document)))")
            check(document.page(at: 1)?.string?.contains("First page alpha") == true && document.page(at: 2)?.string?.contains("Second page beta") == true && document.page(at: 4)?.string?.contains("Lone page gamma") == true,
                  "pdf: the PDFs' pages keep their text, in order")
            if let page = document.page(at: 0), let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.scaleBy(x: 0.5, y: 0.5)
                page.draw(with: .mediaBox, to: context)
                let drawn = context.makeImage().flatMap { pixels($0) }
                check(drawn.map { [colour($0, 0.1, 0.1), colour($0, 0.9, 0.1), colour($0, 0.1, 0.9), colour($0, 0.9, 0.9)].joined(separator: " ") } == upright, "pdf: the picture stored on its side is upright on its page")
            } else {
                check(false, "pdf: the first page cannot be drawn")
            }
            let single = try ActionEngine.makePDF([made.tile], into: folder("pdf"))
            check(single.lastPathComponent == "Tile.pdf" && PDFDocument(url: single)?.pageCount == 1, "pdf: one picture gives Name.pdf with one page")
            let jpeg = (try? Data(contentsOf: made.tile).count) ?? 0, pdf = (try? Data(contentsOf: single).count) ?? 0
            check(pdf > 0 && pdf < jpeg + 6000, "pdf: a JPEG goes in as it is, not decoded and packed again (\(jpeg) bytes in, \(pdf) out)")
            let fine = folder("fine")
            write(quadrants(1000, 600), orientation: 1, as: .png, to: fine.appendingPathComponent("Retina.png"), dpi: 144)
            let retina = try ActionEngine.makePDF([fine.appendingPathComponent("Retina.png")], into: folder("pdf"))
            check(PDFDocument(url: retina).map(pageSizes) == ["500x300"], "pdf: a picture that says it is 144 pixels to the inch gets a page half its pixels (\(PDFDocument(url: retina).map(pageSizes) ?? []))")
            let two = try ActionEngine.makePDF([made.onePage, made.twoPages], into: folder("pdf"))
            check(PDFDocument(url: two).map(pageSizes) == ["300x300", "612x792", "500x400"], "pdf: two PDFs are joined in order")
        } catch {
            check(false, "pdf: \(error)")
        }
        check(PDFDocument(url: made.locked)?.isLocked == true, "pdf: the PDF made with a password is locked (\(PDFDocument(url: made.locked).map { "encrypted \($0.isEncrypted), locked \($0.isLocked)" } ?? "does not open"))")
        var refused = false
        do { _ = try ActionEngine.makePDF([made.onePage, made.locked], into: folder("pdf")) } catch { refused = error as? ActionError == .locked(made.locked.path) }
        check(refused, "pdf: and joining it is refused")
        check((try? ActionEngine.makePDF([made.broken], into: folder("pdf"))) == nil, "pdf: a file that is no picture fails")
    }

    // MARK: Recognize text

    private static func reading(_ made: Fixtures) {
        func has(_ text: String?, _ words: [String]) -> Bool {
            guard let text = text?.uppercased() else { return false }
            return words.allSatisfy { text.contains($0) }
        }
        let drawn = ["DOTSHELF READS", "LIGHTHOUSE 2718"]
        let plain = try? ActionEngine.recognizeText(in: [made.words])
        check(has(plain, drawn), "text: the words drawn into a picture are read (\(plain?.replacingOccurrences(of: "\n", with: " / ") ?? "nothing"))")
        check(plain?.components(separatedBy: "\n").count == 2, "text: as two lines")
        let turned = try? ActionEngine.recognizeText(in: [made.wordsTurned])
        check(has(turned, drawn), "text: and from a picture stored on its side (\(turned?.replacingOccurrences(of: "\n", with: " / ") ?? "nothing"))")
        let pages = try? ActionEngine.recognizeText(in: [made.twoPages])
        check(pages == "First page alpha\n\nSecond page beta", "text: a PDF with text in it gives that text exactly, page by page (\(pages ?? "nothing"))")
        let scan = try? ActionEngine.recognizeText(in: [made.scan])
        check(has(scan, drawn), "text: a PDF that is only a picture of words is read too (\(scan?.replacingOccurrences(of: "\n", with: " / ") ?? "nothing"))")
        let both = try? ActionEngine.recognizeText(in: [made.onePage, made.words])
        check(both?.hasPrefix("Lone page gamma\n\n") == true && has(both, drawn), "text: several files are read in order, a blank line between")
        check((try? ActionEngine.recognizeText(in: [made.poster])) == "", "text: a picture with no words gives none")
        check((try? ActionEngine.recognizeText(in: [made.locked])) == nil, "text: a locked PDF is refused")
    }

    // MARK: Copy, move, rename

    private static func filing(_ made: Fixtures) {
        let work = folder("filing"), there = work.appendingPathComponent("There", isDirectory: true), here = work.appendingPathComponent("Here", isDirectory: true)
        try? files.createDirectory(at: there, withIntermediateDirectories: true)
        try? files.createDirectory(at: here, withIntermediateDirectories: true)

        let first = try? ActionEngine.copy(made.notes, to: there), second = try? ActionEngine.copy(made.notes, to: there), third = try? ActionEngine.copy(made.otherNotes, to: there)
        check(first?.lastPathComponent == "Notes.txt" && second?.lastPathComponent == "Notes 2.txt" && third?.lastPathComponent == "Notes 3.txt", "copy: the same name three times gives Notes, Notes 2, Notes 3")
        check(first.map { same($0, made.notes) } == true && third.map { same($0, made.otherNotes) } == true, "copy: each copy whole, none written over another")
        let tree = try? ActionEngine.copy(made.project, to: there), treeAgain = try? ActionEngine.copy(made.project, to: there)
        check(tree?.lastPathComponent == "Project" && treeAgain?.lastPathComponent == "Project 2", "copy: a folder twice gives Project and Project 2")
        check(tree.map { snapshot($0) == snapshot(made.project) } == true, "copy: with everything in it")
        check((try? ActionEngine.copy(made.notes, to: work.appendingPathComponent("No such folder"))) == nil, "copy: into a folder that is not there fails")
        check((try? ActionEngine.copy(root.appendingPathComponent("gone.txt"), to: there)) == nil, "copy: a file that is gone fails")
        var inside = false
        do { _ = try ActionEngine.copy(there, to: there.appendingPathComponent("Project")) } catch { inside = error as? ActionError == .intoItself }
        check(inside, "copy: a folder cannot be copied into itself")

        // Files of this check's own to move and rename: the originals must stay as they are.
        func mine(_ name: String, _ text: String, in folder: URL) -> URL {
            let url = folder.appendingPathComponent(name)
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let a = mine("Letter.txt", "one", in: here), b = mine("Letter.txt", "two", in: work)
        let moved = try? ActionEngine.move(a, to: there)
        check(moved?.lastPathComponent == "Letter.txt" && !files.fileExists(atPath: a.path) && (moved.flatMap { try? String(contentsOf: $0, encoding: .utf8) }) == "one", "move: the file is in the new folder and gone from the old")
        let movedToo = try? ActionEngine.move(b, to: there)
        check(movedToo?.lastPathComponent == "Letter 2.txt" && (moved.flatMap { try? String(contentsOf: $0, encoding: .utf8) }) == "one" && (movedToo.flatMap { try? String(contentsOf: $0, encoding: .utf8) }) == "two",
              "move: a second file of that name becomes Letter 2, the first untouched")
        check(moved.flatMap { try? ActionEngine.move($0, to: there) } == moved, "move: a file already in the folder stays as it is")
        let box = work.appendingPathComponent("Box", isDirectory: true)
        try? files.createDirectory(at: box.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        check((try? ActionEngine.move(box, to: box.appendingPathComponent("Inner"))) == nil && files.fileExists(atPath: box.appendingPathComponent("Inner").path), "move: a folder cannot be moved into itself, and is left alone")
        let movedBox = try? ActionEngine.move(box, to: there)
        check(movedBox.map { files.fileExists(atPath: $0.appendingPathComponent("Inner").path) } == true && !files.fileExists(atPath: box.path), "move: a folder moves with what is in it")
        check((try? ActionEngine.move(mine("Stay.txt", "stay", in: here), to: work.appendingPathComponent("No such folder"))) == nil && files.fileExists(atPath: here.appendingPathComponent("Stay.txt").path), "move: into a folder that is not there fails and moves nothing")

        let trip = work.appendingPathComponent("Trip", isDirectory: true)
        try? files.createDirectory(at: trip, withIntermediateDirectories: true)
        let sources = [mine("c.png", "C", in: trip), mine("a.jpg", "A", in: trip), mine("b.txt", "B", in: trip), mine("no extension", "D", in: trip)]
        let renamed = try? ActionEngine.rename(sources, base: "Trip")
        check(renamed?.map(\.lastPathComponent) == ["Trip 1.png", "Trip 2.jpg", "Trip 3.txt", "Trip 4"], "rename: Base 1, Base 2 … in order, each keeping its extension (\(renamed?.map(\.lastPathComponent) ?? []))")
        check(renamed?.compactMap { try? String(contentsOf: $0, encoding: .utf8) } == ["C", "A", "B", "D"] && sources.allSatisfy { !files.fileExists(atPath: $0.path) }, "rename: each file under its new name, none under the old")

        let taken = mine("Day 2.txt", "in the way", in: trip)
        let more = [mine("x.txt", "X", in: trip), mine("y.txt", "Y", in: trip), mine("z.txt", "Z", in: trip)]
        check(ActionEngine.renamePlan(more, base: "Day").map(\.lastPathComponent) == ["Day 1.txt", "Day 3.txt", "Day 4.txt"], "rename: a number whose name is taken is passed over")
        let around = try? ActionEngine.rename(more, base: "Day")
        check(around?.map(\.lastPathComponent) == ["Day 1.txt", "Day 3.txt", "Day 4.txt"] && (try? String(contentsOf: taken, encoding: .utf8)) == "in the way", "rename: and the file that had it is not written over")

        // Two files that trade names: neither may be lost on the way.
        let swap = work.appendingPathComponent("Swap", isDirectory: true)
        try? files.createDirectory(at: swap, withIntermediateDirectories: true)
        let two = mine("Pair 2.txt", "was two", in: swap), one = mine("Pair 1.txt", "was one", in: swap)
        let swapped = try? ActionEngine.rename([two, one], base: "Pair")
        check(swapped?.map(\.lastPathComponent) == ["Pair 1.txt", "Pair 2.txt"] && swapped?.compactMap { try? String(contentsOf: $0, encoding: .utf8) } == ["was two", "was one"], "rename: two files trading names both keep their contents")
        check(((try? files.contentsOfDirectory(atPath: swap.path)) ?? []).sorted() == ["Pair 1.txt", "Pair 2.txt"], "rename: and nothing else is left in the folder")
        let capitals = try? ActionEngine.rename([mine("shot 1.txt", "small", in: swap)], base: "Shot")
        check(capitals?.first?.lastPathComponent == "Shot 1.txt" && ((try? files.contentsOfDirectory(atPath: swap.path)) ?? []).contains("Shot 1.txt"), "rename: a change of capitals only is made")

        // One that cannot be renamed undoes the ones before it.
        let open = work.appendingPathComponent("Open", isDirectory: true), shut = work.appendingPathComponent("Shut", isDirectory: true)
        try? files.createDirectory(at: open, withIntermediateDirectories: true)
        try? files.createDirectory(at: shut, withIntermediateDirectories: true)
        let free = mine("free.txt", "free", in: open), held = mine("held.txt", "held", in: shut)
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shut.path)
        let failed = (try? ActionEngine.rename([free, held], base: "New")) == nil
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shut.path)
        check(failed && files.fileExists(atPath: free.path) && files.fileExists(atPath: held.path) && !files.fileExists(atPath: open.appendingPathComponent("New 1.txt").path),
              "rename: when one file cannot be renamed, the others get their old names back")
        check((try? ActionEngine.rename([free], base: " / ")) != nil && files.fileExists(atPath: open.appendingPathComponent("- 1.txt").path), "rename: a slash in the name is made a dash")
        check((try? ActionEngine.rename([held], base: "  ")) == nil, "rename: an empty name is refused")
        check((try? ActionEngine.rename([root.appendingPathComponent("gone.txt")], base: "X")) == nil, "rename: a file that is gone is refused")
    }

    // MARK: Menus

    private static func titles(_ entries: [NSMenuItem]) -> [String] { entries.map { $0.isSeparatorItem ? "-" : $0.title } }

    private static func sub(_ entries: [NSMenuItem], _ title: String) -> [String]? {
        entries.first { $0.title == title }?.submenu.map { titles($0.items) }
    }

    private static func menus(_ made: Fixtures) {
        let shelf = ShelfStore.shared.open(items: [])
        let controller = ShelfController(shelf: shelf)
        defer { ShelfStore.shared.close(shelf.id) }
        func entries(_ items: [ShelfItem]) -> [NSMenuItem] { Actions.entries(for: items, on: controller) }
        func has(_ items: [ShelfItem], _ wanted: [String], not unwanted: [String], _ what: String) {
            let found = titles(entries(items))
            let missing = wanted.filter { !found.contains($0) }, extra = unwanted.filter { title in found.contains { $0.hasPrefix(title) } }
            check(missing.isEmpty && extra.isEmpty, "menu: \(what)\(missing.isEmpty ? "" : " — missing \(missing)")\(extra.isEmpty ? "" : " — should not have \(extra)")")
        }
        let picture = ShelfItem.file(made.harbour), png = ShelfItem.file(made.plain), paper = ShelfItem.file(made.twoPages), page = ShelfItem.file(made.onePage)
        let notes = ShelfItem.file(made.notes), tree = ShelfItem.file(made.project), words = ShelfItem.text("Some words"), link = ShelfItem.link(URL(string: "https://example.com/atlas")!, title: "Atlas")
        let gone = ShelfItem.file(root.appendingPathComponent("not there.jpg"))
        let old = (Preferences.shared.favouriteFolders, Preferences.shared.imageFormat)
        Preferences.shared.favouriteFolders = []
        Preferences.shared.imageFormat = .jpeg

        has([picture], ["Share", "AirDrop", "Copy to…", "Move to…", "Move to Trash", "Compress", "Convert to", "Resize", "Remove Metadata", "Make PDF", "Recognize Text"], not: ["Stitch", "Rename"], "one picture gets everything but stitching and batch renaming")
        has([picture, png], ["Stitch", "Rename 2 Items…", "Convert to", "Make PDF"], not: [], "two pictures can be stitched and renamed together")
        has([tree], ["Share", "AirDrop", "Copy to…", "Move to…", "Move to Trash", "Compress"], not: ["Convert", "Resize", "Remove Metadata", "Stitch", "Make PDF", "Recognize Text", "Rename"], "a folder can be compressed, copied, moved, trashed, and nothing to do with pictures")
        has([notes], ["Compress", "Copy to…", "Move to Trash"], not: ["Convert", "Resize", "Remove Metadata", "Stitch", "Make PDF", "Recognize Text"], "a text file likewise")
        has([paper], ["Recognize Text", "Compress"], not: ["Make PDF", "Convert", "Resize", "Remove Metadata", "Stitch"], "one PDF can be read, and is a PDF already")
        has([paper, page], ["Make PDF", "Recognize Text", "Rename 2 Items…"], not: ["Convert", "Stitch"], "two PDFs can be joined")
        has([words], ["Share"], not: ["AirDrop", "Copy", "Move", "Compress", "Convert", "Resize", "Remove Metadata", "Stitch", "Make PDF", "Recognize Text", "Rename"], "a piece of text can only be shared")
        has([link], ["Share", "AirDrop"], not: ["Copy", "Move", "Compress", "Convert", "Make PDF", "Recognize Text"], "a link can be shared and sent")
        check(entries([gone]).isEmpty && entries([]).isEmpty, "menu: a file that is gone, or nothing at all, gets no entries")
        has([picture, notes, words], ["Compress 2 Files", "Convert Image to", "Resize Image", "Remove Metadata from Image", "Make PDF from Image", "Move 2 Files to Trash", "Copy 2 Files to…"], not: ["Stitch"], "entries about part of what is chosen say which part")
        has([picture, png, notes], ["Convert 2 Images to", "Stitch 2 Images", "Remove Metadata from 2 Images", "Make PDF from 2 Items", "Rename 3 Items…"], not: [], "and how many")
        let archive = (try? ActionEngine.zip([made.notes], into: folder("menu"))).map { ShelfItem.file($0) }
        has(archive.map { [$0] } ?? [], ["Copy to…", "Move to Trash"], not: ["Compress"], "an archive is not offered compressing")

        check(sub(entries([picture]), "Convert to") == ["PNG", "HEIC", "TIFF"], "menu: a JPEG is not offered JPEG (\(sub(entries([picture]), "Convert to") ?? []))")
        check(sub(entries([picture, png]), "Convert to") == ["JPEG", "PNG", "HEIC", "TIFF"], "menu: a JPEG and a PNG together are offered all four, the chosen format first")
        Preferences.shared.imageFormat = .heic
        check(sub(entries([picture, png]), "Convert to") == ["HEIC", "JPEG", "PNG", "TIFF"], "menu: with HEIC chosen in Settings, HEIC comes first")
        check(sub(entries([picture]), "Resize") == ["50%", "25%", "-", "Fit Within 2560 px", "Fit Within 1920 px", "Fit Within 1280 px", "Fit Within 640 px"], "menu: resizing offers two shares and four sizes")
        check(sub(entries([picture, png]), "Stitch") == ["Side by Side", "Stacked"], "menu: stitching offers both ways")

        let favourite = folder("Projects"), other = folder("Print shop")
        Preferences.shared.favouriteFolders = [favourite.path, other.path]
        check(sub(entries([notes]), "Copy to") == [favourite.lastPathComponent, other.lastPathComponent, "-", "Choose…"], "menu: favourite folders are listed under Copy to, then Choose…")
        check(sub(entries([notes]), "Move to") == [favourite.lastPathComponent, other.lastPathComponent, "-", "Choose…"], "menu: and under Move to")
        Preferences.shared.favouriteFolders = []
        check(Actions.addFavourite(favourite) && !Actions.addFavourite(favourite) && Preferences.shared.favouriteFolders == [favourite.path], "menu: a folder is kept as a favourite once")
        Preferences.shared.favouriteFolders = old.0
        Preferences.shared.imageFormat = old.1

        let everything = entries([picture, png, paper, notes, tree, words, link])
        let all = titles(everything)
        check(all.first == "-" && all.last != "-" && !zip(all, all.dropFirst()).contains { $0 == "-" && $1 == "-" }, "menu: groups are set off by single separators, beginning with one")
        check(everything.allSatisfy { $0.isSeparatorItem || $0.image != nil }, "menu: every entry has its symbol")
        let dead = everything.filter { !$0.isSeparatorItem && (($0.title != "Share" && $0.submenu?.items.isEmpty == true) || !$0.isEnabled) }
        check(dead.isEmpty, "menu: no entry is greyed out, no submenu empty (\(titles(dead)))")
        check(everything.first { $0.title == "Share" }?.submenu != nil || everything.first { $0.title == "Share" }?.action != nil, "menu: Share is the system's own share menu")
        let started = CFAbsoluteTimeGetCurrent()
        for _ in 0..<50 { _ = entries([picture, png, paper, notes, tree, words, link]) }
        let each = (CFAbsoluteTimeGetCurrent() - started) / 50 * 1000
        print(String(format: "measure menu: the entries for seven items are built in %.2f ms", each))
        check(each < 8, "menu: built in well under a frame")

        print("menu for a JPEG, a PNG, a PDF, a text file, a folder, a text and a link:")
        for entry in everything {
            print(entry.isSeparatorItem ? "    ────────" : "    \(entry.title)\(entry.submenu.map { $0.items.isEmpty ? "  ▸" : "  ▸  " + titles($0.items).joined(separator: " | ") } ?? "")")
        }
    }

    // MARK: On a shelf

    private static func wait(_ start: (@escaping () -> Void) -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in start { continuation.resume() } }
    }

    private static func shelves(_ made: Fixtures, _ board: NSPasteboard) async {
        let store = ShelfStore.shared
        func shelf(_ urls: [URL]) -> ShelfController { ShelfController(shelf: store.open(items: urls.map { ShelfItem.file($0) })) }
        func names(_ controller: ShelfController) -> [String] { controller.shelf.items.map(\.name) }
        func held(_ item: ShelfItem?) -> Bool { item?.owned == true && item?.fileURL?.path.hasPrefix(store.holding.standardizedFileURL.path + "/") == true }

        // Compress: the archive takes the place of what went into it, and Undo brings that back.
        var controller = shelf([made.harbour, made.notes, made.plain])
        let ids = controller.shelf.items.map(\.id)
        await wait { done in
            Actions.compress(controller.shelf.items, on: controller, then: done)
            check(controller.view.displayedWords == "ZIPPING" && ActionRunner.isBusy(controller.shelfID), "shelf: while the archive is made the display says ZIPPING")
        }
        check(names(controller) == ["Archive.zip"], "shelf: the archive takes the place of the three items (\(names(controller)))")
        check(held(controller.shelf.items.first), "shelf: it is a file the app holds, in the holding folder")
        check(controller.view.displayedWords == "ZIPPED" && !ActionRunner.isBusy(controller.shelfID), "shelf: and the display says ZIPPED")
        check(store.undoRemove() && Array(controller.shelf.items.map(\.id).dropFirst()) == ids && names(controller) == ["Archive.zip", "Harbour.jpg", "Notes.txt", "Plain.png"], "shelf: Undo puts the originals back on the shelf in their order, after the archive (\(names(controller)))")

        // One picture among others: the copy lands where the original was.
        controller = shelf([made.notes, made.harbour, made.budget])
        await wait { Actions.convert([controller.shelf.items[1]], to: .png, on: controller, then: $0) }
        check(names(controller) == ["Notes.txt", "Harbour.png", "Budget.csv"], "shelf: a converted picture takes its original's place between the others (\(names(controller)))")
        check(held(controller.shelf.items[1]) && controller.view.displayedWords == "DONE", "shelf: held by the app, and the display says DONE (\(controller.view.displayedWords))")
        check(store.undoRemove() && names(controller) == ["Notes.txt", "Harbour.png", "Harbour.jpg", "Budget.csv"], "shelf: Undo puts the original back beside its copy (\(names(controller)))")

        // With Option: the originals stay, each copy after its original.
        controller = shelf([made.harbour, made.tile, made.notes])
        await wait { Actions.resize(Array(controller.shelf.items.prefix(2)), .scale(0.5), on: controller, keepOriginals: true, then: $0) }
        check(names(controller) == ["Harbour.jpg", "Harbour 600px.jpg", "Tile.jpg", "Tile 300px.jpg", "Notes.txt"], "shelf: keeping the originals, each smaller copy sits after its original (\(names(controller)))")
        check(controller.view.displayedWords == "RESIZED", "shelf: and the display says RESIZED (\(controller.view.displayedWords))")

        // Some pictures need nothing done: they stay as they are.
        controller = shelf([made.plain, made.harbour])
        await wait { Actions.convert(controller.shelf.items, to: .png, on: controller, then: $0) }
        check(names(controller) == ["Plain.png", "Harbour.png"] && controller.shelf.items[0].owned == false, "shelf: converting to PNG leaves the PNG alone and converts the JPEG (\(names(controller)))")
        controller = shelf([made.poster])
        await wait { Actions.resize(controller.shelf.items, .fit(2560), on: controller, then: $0) }
        check(names(controller) == ["Poster.png"] && controller.shelf.items[0].owned == false && controller.view.displayedWords == "NO NEED", "shelf: a picture that fits already stays, and the display says NO NEED")
        check(((try? files.contentsOfDirectory(atPath: store.holding.path)) ?? []).allSatisfy { !(((try? files.contentsOfDirectory(atPath: store.holding.appendingPathComponent($0).path)) ?? []).isEmpty) }, "shelf: no empty folder is left in the holding folder")

        // Failure: nothing changes, the display says so, and there is a sound.
        controller = shelf([made.broken, made.notes])
        beeps = 0
        await wait { Actions.removeMetadata([controller.shelf.items[0]], on: controller, then: $0) }
        check(names(controller) == ["Broken.jpg", "Notes.txt"] && controller.view.displayedWords == "FAILED" && beeps == 1, "shelf: a picture that cannot be read stays, the display says FAILED, and there is one beep")
        controller = shelf([made.broken, made.tagged])
        beeps = 0
        await wait { Actions.removeMetadata(controller.shelf.items, on: controller, then: $0) }
        check(names(controller) == ["Broken.jpg", "Tagged clean.jpg"] && controller.view.displayedWords == "1 FAILED" && beeps == 1, "shelf: one of two failing leaves that one and replaces the other (\(names(controller)), \(controller.view.displayedWords))")

        // Stitch and PDF: one result for several.
        controller = shelf([made.poster, made.notes, made.strip])
        await wait { Actions.stitch([controller.shelf.items[0], controller.shelf.items[2]], .sideBySide, on: controller, then: $0) }
        check(names(controller) == ["Stitched.png", "Notes.txt"] && controller.view.displayedWords == "STITCHED", "shelf: stitched pictures become one, where the first was (\(names(controller)))")
        controller = shelf([made.tile, made.twoPages])
        await wait { Actions.makePDF(controller.shelf.items, on: controller, keepOriginals: true, then: $0) }
        check(names(controller) == ["Tile.jpg", "Two pages.pdf", "Combined.pdf"] && controller.view.displayedWords == "PDF MADE", "shelf: a PDF made keeping the originals comes after them (\(names(controller)))")

        // Text: a new item after what it was read from, and on the clipboard (one made for this check).
        controller = shelf([made.words, made.notes])
        await wait { Actions.recognizeText([controller.shelf.items[0]], on: controller, then: $0) }
        let read = controller.shelf.items.count == 3 ? controller.shelf.items[1] : nil
        check(read?.kind == .text && read?.text?.uppercased().contains("LIGHTHOUSE 2718") == true, "shelf: recognized text becomes a text item after its picture (\(names(controller)))")
        check(board.string(forType: .string) == read?.text && read != nil, "shelf: and is copied")
        check(controller.shelf.items.first?.name == "Words.png" && controller.view.displayedWords == "GOT TEXT", "shelf: the picture stays, and the display says GOT TEXT")
        controller = shelf([made.poster])
        await wait { Actions.recognizeText(controller.shelf.items, on: controller, then: $0) }
        check(controller.shelf.items.count == 1 && controller.view.displayedWords == "NO TEXT", "shelf: a picture without words adds nothing, and the display says NO TEXT")

        // Two actions on one shelf at the same moment.
        controller = shelf([made.harbour, made.tagged, made.notes])
        let all = controller.shelf.items
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var left = 3
            let done = {
                left -= 1
                if left == 0 { continuation.resume() }
            }
            Actions.compress(all, on: controller, keepOriginals: true, then: done)
            Actions.convert(Array(all.prefix(2)), to: .tiff, on: controller, keepOriginals: true, then: done)
            Actions.resize(Array(all.prefix(2)), .fit(300), on: controller, keepOriginals: true, then: done)
            check(controller.view.displayedWords == "RESIZING", "shelf: with three actions begun at once, the display says the last")
        }
        check(Set(names(controller)) == ["Harbour.jpg", "Tagged.jpg", "Notes.txt", "Archive.zip", "Harbour.tiff", "Tagged.tiff", "Harbour 300px.jpg", "Tagged 300px.jpg"] && controller.shelf.items.count == 8,
              "shelf: three actions at once each add what they made, nothing twice, nothing lost (\(names(controller)))")
        check(Array(names(controller).prefix(1)) == ["Harbour.jpg"] && !ActionRunner.isBusy(controller.shelfID), "shelf: and the shelf is at rest afterwards")
        check(controller.shelf.items.filter(\.owned).allSatisfy { $0.fileURL != nil }, "shelf: every result is a file that is there")
        // The same items replaced by two actions: the second finds them gone and still adds its result.
        controller = shelf([made.poster, made.strip])
        let pair = controller.shelf.items
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var left = 2
            let done = {
                left -= 1
                if left == 0 { continuation.resume() }
            }
            Actions.stitch(pair, .stacked, on: controller, then: done)
            Actions.compress(pair, on: controller, then: done)
        }
        check(Set(names(controller)) == ["Stitched.png", "Archive.zip"], "shelf: two actions replacing the same items leave both results and no original (\(names(controller)))")

        // Copy, move and rename work on files of this check's own.
        let work = folder("shelf"), from = work.appendingPathComponent("From", isDirectory: true), to = work.appendingPathComponent("To", isDirectory: true)
        try? files.createDirectory(at: from, withIntermediateDirectories: true)
        try? files.createDirectory(at: to, withIntermediateDirectories: true)
        func mine(_ name: String) -> URL {
            let url = from.appendingPathComponent(name)
            try? name.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        controller = shelf([mine("One.txt"), mine("Two.txt")])
        await wait { Actions.copy(controller.shelf.items, to: to, on: controller, then: $0) }
        check(files.fileExists(atPath: to.appendingPathComponent("One.txt").path) && files.fileExists(atPath: to.appendingPathComponent("Two.txt").path) && files.fileExists(atPath: from.appendingPathComponent("One.txt").path),
              "shelf: Copy to puts copies in the folder and leaves the files where they were")
        check(names(controller) == ["One.txt", "Two.txt"] && controller.shelf.items.allSatisfy { $0.path?.hasPrefix(from.path) == true } && controller.view.displayedWords == "COPIED", "shelf: the items stay, pointing at the originals, and the display says COPIED")

        let before = controller.shelf.items
        await wait { Actions.move(controller.shelf.items, to: to, on: controller, keepOnShelf: false, then: $0) }
        check(controller.shelf.isEmpty && controller.view.displayedWords == "MOVED", "shelf: moved files leave the shelf, and the display says MOVED")
        check(files.fileExists(atPath: to.appendingPathComponent("One 2.txt").path) && !files.fileExists(atPath: from.appendingPathComponent("One.txt").path), "shelf: the files are in the folder under free names, and gone from where they were")
        check(store.undoRemove() && controller.shelf.items.map(\.id) == before.map(\.id) && controller.shelf.items.map(\.path) == [to.appendingPathComponent("One 2.txt").path, to.appendingPathComponent("Two 2.txt").path],
              "shelf: Undo puts them back on the shelf, pointing at where they are now")

        controller = shelf([mine("Three.txt")])
        let kept = controller.shelf.items[0]
        await wait { Actions.move(controller.shelf.items, to: to, on: controller, keepOnShelf: true, then: $0) }
        check(controller.shelf.items.map(\.id) == [kept.id] && controller.shelf.items[0].fileURL?.path == to.appendingPathComponent("Three.txt").path, "shelf: a moved file kept on the shelf follows the file")
        store.setPinned(true, controller.shelfID)
        await wait { Actions.move(controller.shelf.items, to: from, on: controller, then: $0) }
        check(controller.shelf.items.map(\.id) == [kept.id] && controller.shelf.items[0].fileURL?.path == from.appendingPathComponent("Three.txt").path, "shelf: a shelf that keeps its items keeps a moved file without being told")
        beeps = 0
        await wait { Actions.move(controller.shelf.items, to: work.appendingPathComponent("No such folder"), on: controller, then: $0) }
        check(controller.shelf.items[0].fileURL?.path == from.appendingPathComponent("Three.txt").path && controller.view.displayedWords == "FAILED" && beeps == 1, "shelf: a move that fails leaves file and item as they were")

        // A held file moved out of the holding folder is the user's from then on.
        controller = shelf([made.poster])
        await wait { Actions.convert(controller.shelf.items, to: .jpeg, on: controller, then: $0) }
        check(held(controller.shelf.items.first), "shelf: a converted picture is held by the app")
        await wait { Actions.move(controller.shelf.items, to: to, on: controller, keepOnShelf: true, then: $0) }
        check(controller.shelf.items.first?.owned == false && controller.shelf.items.first?.fileURL?.path == to.appendingPathComponent("Poster.jpg").path, "shelf: moved to a folder, it is an ordinary file there")

        controller = shelf([mine("zebra.png"), mine("apple.jpg"), mine("mango.txt")])
        let old = controller.shelf.items
        await wait { Actions.rename(controller.shelf.items, base: "Fruit", on: controller, then: $0) }
        check(names(controller) == ["Fruit 1.png", "Fruit 2.jpg", "Fruit 3.txt"] && controller.shelf.items.map(\.id) == old.map(\.id) && controller.view.displayedWords == "RENAMED", "shelf: renamed in shelf order, the items following their files (\(names(controller)))")
        check(controller.shelf.items.allSatisfy { $0.fileURL != nil } && !files.fileExists(atPath: from.appendingPathComponent("zebra.png").path), "shelf: the files are there under the new names only")

        // Chosen from the menu, as a click does it: the entry's own action, sent the way AppKit sends it.
        func choose(_ path: [String], _ items: [ShelfItem], on controller: ShelfController) async -> Bool {
            var entries = Actions.entries(for: items, on: controller)
            var found: NSMenuItem?
            for title in path {
                found = entries.first { $0.title == title }
                entries = found?.submenu?.items ?? []
            }
            guard let found, let action = found.action, NSApp.sendAction(action, to: found.target, from: found) else { return false }
            for _ in 0..<500 where ActionRunner.isBusy(controller.shelfID) { try? await Task.sleep(nanoseconds: 10_000_000) }
            return !ActionRunner.isBusy(controller.shelfID)
        }
        controller = shelf([made.poster, made.strip])
        let compressed = await choose(["Compress"], controller.shelf.items, on: controller)
        check(compressed && names(controller).contains("Archive.zip"), "shelf: choosing Compress in the menu makes the archive (\(names(controller)))")
        controller = shelf([made.tile])
        let converted = await choose(["Convert to", "PNG"], controller.shelf.items, on: controller)
        check(converted && names(controller).contains("Tile.png"), "shelf: choosing Convert to, PNG in the menu makes the PNG (\(names(controller)))")
        controller = shelf([made.tile])
        let fitted = await choose(["Resize", "Fit Within 640 px"], controller.shelf.items, on: controller)
        check(fitted && names(controller) == ["Tile.jpg"] && controller.view.displayedWords == "NO NEED", "shelf: choosing Fit Within 640 px for a 600 pixel picture changes nothing (\(names(controller)))")

        // The Trash is never used here: only that the entry is offered for files and not for text.
        check(titles(Actions.entries(for: controller.shelf.items, on: controller)).contains("Move to Trash") && !titles(Actions.entries(for: [.text("words")], on: controller)).contains("Move to Trash"), "shelf: Move to Trash is offered for files, not for text")
        for open in store.shelves { store.close(open.id) }
        store.clearRecent()
    }

    // MARK: A big picture

    /// Memory this app is using, as Activity Monitor counts it.
    nonisolated private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Runs `body`, timing it and watching how much more memory is in use at the worst moment.
    private static func measured<T>(_ body: () -> T) -> (value: T, seconds: Double, megabytes: Double) {
        let start = footprint()
        let watch = Watch(start: start)
        let thread = Thread { watch.run(footprint) }
        thread.start()
        let began = CFAbsoluteTimeGetCurrent()
        let value = body()
        let seconds = CFAbsoluteTimeGetCurrent() - began
        return (value, seconds, watch.stop() - start)
    }

    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var peak: Double
        private var going = true
        private let ended = DispatchSemaphore(value: 0)

        init(start: Double) { peak = start }

        func run(_ read: () -> Double) {
            while true {
                let now = read()
                lock.lock()
                peak = max(peak, now)
                let on = going
                lock.unlock()
                if !on { break }
                usleep(500)
            }
            ended.signal()
        }

        func stop() -> Double {
            lock.lock()
            going = false
            lock.unlock()
            ended.wait()
            return peak
        }
    }

    /// A 24 megapixel picture, converted and resized: how long it takes and how much memory it holds.
    private static func big() {
        let home = folder("big")
        // A third of a gigabyte of pictures is not left lying about.
        defer {
            let results = root.appendingPathComponent("Results")
            for name in (try? files.contentsOfDirectory(atPath: results.path)) ?? [] where name.hasPrefix("big") { try? files.removeItem(at: results.appendingPathComponent(name)) }
        }
        let width = 6000, height = 4000
        let source = home.appendingPathComponent("Twenty-four.jpg")
        autoreleasepool {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            let gradient = CGGradient(colorsSpace: nil, colors: [RGB(0x1B2A52).cg(), RGB(0xE9836B).cg(), RGB(0xF7C873).cg()] as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
            // Detail all over, as a photograph has: thousands of small shapes, and grain.
            var generator = SystemRandomNumberGenerator()
            for _ in 0..<6000 {
                context.setFillColor(CGColor(srgbRed: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator), blue: .random(in: 0...1, using: &generator), alpha: 0.5))
                let side = CGFloat.random(in: 8...160, using: &generator)
                context.fillEllipse(in: CGRect(x: .random(in: 0...CGFloat(width), using: &generator), y: .random(in: 0...CGFloat(height), using: &generator), width: side, height: side * .random(in: 0.4...1.6, using: &generator)))
            }
            var grain = [UInt8](repeating: 0, count: 256 * 256 * 4)
            for index in grain.indices { grain[index] = index % 4 == 3 ? 40 : UInt8.random(in: 0...255, using: &generator) }
            if let tile = grain.withUnsafeMutableBytes({ CGContext(data: $0.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() }) {
                context.draw(tile, in: CGRect(x: 0, y: 0, width: 256, height: 256), byTiling: true)
            }
            guard let image = context.makeImage() else { return }
            write(image, orientation: 1, as: .jpeg, to: source)
        }
        let megabytes = Double((try? Data(contentsOf: source).count) ?? 0) / 1_048_576
        check(size(source) == "6000x4000", String(format: "big: a 24 megapixel JPEG to work on (%.1f MB; held whole it is 92 MB)", megabytes))

        func report(_ what: String, _ run: () -> URL?) -> (url: URL?, megabytes: Double) {
            let result = measured { autoreleasepool { run() } }
            let bytes = result.value.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
            print(String(format: "measure %@: %.2f s, %.0f MB more memory at its peak, result %.1f MB", what, result.seconds, result.megabytes, Double(bytes) / 1_048_576))
            return (result.value, result.megabytes)
        }
        let small = report("resize 24 MP JPEG to fit 1280") { (try? ActionEngine.resize(source, .fit(1280), quality: 0.82, into: folder("big"))).flatMap { $0 } }
        check(small.url.map(size) == "1280x853", "big: fit within 1280 gives 1280 x 853")
        // Decoded whole it would be the picture's 92 MB on top of the file's own 27.
        check(small.megabytes < 64, String(format: "big: without ever holding the whole picture (%.0f MB)", small.megabytes))
        let half = report("resize 24 MP JPEG to 50%") { (try? ActionEngine.resize(source, .scale(0.5), quality: 0.82, into: folder("big"))).flatMap { $0 } }
        check(half.url.map(size) == "3000x2000", "big: 50% gives 3000 x 2000")
        let tiny = report("resize 24 MP JPEG to fit 640") { (try? ActionEngine.resize(source, .fit(640), quality: 0.82, into: folder("big"))).flatMap { $0 } }
        check(tiny.megabytes < 64, String(format: "big: fit within 640 likewise (%.0f MB)", tiny.megabytes))
        var heic: URL?
        for format in [ImageFormat.heic, .png, .tiff] {
            let made = report("convert 24 MP JPEG to \(format.title)") { (try? ActionEngine.convert(source, to: format, quality: 0.82, into: folder("big"))).flatMap { $0 } }
            check(made.url.map(size) == "6000x4000", "big: converted to \(format.title) at full size")
            check(made.megabytes < 300, String(format: "big: holding no more than a few copies of the picture (%.0f MB)", made.megabytes))
            if format == .heic { heic = made.url }
        }
        if let heic {
            let back = report("convert 24 MP HEIC to JPEG") { (try? ActionEngine.convert(heic, to: .jpeg, quality: 0.82, into: folder("big"))).flatMap { $0 } }
            check(back.url.map(size) == "6000x4000", "big: and back to JPEG")
            let smaller = report("resize 24 MP HEIC to fit 1280") { (try? ActionEngine.resize(heic, .fit(1280), quality: 0.82, into: folder("big"))).flatMap { $0 } }
            check(smaller.url.map { ["1280x853", "1280x854"].contains(size($0)) } == true, "big: a HEIC resizes to 1280 on its long side (\(smaller.url.map(size) ?? "nothing"))")
        }
        let clean = report("remove metadata from 24 MP JPEG") { try? ActionEngine.removeMetadata(source, quality: 0.9, into: folder("big")) }
        check(clean.megabytes < 64, String(format: "big: cleaning an upright JPEG decodes nothing (%.0f MB)", clean.megabytes))
        let packed = report("zip the folder of big pictures") { try? ActionEngine.zip([home.deletingLastPathComponent()], into: folder("bigzip")) }
        check(packed.url != nil && packed.megabytes < 46, String(format: "big: an archive is written a piece at a time (%.0f MB)", packed.megabytes))
    }

    /// An archive past 4 GB: one file too big for the plain form, and files that begin past where it can point.
    private static func huge() {
        let home = folder("huge")
        defer { try? files.removeItem(at: home) }
        let source = home.appendingPathComponent("Huge", isDirectory: true)
        try? files.createDirectory(at: source, withIntermediateDirectories: true)
        // 4.4 GB that will not squeeze: a block of noise much longer than zlib looks back, again and again.
        var generator = SystemRandomNumberGenerator()
        let block = Data((0..<(8 << 20)).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let noise = source.appendingPathComponent("a noise.bin")
        files.createFile(atPath: noise.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: noise) {
            for _ in 0..<560 { try? handle.write(contentsOf: block) }
            try? handle.close()
        }
        // 4.4 GB of nothing, which squeezes to almost nothing, and takes no room on the disk.
        let nothing = source.appendingPathComponent("b nothing.bin")
        files.createFile(atPath: nothing.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: nothing) {
            try? handle.truncate(atOffset: 4_700_000_000)
            try? handle.close()
        }
        try? "after it all\n".write(to: source.appendingPathComponent("c last.txt"), atomically: true, encoding: .utf8)
        let began = CFAbsoluteTimeGetCurrent()
        guard let archive = try? ActionEngine.zip([source], into: home) else {
            check(false, "huge: no archive made")
            return
        }
        let size = (try? archive.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        print(String(format: "measure zip 9.4 GB (4.7 of noise, 4.7 of nothing): %.1f s, archive %.2f GB", CFAbsoluteTimeGetCurrent() - began, Double(size) / 1_073_741_824))
        check(size > 4_697_000_000 && size < 4_720_000_000, "huge: the noise is stored whole and the nothing squeezed away (\(size) bytes)")
        let sound = tool("/usr/bin/unzip", ["-tq", archive.path])
        check(sound.status == 0, "huge: unzip reads every byte back and finds it sound (\(sound.output.trimmingCharacters(in: .whitespacesAndNewlines)))")
        let detail = tool("/usr/bin/unzip", ["-lv", archive.path]).output
        check(detail.contains("4697620480") && detail.contains("4700000000") && detail.contains("Huge/c last.txt"), "huge: with the sizes of both big files and the file after them listed")
        let out = home.appendingPathComponent("out", isDirectory: true)
        try? files.createDirectory(at: out, withIntermediateDirectories: true)
        let last = tool("/usr/bin/unzip", ["-q", archive.path, "Huge/c last.txt", "-d", out.path])
        check(last.status == 0 && (try? String(contentsOf: out.appendingPathComponent("Huge/c last.txt"), encoding: .utf8)) == "after it all\n", "huge: and the file that begins past 4 GB comes out whole")
    }

    // MARK: Pictures

    /// Pictures of a shelf saying what an action is doing, and of the window that asks for a batch's name.
    private static func pictures(_ made: Fixtures) {
        guard let path = App.environment["DOTSHELF_ACTIONS_PICTURES"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for words in ["ZIPPING", "STITCHED", "3 OF 12", "10/100", "TO JPEG", "PDF MADE", "GOT TEXT", "NO NEED", "1 FAILED", "RENAMING"] {
            let controller = ShelfController(shelf: ShelfStore.shared.open(items: Array(Demo.items().prefix(5))))
            controller.panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            controller.view.layoutSubtreeIfNeeded()
            controller.view.hold(words)
            let name = "shelf " + words.lowercased().replacingOccurrences(of: "/", with: "-") + ".png"
            print(Capture.write(controller.view, to: folder.appendingPathComponent(name).path, backdrop: .desk) ? "PICTURE \(folder.appendingPathComponent(name).path)" : "PICTURE FAILED")
            ShelfStore.shared.close(controller.shelfID)
        }
        let prompt = RenamePrompt(names: ["Harbour at dusk.jpg", "Harbour from the pier.jpg", "Harbour lights.png", "Harbour map.pdf"])
        prompt.alert.layout()
        if let content = prompt.alert.window.contentView {
            content.layoutSubtreeIfNeeded()
            print(Capture.write(content, to: folder.appendingPathComponent("rename.png").path, backdrop: .light) ? "PICTURE \(folder.appendingPathComponent("rename.png").path)" : "PICTURE FAILED")
        }
        ShelfStore.shared.clearRecent()
    }
}
