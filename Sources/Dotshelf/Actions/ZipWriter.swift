import Foundation
import zlib

/// Writes zip archives with what macOS has: zlib for the squeezing, and the format by hand.
///
/// Written here rather than handed to `ditto` or `zip` because a shelf's items come from anywhere: each must
/// sit at the top of the archive under its own name, which those tools only do for things in one folder. It
/// also keeps the archive clean: no `__MACOSX` folder, no `.DS_Store`, names marked as UTF-8 so they read
/// right on other systems. Folders keep their structure, links stay links, and files keep their dates and
/// whether they can be run. Archives and files past 4 GB use the zip64 form.
enum ZipWriter {
    /// Files of this size or more are written in the zip64 form. A little under the 4 GB the plain form can
    /// say, because a file that will not squeeze comes out a few bytes bigger than it went in.
    static let largeFile: UInt64 = 0xFFF0_0000

    private static let chunk = 1 << 20

    private enum Kind { case file, folder, link }

    private struct Entry {
        var source: URL
        var name: String
        var kind: Kind
        var mode: UInt16
        var modified: Date
        var size: UInt64
    }

    /// What the directory at the end of the archive says about one entry.
    private struct Record {
        var name: Data
        var method: UInt16 = 0
        var time: UInt16
        var date: UInt16
        var stamp: UInt32
        var crc: UInt32 = 0
        var packed: UInt64 = 0
        var size: UInt64 = 0
        var offset: UInt64
        var attributes: UInt32
        var large = false
    }

    /// Writes the archive. Each source goes in under the name given with it; a folder brings everything in it.
    /// `progress` hears how far along the writing is, in whole percent of the bytes to read, each number once.
    static func write(_ sources: [(url: URL, name: String)], to archive: URL, forceZip64: Bool = false, progress: ((Int) -> Void)? = nil) throws {
        var entries: [Entry] = []
        for source in sources { try collect(source.url, as: source.name, into: &entries) }
        let total = max(entries.reduce(UInt64(0)) { $0 + $1.size }, 1)
        var read: UInt64 = 0
        var percent = -1
        let advance: (Int) -> Void = { bytes in
            read += UInt64(bytes)
            let now = Int(min(read * 100 / total, 100))
            guard now != percent else { return }
            percent = now
            progress?(now)
        }
        guard FileManager.default.createFile(atPath: archive.path, contents: nil) else { throw ActionError.unwritable(archive.path) }
        let out = try FileHandle(forWritingTo: archive)
        defer { try? out.close() }
        var position: UInt64 = 0
        var records: [Record] = []
        for entry in entries {
            try autoreleasepool {
                records.append(try add(entry, to: out, at: &position, forceZip64: forceZip64, advance: advance))
            }
        }
        try finish(records, to: out, at: position, forceZip64: forceZip64)
    }

    // MARK: Finding what goes in

    private static func collect(_ url: URL, as name: String, into entries: inout [Entry]) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        // The file's own permissions, not those of what a link points at.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
        let modified = values.contentModificationDate ?? Date()
        let name = name.precomposedStringWithCanonicalMapping
        if values.isSymbolicLink == true {
            entries.append(Entry(source: url, name: name, kind: .link, mode: mode, modified: modified, size: 0))
        } else if values.isDirectory == true {
            entries.append(Entry(source: url, name: name + "/", kind: .folder, mode: mode, modified: modified, size: 0))
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
                .filter { $0.lastPathComponent != ".DS_Store" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for child in children { try collect(child, as: name + "/" + child.lastPathComponent, into: &entries) }
        } else if values.isRegularFile == true {
            entries.append(Entry(source: url, name: name, kind: .file, mode: mode, modified: modified, size: UInt64(values.fileSize ?? 0)))
        }
        // Sockets, pipes and devices have nothing to archive.
    }

    // MARK: One entry

