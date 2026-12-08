import AppKit
import UniformTypeIdentifiers

/// One thing on a shelf: a file or folder (kept as a reference, never a copy), a piece of text, or a link.
struct ShelfItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case file, text, link }

    var id = UUID()
    var kind: Kind
    /// A file's path. The bookmark finds the file again if it was moved or renamed meanwhile.
    var path: String?
    var bookmark: Data?
    /// The words of a text item, or the address of a link.
    var text: String?
    /// A link's title, when the source gave one.
    var title: String?
    /// True for a file the app itself is holding (a picture dragged out of a browser, the result of an action):
    /// it lives in the holding folder and goes when nothing refers to it any more.
    var owned = false
    var added = Date()

    private static let identityKeys: Set<URLResourceKey> = [.fileIdentifierKey, .volumeUUIDStringKey, .volumeSupportsPersistentIDsKey]

    /// Upgrades a saved bookmark only while its original can still be identified.
    mutating func upgradeBookmark() -> Bool {
        guard let bookmark,
              let saved = NSURL.resourceValues(forKeys: Array(Self.identityKeys), fromBookmarkData: bookmark),
              saved[.volumeSupportsPersistentIDsKey] as? Bool == true, saved[.fileIdentifierKey] == nil,
              let url = fileURL, let updated = Self.file(url).bookmark,
              (NSURL.resourceValues(forKeys: [.fileIdentifierKey], fromBookmarkData: updated)?[.fileIdentifierKey] as? NSNumber) != nil else { return false }
        self.bookmark = updated
        path = url.standardizedFileURL.path
        return true
    }

    static func file(_ url: URL, owned: Bool = false) -> ShelfItem {
        // The Finder sometimes hands over a reference to a file instead of its path.
        let url = ((url as NSURL).filePathURL ?? url).standardizedFileURL
        let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: identityKeys, relativeTo: nil)
        return ShelfItem(kind: .file, path: url.path, bookmark: bookmark, owned: owned)
    }

    static func text(_ text: String) -> ShelfItem {
        ShelfItem(kind: .text, text: text)
    }

    static func link(_ url: URL, title: String?) -> ShelfItem {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShelfItem(kind: .link, text: url.absoluteString, title: title?.isEmpty == false ? title : nil)
    }

    /// The file, where it is now. Nil for text and links, and for a file that is gone.
    var fileURL: URL? {
        guard kind == .file, let path else { return nil }
        guard let bookmark else {
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        var stale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: found.path) else { return nil }
        let saved = NSURL.resourceValues(forKeys: Array(Self.identityKeys), fromBookmarkData: bookmark)
        guard saved?[.volumeSupportsPersistentIDsKey] as? Bool == true,
              let number = (saved?[.fileIdentifierKey] as? NSNumber)?.uint64Value,
              let volume = saved?[.volumeUUIDStringKey] as? String else {
            // A stale bookmark without a persistent file ID can resolve to a replacement anywhere.
            return stale ? nil : found.standardizedFileURL
        }
        let current = try? found.resourceValues(forKeys: Self.identityKeys)
        guard current?.volumeUUIDString == volume else { return nil }
        if current?.fileIdentifier == number { return found.standardizedFileURL }

        // Foundation can resolve to a different file at the old path. Ask this volume for the original by ID.
        var filesystem = statfs()
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard statfs(found.path, &filesystem) == 0,
              fsgetpath(&buffer, buffer.count, &filesystem.f_fsid, number) > 0 else { return nil }
        let original = URL(fileURLWithPath: FileManager.default.string(withFileSystemRepresentation: buffer, length: strlen(buffer)))
        let originalValues = try? original.resourceValues(forKeys: Self.identityKeys)
        guard originalValues?.fileIdentifier == number, originalValues?.volumeUUIDString == volume else { return nil }
        return original.standardizedFileURL
    }

    var linkURL: URL? {
        kind == .link ? text.flatMap(URL.init(string:)) : nil
    }

    var isMissing: Bool { kind == .file && fileURL == nil }

    var name: String {
        switch kind {
        case .file:
            return (fileURL ?? path.map { URL(fileURLWithPath: $0) })?.lastPathComponent ?? "Missing file"
        case .text:
            let line = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "Text" : trimmed
        case .link:
            return title ?? linkURL?.host ?? text ?? "Link"
        }
    }

    var type: UTType? {
        guard let url = fileURL else { return nil }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
    }

    var isFolder: Bool {
        guard let url = fileURL else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false
    }

    var isImage: Bool { type?.conforms(to: .image) == true }
    var isPDF: Bool { type?.conforms(to: .pdf) == true }

    /// What kind of thing this is, in a word or two, for the line under a single item.
    var kindWords: String {
        switch kind {
        case .text: return "Text"
        case .link: return linkURL?.host ?? "Link"
        case .file:
            guard let url = fileURL else { return "Missing" }
            if isFolder { return "Folder" }
            if let described = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription { return described }
            return url.pathExtension.uppercased()
        }
    }

    /// The size on disk: a file's own, a folder's whole contents (counted up to a limit so a huge folder
    /// cannot hold the shelf up), the bytes of a text.
    func byteCount(limit: Int = 20_000) -> Int64 {
        switch kind {
        case .text, .link:
            return Int64((text ?? "").utf8.count)
        case .file:
            guard let url = fileURL else { return 0 }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey, .isDirectoryKey]
            guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
            if values.isDirectory != true { return Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0) }
            var total: Int64 = 0
            var seen = 0
            let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: nil)
            while let next = walker?.nextObject() as? URL {
                seen += 1
                if seen > limit { break }
                if let size = (try? next.resourceValues(forKeys: keys))?.fileSize { total += Int64(size) }
            }
            return total
        }
    }

    /// Two items are the same thing when they point at the same file, hold the same words or the same link.
    func sameThing(as other: ShelfItem) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .file:
            if let fileURL { return fileURL.path == other.fileURL?.path }
            return other.fileURL == nil && path == other.path && bookmark == other.bookmark
        case .text, .link: return text == other.text
        }
    }
}

/// A shelf: some items, and where it sits.
struct Shelf: Identifiable, Codable, Equatable {
    enum Place: String, Codable { case floating, notch }

    var id = UUID()
    var items: [ShelfItem] = []
    var place: Place = .floating
    /// A pinned shelf keeps its items when they are dragged out and stays when it is empty.
    var pinned = false
    /// True while the items are laid out side by side instead of in a pile.
    var expanded = false
    /// The top left corner on screen, in AppKit's coordinates (the y is the window's top edge).
    var x: Double?
    var y: Double?
    var created = Date()
    var closed: Date?

    var isEmpty: Bool { items.isEmpty }

    var fileURLs: [URL] { items.compactMap(\.fileURL) }
}
