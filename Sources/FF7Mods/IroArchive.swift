import Foundation

/// Why an .iro couldn't be read.
public enum IroError: Error, Equatable, Sendable {
    /// Not an .iro: the signature is wrong or the file is too short.
    case notAnIro
    case unsupportedVersion(UInt32)
    /// An entry the game can't read (obfuscated), so the game refuses the whole archive.
    case unsupported(String)
    case damaged(String)
    case unreadable
    /// The entry is bigger than the limit asked for.
    case tooLarge
    case missing(String)
}

/// One file inside an .iro.
public struct IroEntry: Sendable, Hashable {
    /// As stored (backslashes, any case).
    public let name: String
    /// Lower case with "/" separators: how mods and the game look files up.
    public let key: String
    public let flags: UInt32
    public let offset: UInt64
    public let storedLength: UInt32

    public var compression: UInt32 { flags & 0xF }
}

/// A 7th Heaven .iro archive (versions 0x10000 to 0x10002), read in place: the directory once, then one entry at a
/// time with `pread`. The file is never loaded whole (some are 4 GB), and nothing is read past what the directory says.
///
/// Header: "IROS", version, flags, directory offset (4 bytes each). Directory: a count (-1 says the real directory is
/// at the 8-byte offset after it), then per entry: record length (2), name length in bytes (2), the name in UTF-16LE,
/// flags (4), offset (4, or 8 from version 0x10001), stored length (4).
public final class IroArchive: @unchecked Sendable {
    public let url: URL
    public let version: UInt32
    public let fileSize: UInt64
    public let entries: [IroEntry]
    private let descriptor: Int32
    private let lookup: [String: Int]

    /// The most directory bytes read, and entries accepted.
    static let directoryLimit = 64 << 20
    static let entryLimit = 1_000_000

    public static let signature: UInt32 = 0x534F_5249
    public static let versions: ClosedRange<UInt32> = 0x10000...0x10002

    /// Reads bytes at an offset: `count` of them, or a thrown error. A source that isn't a local file (a ranged download) gives its own.
    public typealias Reader = @Sendable (_ offset: UInt64, _ count: Int) throws(IroError) -> [UInt8]

    private let reader: Reader

    public init(url: URL) throws(IroError) {
        self.url = url
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw .unreadable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { close(fd); throw .unreadable }
        let size = UInt64(info.st_size)
        descriptor = fd
        fileSize = size
        let reader: Reader = { offset, count throws(IroError) in try Self.read(fd, at: offset, count: count, fileSize: size) }
        self.reader = reader
        do {
            let parsed = try Self.parse(size: size, read: reader)
            version = parsed.version
            entries = parsed.entries
            lookup = parsed.lookup
        } catch {
            close(fd)
            throw error
        }
    }

    /// An .iro that is somewhere else (read by ranges): its total size and a way to read bytes. Only the directory and the entries asked for are read.
    public init(size: UInt64, read: @escaping Reader) throws(IroError) {
        url = URL(filePath: "/")
        descriptor = -1
        fileSize = size
        reader = read
        let parsed = try Self.parse(size: size, read: read)
        version = parsed.version
        entries = parsed.entries
        lookup = parsed.lookup
    }

