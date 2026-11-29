import Foundation
import UniformTypeIdentifiers

/// What can go wrong in an action. The shelf only says FAILED; the cases are for checks and for reading logs.
enum ActionError: Error, Equatable {
    /// The file is not there, or is not what the action takes.
    case unreadable(String)
    case unwritable(String)
    /// A PDF that asks for a password.
    case locked(String)
    /// A folder cannot go inside itself.
    case intoItself
    case nothingToDo
}

/// The work of every action, as plain functions from files to files.
///
/// Nothing here knows about shelves, menus or the main thread, so all of it can be checked on its own. A
/// function never changes the files it is given, except `move`, `rename` and `trash`, whose names say so.
/// Results are written into the folder a caller hands in.
enum ActionEngine {
    // MARK: Names

    static func exists(_ url: URL) -> Bool {
        // A link that points nowhere is still something with that name.
        (try? url.checkResourceIsReachable()) == true || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// A name in two parts: "Photo" and "jpg". A folder's name is never split, so "v1.2" stays whole.
    static func split(_ name: String, isFolder: Bool = false) -> (stem: String, ext: String) {
        let ext = (name as NSString).pathExtension
        guard !isFolder, !ext.isEmpty, !ext.contains(" "), ext.count <= 12 else { return (name, "") }
        return ((name as NSString).deletingPathExtension, ext)
    }

    static func join(_ stem: String, _ ext: String) -> String {
        ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// A file name with nothing in it a file name may not have.
    static func clean(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(200))
    }

    /// Where a new thing called `name` can go in `folder` without writing over anything: the name itself, or
    /// "Name 2.ext", "Name 3.ext" and so on.
    static func freeURL(for name: String, in folder: URL, isFolder: Bool = false) -> URL {
        let first = folder.appendingPathComponent(name)
        guard exists(first) else { return first }
        let parts = split(name, isFolder: isFolder)
        var number = 2
        while true {
            let next = folder.appendingPathComponent(join("\(parts.stem) \(number)", parts.ext))
            if !exists(next) { return next }
            number += 1
        }
    }

    /// The names made different from each other, in order, the way `freeURL` would: for things from several
    /// folders that are to sit side by side.
    static func distinct(_ names: [(name: String, isFolder: Bool)]) -> [String] {
        var taken = Set<String>()
        return names.map { entry in
            var name = entry.name
            let parts = split(entry.name, isFolder: entry.isFolder)
            var number = 2
            while taken.contains(name.lowercased()) {
                name = join("\(parts.stem) \(number)", parts.ext)
                number += 1
            }
            taken.insert(name.lowercased())
            return name
        }
    }

    // MARK: Many at once

    /// How many pictures are worked on at once: four, fewer on a Mac with little memory. A 24 megapixel
    /// picture on its way to PNG holds about 180 MB while it is encoded.
    static let workers = max(1, min(4, Int(ProcessInfo.processInfo.physicalMemory >> 32)))

    /// Runs `body` for every index, a few at a time, and gives the results in order. Pictures are big once
    /// decoded: a few at a time is as fast as the disk and the encoders allow without holding them all at once.
    static func parallel<T>(_ count: Int, limit: Int = workers, _ body: (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        var results = [T?](repeating: nil, count: count)
        let turn = Counter()
        results.withUnsafeMutableBufferPointer { slots in
            DispatchQueue.concurrentPerform(iterations: min(max(limit, 1), count)) { _ in
                while true {
                    let index = turn.next() - 1
                    guard index < count else { return }
                    // Each place is written by the one worker that drew its number.
                    slots[index] = autoreleasepool { body(index) }
                }
            }
        }
        return results.map { $0! }
    }

    // MARK: Copying and moving

    /// Copies a file or folder into `folder` under its own name, or the next free one.
    static func copy(_ source: URL, to folder: URL) throws -> URL {
        try place(source, in: folder) { try FileManager.default.copyItem(at: source, to: $0) }
    }

    /// Moves a file or folder into `folder` under its own name, or the next free one. One that is there
    /// already stays as it is.
    static func move(_ source: URL, to folder: URL) throws -> URL {
        if source.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path, exists(source) { return source }
        return try place(source, in: folder) { try FileManager.default.moveItem(at: source, to: $0) }
    }

    private static func place(_ source: URL, in folder: URL, _ put: (URL) throws -> Void) throws -> URL {
        guard exists(source) else { throw ActionError.unreadable(source.path) }
        guard isFolder(folder) else { throw ActionError.unwritable(folder.path) }
        let inner = folder.resolvingSymlinksInPath().path, outer = source.resolvingSymlinksInPath().path
        if inner == outer || inner.hasPrefix(outer + "/") { throw ActionError.intoItself }
        let folderLike = isFolder(source)
        // The name is looked for and then taken, and something else may take it in between: FileManager
        // refuses to write over what is there, so the next name is tried.
        for _ in 0..<12 {
            let target = freeURL(for: source.lastPathComponent, in: folder, isFolder: folderLike)
            do {
                try put(target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw ActionError.unwritable(folder.path)
    }

    /// Moves a file or folder to the Trash. Returns where it went, when macOS says.
    @discardableResult
    static func trash(_ source: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &result)
        return result as URL?
    }

    // MARK: Renaming many

    /// The names `rename` would give: "Base 1.ext", "Base 2.ext" in order, each file keeping its folder and
    /// its extension. A number whose name is taken by something else is passed over.
    static func renamePlan(_ sources: [URL], base: String) -> [URL] {
        let base = clean(base)
        let own = Set(sources.map(key))
        var planned = Set<String>()
        var number = 0
        return sources.map { source in
            let folder = source.deletingLastPathComponent()
            let ext = split(source.lastPathComponent, isFolder: isFolder(source)).ext
            while true {
                number += 1
                let target = folder.appendingPathComponent(join("\(base) \(number)", ext))
                let taken = planned.contains(key(target)) || (exists(target) && !own.contains(key(target)))
                if !taken {
                    planned.insert(key(target))
                    return target
                }
            }
        }
    }

    /// Renames the files to `base` and a number, in order. All of them or none: if one cannot be renamed, the
    /// ones already done get their old names back.
    static func rename(_ sources: [URL], base: String) throws -> [URL] {
        guard !clean(base).isEmpty, !sources.isEmpty else { throw ActionError.nothingToDo }
        for source in sources where !exists(source) { throw ActionError.unreadable(source.path) }
        guard Set(sources.map(key)).count == sources.count else { throw ActionError.nothingToDo }
        let targets = renamePlan(sources, base: base)
        var steps: [(from: URL, to: URL)] = []
        // When a new name is one of the old names (two files trading places, or a change of capitals only),
        // everything steps aside to a name nothing has first.
        let crossing = !Set(targets.map(key)).isDisjoint(with: Set(sources.map(key)))
        if crossing {
            let aside = sources.map { source in
                source.deletingLastPathComponent().appendingPathComponent(join(".renaming-\(UUID().uuidString)", split(source.lastPathComponent, isFolder: isFolder(source)).ext))
            }
            steps = Swift.zip(sources, aside).map { (from: $0, to: $1) } + Swift.zip(aside, targets).map { (from: $0, to: $1) }
        } else {
            steps = Swift.zip(sources, targets).map { (from: $0, to: $1) }
        }
        var done: [(from: URL, to: URL)] = []
        do {
            for step in steps where step.from.path != step.to.path {
                try FileManager.default.moveItem(at: step.from, to: step.to)
                done.append(step)
            }
        } catch {
            for step in done.reversed() { try? FileManager.default.moveItem(at: step.to, to: step.from) }
            throw error
        }
        return targets
    }

    /// Two paths that are the same file on a disk that takes "A" and "a" for one name.
    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The start that names share, for the name a batch is offered: "Holiday" for "Holiday 01", "Holiday 02".
    static func commonBase(_ names: [String]) -> String {
        let stems = names.map { split($0).stem }
        guard var prefix = stems.first else { return "" }
        for stem in stems.dropFirst() { prefix = String(prefix.commonPrefix(with: stem)) }
        let ragged = CharacterSet.decimalDigits.union(.whitespaces).union(CharacterSet(charactersIn: "-_.,(#"))
        while let last = prefix.unicodeScalars.last, ragged.contains(last) { prefix = String(prefix.unicodeScalars.dropLast()) }
        return prefix.count >= 2 ? prefix : (stems.first ?? "")
    }

    // MARK: Compressing

    /// A zip of the files and folders, each at the top of the archive under its own name. One thing gives
    /// "Name.zip", several "Archive.zip".
    static func zip(_ sources: [URL], into folder: URL, forceZip64: Bool = false, progress: ((Int) -> Void)? = nil) throws -> URL {
        guard !sources.isEmpty else { throw ActionError.nothingToDo }
        for source in sources where !exists(source) { throw ActionError.unreadable(source.path) }
        let name: String
        if sources.count == 1 {
            name = split(sources[0].lastPathComponent, isFolder: isFolder(sources[0])).stem + ".zip"
        } else {
            name = "Archive.zip"
        }
        let archive = folder.appendingPathComponent(name)
        let names = distinct(sources.map { ($0.lastPathComponent, isFolder($0)) })
        do {
            try ZipWriter.write(Array(Swift.zip(sources, names)).map { (url: $0, name: $1) }, to: archive, forceZip64: forceZip64, progress: progress)
        } catch {
            // Half an archive is worse than none.
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
        return archive
    }
}

/// Hands out numbers one at a time to several threads: whose turn it is, or how many are done.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
