import Foundation
import Testing
@testable import FF7Mods

@Suite struct RangeReadingTests {
    /// A reader over bytes in memory that counts what it is asked for.
    final class Counting: @unchecked Sendable {
        let bytes: [UInt8]
        private(set) var asked = 0
        private(set) var calls = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            asked += count; calls += 1
            guard offset + UInt64(count) <= UInt64(bytes.count) else { throw ZipDirectory.Failure.damaged("past the end") }
            return Array(bytes[Int(offset)..<Int(offset) + count])
        }
    }

    func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }

    /// A stored zip written by hand.
    func zip(_ files: [(String, [UInt8])]) -> [UInt8] {
        var body: [UInt8] = [], directory: [UInt8] = []
        for (name, data) in files {
            let offset = body.count
            let nameBytes = Array(name.utf8)
            body += le(0x0403_4B50, 4) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + le(UInt64(data.count), 4) + le(UInt64(data.count), 4) + le(UInt64(nameBytes.count), 2) + le(0, 2) + nameBytes + data
            directory += le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4) + le(UInt64(data.count), 4) + le(UInt64(data.count), 4)
                + le(UInt64(nameBytes.count), 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(UInt64(offset), 4) + nameBytes
        }
        let end = le(0x0605_4B50, 4) + le(0, 2) + le(0, 2) + le(UInt64(files.count), 2) + le(UInt64(files.count), 2) + le(UInt64(directory.count), 4) + le(UInt64(body.count), 4) + le(0, 2)
        return body + directory + end
    }

    @Test func readsAZipsDirectoryAndOneEntryWithoutTheRest() throws {
        let junk = [UInt8](repeating: 7, count: 2_000_000)
        let bytes = zip([("big.bin", junk), ("Folder/mod.xml", Array("<ModInfo><Name>X</Name></ModInfo>".utf8)), ("data/a.dll", [1, 2, 3])])
        let source = Counting(bytes)
        let directory = try ZipDirectory(size: UInt64(bytes.count), read: source.read)
        #expect(directory.entries.map(\.name) == ["big.bin", "Folder/mod.xml", "data/a.dll"])
        let entry = try #require(directory.modXML)
        let xml = try directory.data(of: entry, limit: 1 << 20, read: source.read)
        #expect(String(decoding: xml, as: UTF8.self).contains("<Name>X</Name>"))
        #expect(source.asked < 70_000, "asked for \(source.asked) of \(bytes.count) bytes")
        #expect(WindowsCode.evidence(info: ModInfo.parse(xml), fileNames: directory.entries.map(\.name)) == ["data/a.dll"])
    }

    @Test func refusesWhatItCannotRead() throws {
        let good = zip([("a", [1])])
        #expect(throws: ZipDirectory.Failure.notAZip) { try ZipDirectory(size: 10, read: { _, _ in [UInt8](repeating: 0, count: 10) }) }
        #expect(throws: ZipDirectory.Failure.notAZip) { try ZipDirectory(size: UInt64(good.count), read: { o, c in Array([UInt8](repeating: 0, count: good.count)[Int(o)..<Int(o) + c]) }) }
        var cut = good
        cut.removeLast(30)
        #expect(throws: (any Error).self) { try ZipDirectory(size: UInt64(cut.count), read: Counting(cut).read) }
        // a directory pointing past the end
        var bad = good
        let at = bad.count - 6
        bad.replaceSubrange(at..<(at + 4), with: le(0xFFFFFF, 4))
        #expect(throws: (any Error).self) { try ZipDirectory(size: UInt64(bad.count), read: Counting(bad).read) }
    }

    @Test func anIroIsReadThroughAReaderToo() throws {
        let bytes = [UInt8](TestIro.build([TestIro.plain("mod.xml", "<ModInfo><LoadLibrary>x.dll</LoadLibrary></ModInfo>"), TestIro.plain("big.bin", bytes: [UInt8](repeating: 0, count: 1_500_000))]))
        let source = Counting(bytes)
        let archive = try IroArchive(size: UInt64(bytes.count), read: { o, c throws(IroError) in do { return try source.read(o, c) } catch { throw IroError.unreadable } })
        #expect(archive.entries.map(\.key) == ["mod.xml", "big.bin"])
        let info = ModInfo.parse(try archive.data(named: "mod.xml", limit: 1 << 20))
        #expect(info?.windowsCode == ["LoadLibrary: x.dll"])
        #expect(source.asked < 70_000, "asked for \(source.asked)")
    }

    @Test func evidenceIsOnlyWhatWasFound() {
        #expect(WindowsCode.evidence(info: nil, fileNames: ["data/a.txt", "readme.dll.txt"]).isEmpty)
        #expect(WindowsCode.evidence(info: nil, fileNames: ["x\\y.dll"]) == ["x/y.dll"])
    }
}
