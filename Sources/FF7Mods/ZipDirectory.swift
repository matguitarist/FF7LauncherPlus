import Compression
import Foundation

/// The directory of a .zip and single files out of it, read by ranges: the end of the file, the central directory, and one entry's own bytes.
/// Nothing here reads the whole archive. Zip64 and encrypted entries are not read.
public struct ZipDirectory: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case notAZip
        /// Zip64, a split archive, or an encrypted or unusual entry.
        case unsupported(String)
        case damaged(String)
        case tooLarge
        case unreadable
    }

    public struct Entry: Sendable, Equatable {
        public var name: String
        public var method: UInt16
        public var flags: UInt16
        public var compressedSize: UInt64
        public var size: UInt64
        public var localOffset: UInt64
    }

    public typealias Reader = @Sendable (_ offset: UInt64, _ count: Int) throws -> [UInt8]

    public let size: UInt64
    public let entries: [Entry]

    static let endLimit = 22 + 65_535
    static let directoryLimit = 8 << 20

    private static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(b[i]) | UInt64(b[i + 1]) << 8 | UInt64(b[i + 2]) << 16 | UInt64(b[i + 3]) << 24 }

    public init(size: UInt64, read: Reader) throws(Failure) {
        self.size = size
        guard size >= 22 else { throw .notAZip }
        let tailCount = Int(min(size, UInt64(Self.endLimit)))
        let tail: [UInt8]
        do { tail = try read(size - UInt64(tailCount), tailCount) } catch let failure as Failure { throw failure } catch { throw .unreadable }
        guard tail.count == tailCount else { throw .damaged("short read") }
        var found: Int?
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 5, tail[i + 3] == 6 { found = i; break }
            i -= 1
        }
        guard let end = found else { throw .notAZip }
        let disk = Self.u16(tail, end + 4), startDisk = Self.u16(tail, end + 6)
        let total = Self.u16(tail, end + 10)
        let directorySize = Self.u32(tail, end + 12), directoryOffset = Self.u32(tail, end + 16)
        if disk != 0 || startDisk != 0 { throw .unsupported("split archive") }
        if total == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF { throw .unsupported("zip64") }
        guard directorySize <= UInt64(Self.directoryLimit), directoryOffset + directorySize <= size else { throw .damaged("directory") }
        let directory: [UInt8]
        do { directory = try read(directoryOffset, Int(directorySize)) } catch let failure as Failure { throw failure } catch { throw .unreadable }
        guard directory.count == Int(directorySize) else { throw .damaged("short read") }
        var list: [Entry] = []
        var at = 0
        for _ in 0..<total {
            guard at + 46 <= directory.count, Self.u32(directory, at) == 0x0201_4B50 else { throw .damaged("directory entry") }
            let flags = UInt16(Self.u16(directory, at + 8)), method = UInt16(Self.u16(directory, at + 10))
            let compressed = Self.u32(directory, at + 20), plain = Self.u32(directory, at + 24)
            let nameLength = Self.u16(directory, at + 28), extra = Self.u16(directory, at + 30), comment = Self.u16(directory, at + 32)
            let offset = Self.u32(directory, at + 42)
            guard at + 46 + nameLength + extra + comment <= directory.count else { throw .damaged("directory entry") }
            let nameBytes = Array(directory[(at + 46)..<(at + 46 + nameLength)])
            let name = flags & 0x800 != 0 ? String(decoding: nameBytes, as: UTF8.self) : (String(bytes: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self))
            if compressed == 0xFFFF_FFFF || plain == 0xFFFF_FFFF || offset == 0xFFFF_FFFF { throw .unsupported("zip64") }
            list.append(Entry(name: name, method: method, flags: flags, compressedSize: compressed, size: plain, localOffset: offset))
            at += 46 + nameLength + extra + comment
        }
        entries = list
    }

    public func entry(named name: String) -> Entry? {
        let key = name.lowercased()
        return entries.first { $0.name.lowercased() == key }
    }

    /// The first entry named `mod.xml`, at the root or in a folder up to two levels down.
    public var modXML: Entry? {
        entries.first { entry in
            let parts = entry.name.lowercased().split(separator: "/")
            return parts.last == "mod.xml" && parts.count <= 3 && !parts.contains("__macosx")
        }
    }

    /// One entry's bytes, stored or deflated; `limit` bounds what is read and returned.
    public func data(of entry: Entry, limit: Int, read: Reader) throws(Failure) -> Data {
        if entry.flags & 1 != 0 { throw .unsupported("encrypted") }
        guard entry.size <= UInt64(limit), entry.compressedSize <= UInt64(limit) * 2 + 65_536 else { throw .tooLarge }
        let local: [UInt8]
        do { local = try read(entry.localOffset, 30) } catch let failure as Failure { throw failure } catch { throw .unreadable }
        guard local.count == 30, Self.u32(local, 0) == 0x0403_4B50 else { throw .damaged("local header") }
        let skip = UInt64(30 + Self.u16(local, 26) + Self.u16(local, 28))
        guard entry.localOffset + skip + entry.compressedSize <= size else { throw .damaged("entry outside the file") }
        let body: [UInt8]
        do { body = try read(entry.localOffset + skip, Int(entry.compressedSize)) } catch let failure as Failure { throw failure } catch { throw .unreadable }
        guard body.count == Int(entry.compressedSize) else { throw .damaged("short read") }
        switch entry.method {
        case 0:
            return Data(body)
        case 8:
            guard entry.size > 0 else { return Data() }
            var out = [UInt8](repeating: 0, count: Int(entry.size))
            let written = out.withUnsafeMutableBufferPointer { destination in
                body.withUnsafeBufferPointer { source in
                    compression_decode_buffer(destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == Int(entry.size) else { throw .damaged("deflate") }
            return Data(out)
        default:
            throw .unsupported("method \(entry.method)")
        }
    }
}