    private static func add(_ entry: Entry, to out: FileHandle, at position: inout UInt64, forceZip64: Bool, advance: (Int) -> Void) throws -> Record {
        let (time, date) = dosTime(entry.modified)
        let type: UInt32
        switch entry.kind {
        case .file: type = 0o100000
        case .folder: type = 0o040000
        case .link: type = 0o120000
        }
        var record = Record(name: Data(entry.name.utf8), time: time, date: date, stamp: UInt32(clamping: Int64(entry.modified.timeIntervalSince1970)), offset: position,
                            attributes: ((type | UInt32(entry.mode & 0o7777)) << 16) | (entry.kind == .folder ? 0x10 : 0))
        guard record.name.count <= 0xFFFF else { throw ActionError.unwritable(entry.name) }

        switch entry.kind {
        case .folder:
            try put(header(record), to: out, at: &position)
        case .link:
            let target = Data(try FileManager.default.destinationOfSymbolicLink(atPath: entry.source.path).utf8)
            record.crc = crc(of: target, from: 0)
            record.size = UInt64(target.count)
            record.packed = record.size
            try put(header(record), to: out, at: &position)
            try put(target, to: out, at: &position)
        case .file:
            record.large = forceZip64 || entry.size >= largeFile
            let input = try FileHandle(forReadingFrom: entry.source)
            defer { try? input.close() }
            var first = try input.read(upToCount: chunk) ?? Data()
            // Pictures, films and archives are squeezed already: those are stored as they are, which is much
            // quicker and no bigger.
            let squeeze = !first.isEmpty && worthSqueezing(first)
            record.method = squeeze ? 8 : 0
            let start = position
            try put(header(record), to: out, at: &position)
            let deflater = squeeze ? try Deflater() : nil
            var running: uLong = 0
            while !first.isEmpty {
                try autoreleasepool {
                    running = first.withUnsafeBytes { crc32(running, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
                    record.size += UInt64(first.count)
                    advance(first.count)
                    let next = try input.read(upToCount: chunk) ?? Data()
                    if let deflater {
                        try deflater.push(first, last: next.isEmpty) { piece in
                            record.packed += UInt64(piece.count)
                            try put(piece, to: out, at: &position)
                        }
                    } else {
                        record.packed += UInt64(first.count)
                        try put(first, to: out, at: &position)
                    }
                    first = next
                }
            }
            record.crc = UInt32(running)
            // A file that grew past 4 GB while it was read cannot be described by the header already written.
            guard record.large || (record.size < 0xFFFF_FFFF && record.packed < 0xFFFF_FFFF) else { throw ActionError.unreadable(entry.source.path) }
            // The header went out before the sizes were known: go back and fill them in.
            var sums = Bytes()
            sums.u32(record.crc)
            sums.u32(record.large ? 0xFFFF_FFFF : UInt32(record.packed))
            sums.u32(record.large ? 0xFFFF_FFFF : UInt32(record.size))
            try out.seek(toOffset: start + 14)
            try out.write(contentsOf: sums.data)
            if record.large {
                var sizes = Bytes()
                sizes.u64(record.size)
                sizes.u64(record.packed)
                try out.seek(toOffset: start + 30 + UInt64(record.name.count) + 4)
                try out.write(contentsOf: sizes.data)
            }
            try out.seek(toOffset: position)
        }
        return record
    }

    /// True when a taste of the file gets smaller under zlib.
    private static func worthSqueezing(_ first: Data) -> Bool {
        guard first.count >= 4096 else { return true }
        // The end of the first chunk: past the headers and small pictures files often begin with.
        let sample = [UInt8](first.suffix(128 << 10))
        var length = compressBound(uLong(sample.count))
        var packed = [UInt8](repeating: 0, count: Int(length))
        guard compress2(&packed, &length, sample, uLong(sample.count), 1) == Z_OK else { return true }
        return Double(length) < Double(sample.count) * 0.96
    }

    private static func crc(of data: Data, from start: uLong) -> UInt32 {
        UInt32(data.withUnsafeBytes { crc32(start, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) })
    }

    private static func put(_ data: Data, to out: FileHandle, at position: inout UInt64) throws {
        try out.write(contentsOf: data)
        position += UInt64(data.count)
    }

    // MARK: The format

    /// What every header carries besides its fixed part: the sizes in 64 bits for a large file, and the date
    /// to the second, which the old two-second date cannot say.
    private static func extras(_ record: Record, directory: Bool, forceZip64: Bool) -> Data {
        var extra = Bytes()
        let farOffset = directory && (forceZip64 || record.offset >= 0xFFFF_FFFF)
        if record.large || farOffset {
            extra.u16(0x0001)
            extra.u16(UInt16((record.large ? 16 : 0) + (farOffset ? 8 : 0)))
            if record.large {
                extra.u64(record.size)
                extra.u64(record.packed)
            }
            if farOffset { extra.u64(record.offset) }
        }
        extra.u16(0x5455)
        extra.u16(5)
        extra.u8(1)
        extra.u32(record.stamp)
        return extra.data
    }

    private static func header(_ record: Record) -> Data {
        let extra = extras(record, directory: false, forceZip64: false)
        var bytes = Bytes()
        bytes.u32(0x0403_4B50)
        bytes.u16(record.large ? 45 : 20)
        bytes.u16(0x0800) // names are UTF-8
        bytes.u16(record.method)
        bytes.u16(record.time)
        bytes.u16(record.date)
        bytes.u32(record.crc)
        bytes.u32(record.large ? 0xFFFF_FFFF : UInt32(record.packed))
        bytes.u32(record.large ? 0xFFFF_FFFF : UInt32(record.size))
        bytes.u16(UInt16(record.name.count))
        bytes.u16(UInt16(extra.count))
        bytes.data.append(record.name)
        bytes.data.append(extra)
        return bytes.data
    }

    /// The directory of everything in the archive, and the few lines that say where it is.
    private static func finish(_ records: [Record], to out: FileHandle, at start: UInt64, forceZip64: Bool) throws {
        var position = start
        var large = forceZip64 || records.count >= 0xFFFF
        for record in records {
            let far = forceZip64 || record.offset >= 0xFFFF_FFFF
            if record.large || far { large = true }
            let extra = extras(record, directory: true, forceZip64: forceZip64)
            var bytes = Bytes()
            bytes.u32(0x0201_4B50)
            bytes.u16((3 << 8) | (record.large || far ? 45 : 30)) // made on Unix: the attributes are permissions
            bytes.u16(record.large || far ? 45 : 20)
            bytes.u16(0x0800)
            bytes.u16(record.method)
            bytes.u16(record.time)
            bytes.u16(record.date)
            bytes.u32(record.crc)
            bytes.u32(record.large ? 0xFFFF_FFFF : UInt32(record.packed))
            bytes.u32(record.large ? 0xFFFF_FFFF : UInt32(record.size))
            bytes.u16(UInt16(record.name.count))
            bytes.u16(UInt16(extra.count))
            bytes.u16(0)
            bytes.u16(0)
            bytes.u16(0)
            bytes.u32(record.attributes)
            bytes.u32(far ? 0xFFFF_FFFF : UInt32(record.offset))
            bytes.data.append(record.name)
            bytes.data.append(extra)
            try put(bytes.data, to: out, at: &position)
        }
        let length = position - start
        if length >= 0xFFFF_FFFF || start >= 0xFFFF_FFFF { large = true }
        var end = Bytes()
        if large {
            let here = position
            end.u32(0x0606_4B50)
            end.u64(44)
            end.u16((3 << 8) | 45)
            end.u16(45)
            end.u32(0)
            end.u32(0)
            end.u64(UInt64(records.count))
            end.u64(UInt64(records.count))
            end.u64(length)
            end.u64(start)
            end.u32(0x0706_4B50)
            end.u32(0)
            end.u64(here)
            end.u32(1)
        }
        end.u32(0x0605_4B50)
        end.u16(0)
        end.u16(0)
        end.u16(UInt16(min(records.count, 0xFFFF)))
        end.u16(UInt16(min(records.count, 0xFFFF)))
        end.u32(UInt32(min(length, 0xFFFF_FFFF)))
        end.u32(large && forceZip64 ? 0xFFFF_FFFF : UInt32(min(start, 0xFFFF_FFFF)))
        end.u16(0)
        try put(end.data, to: out, at: &position)
    }

    /// A date the way zip has always written it: local time, to two seconds, no year before 1980.
    private static func dosTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = parts.year, year >= 1980 else { return (0, (1 << 5) | 1) }
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(min(year - 1980, 127) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }

    /// Numbers written low byte first, as zip wants them.
    private struct Bytes {
        var data = Data()
        mutating func u8(_ value: UInt8) { data.append(value) }
        mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    }

    /// zlib squeezing a stream piece by piece, without the wrapper zlib usually adds: zip brings its own.
    private final class Deflater {
        // zlib keeps a pointer back to this, so it must stay where it is.
        private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        private let room = 256 << 10
        private let buffer: UnsafeMutablePointer<Bytef>

        init() throws {
            buffer = .allocate(capacity: room)
            stream.initialize(to: z_stream())
            guard deflateInit2_(stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                stream.deallocate()
                buffer.deallocate()
                throw ActionError.unwritable("zlib")
            }
        }

        deinit {
            deflateEnd(stream)
            stream.deallocate()
            buffer.deallocate()
        }

        func push(_ input: Data, last: Bool, _ emit: (Data) throws -> Void) throws {
            try input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                stream.pointee.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: Bytef.self).baseAddress)
                stream.pointee.avail_in = uInt(bytes.count)
                var code = Z_OK
                repeat {
                    stream.pointee.next_out = buffer
                    stream.pointee.avail_out = uInt(room)
                    code = deflate(stream, last ? Z_FINISH : Z_NO_FLUSH)
                    guard code != Z_STREAM_ERROR else { throw ActionError.unwritable("zlib") }
                    let made = room - Int(stream.pointee.avail_out)
                    if made > 0 { try emit(Data(bytes: buffer, count: made)) }
                } while stream.pointee.avail_out == 0 || (last && code != Z_STREAM_END)
            }
        }
    }
}