    private static func parse(size: UInt64, read: Reader) throws(IroError) -> (version: UInt32, entries: [IroEntry], lookup: [String: Int]) {
        let header = try Self.check(read, at: 0, count: 16, fileSize: size)
        guard Self.u32(header, 0) == Self.signature else { throw IroError.notAnIro }
        let version = Self.u32(header, 4)
        guard Self.versions.contains(version) else { throw IroError.unsupportedVersion(version) }
        var position = UInt64(Self.u32(header, 12))
        var count: Int32 = 0
        for hop in 0...8 {
            guard hop < 8 else { throw IroError.damaged("directory links") }
            let head = try Self.check(read, at: position, count: 4, fileSize: size)
            count = Int32(bitPattern: Self.u32(head, 0))
            if count != -1 { break }
            let next = try Self.check(read, at: position + 4, count: 8, fileSize: size)
            position = Self.u64(next, 0)
        }
        guard count >= 0, Int(count) <= Self.entryLimit else { throw IroError.damaged("entry count") }
        position += 4
        guard position <= size else { throw IroError.damaged("directory offset") }
        // Every record is at least 16 bytes: a count that can't fit is damaged.
        let available = size - position
        guard UInt64(count) * 16 <= available else { throw IroError.damaged("entry count") }
        // The directory is read as far as its records go, in pieces: a ranged source pays only for what is used.
        let limit = Int(min(available, UInt64(Self.directoryLimit)))
        var directory: [UInt8] = []
        func need(_ end: Int) throws(IroError) {
            while directory.count < end {
                guard directory.count < limit else { throw IroError.damaged("truncated directory") }
                let piece = min(limit - directory.count, max(directoryPiece, end - directory.count))
                directory += try Self.check(read, at: position + UInt64(directory.count), count: piece, fileSize: size)
            }
        }
        var list: [IroEntry] = []
        list.reserveCapacity(Int(count))
        var at = 0
        let wide = version >= 0x10001
        for _ in 0..<Int(count) {
            try need(at + 4)
            let record = Int(Self.u16(directory, at)), nameBytes = Int(Self.u16(directory, at + 2))
            let fixed = 4 + (wide ? 16 : 12)
            guard nameBytes % 2 == 0, record >= nameBytes + fixed else { throw IroError.damaged("directory entry") }
            try need(at + record)
            let units = (0..<nameBytes / 2).map { UInt16(directory[at + 4 + $0 * 2]) | UInt16(directory[at + 5 + $0 * 2]) << 8 }
            let name = String(decoding: units, as: UTF16.self)
            var q = at + 4 + nameBytes
            let flags = Self.u32(directory, q)
            q += 4
            let offset: UInt64
            if wide { offset = Self.u64(directory, q); q += 8 } else { offset = UInt64(Self.u32(directory, q)); q += 4 }
            let length = Self.u32(directory, q)
            if flags & 0xFF_0000 != 0 { throw IroError.unsupported(name) }
            list.append(IroEntry(name: name, key: Self.key(name), flags: flags, offset: offset, storedLength: length))
            at += record
        }
        var table: [String: Int] = [:]
        for (index, entry) in list.enumerated() { table[entry.key] = index }
        return (version, list, table)
    }

    static let directoryPiece = 64 << 10

    private static func check(_ read: Reader, at offset: UInt64, count: Int, fileSize: UInt64) throws(IroError) -> [UInt8] {
        guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { throw .damaged("read past the end") }
        let bytes = try read(offset, count)
        guard bytes.count == count else { throw .damaged("file ended early") }
        return bytes
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    /// The lookup key of a name: lower case, "/" separators, no leading slash.
    public static func key(_ name: String) -> String {
        var key = name.lowercased().replacingOccurrences(of: "\\", with: "/")
        while key.hasPrefix("/") { key.removeFirst() }
        return key
    }

    public func entry(named name: String) -> IroEntry? {
        lookup[Self.key(name)].map { entries[$0] }
    }

    /// An entry's bytes, decoded. `limit` bounds what is read and what is returned.
    public func data(of entry: IroEntry, limit: Int) throws(IroError) -> Data {
        let stored = Int(entry.storedLength)
        guard entry.offset <= fileSize, UInt64(stored) <= fileSize - entry.offset else { throw .damaged("entry \(entry.name) is outside the file") }
        // Stored data is the result; compressed data of an honest entry is about as big as its result at most.
        if stored > (entry.compression == 0 ? limit : limit &* 2 &+ 65_536) { throw .tooLarge }
        let bytes = try Self.check(reader, at: entry.offset, count: stored, fileSize: fileSize)
        switch entry.compression {
        case 0:
            return Data(bytes)
        case 1:
            do { return Data(try LZS.decode(bytes, limit: limit)) } catch { throw .tooLarge }
        case 2:
            guard bytes.count >= 8 else { throw .damaged("LZMA entry \(entry.name)") }
            let size = Int(Int32(bitPattern: Self.u32(bytes, 0)))
            let propertiesLength = Int(Int32(bitPattern: Self.u32(bytes, 4)))
            guard size >= 0, propertiesLength >= 5, 8 + propertiesLength <= bytes.count else { throw .damaged("LZMA entry \(entry.name)") }
            let properties = Array(bytes[8..<8 + 5])
            do {
                return Data(try LZMA.decode(bytes[(8 + propertiesLength)...], properties: properties, size: size, limit: limit))
            } catch LZMA.Failure.tooLarge {
                throw .tooLarge
            } catch {
                throw .damaged("LZMA entry \(entry.name)")
            }
        default:
            throw .unsupported(entry.name)
        }
    }

    public func data(named name: String, limit: Int) throws(IroError) -> Data {
        guard let entry = entry(named: name) else { throw .missing(name) }
        return try data(of: entry, limit: limit)
    }

    // MARK: Bytes

    private static func read(_ fd: Int32, at offset: UInt64, count: Int, fileSize: UInt64) throws(IroError) -> [UInt8] {
        guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { throw .damaged("read past the end") }
        var buffer = [UInt8](repeating: 0, count: count)
        var done = 0
        while done < count {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, count - done, off_t(offset) + off_t(done)) }
            if n < 0 { if errno == EINTR { continue }; throw .unreadable }
            if n == 0 { throw .damaged("file ended early") }
            done += n
        }
        return buffer
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }
}
