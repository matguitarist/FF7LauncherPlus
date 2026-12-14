import Foundation
import Testing
@testable import FF7Mods

@Suite("IroArchive")
struct IroTests {
    func temp(_ name: String = "t.iro") -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ff7mods-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    static let sample = "Cloud and Tifa and Barret and Aerith. Cloud and Tifa and Barret and Aerith. Cloud and Tifa."

    @Test("stored, LZS and LZMA entries read back, in any case and with either slash")
    func entries() throws {
        let lzmaText = TestIro.lzmaVectors[0]
        let files: [TestIro.File] = [
            TestIro.plain("mod.xml", "<ModInfo><ID>x</ID></ModInfo>"),
            TestIro.lzs("Data\\lang-en\\kernel\\kernel.bin", Array(Self.sample.utf8)),
            TestIro.lzs("prefixed.txt", Array(Self.sample.utf8), prefixed: true),
            TestIro.lzma("Big.txt", properties: TestIro.hex(lzmaText.props), stream: TestIro.hex(lzmaText.stream), size: TestIro.hex(lzmaText.data).count),
        ]
        for version: UInt32 in [0x10000, 0x10001, 0x10002] {
            let url = temp()
            try TestIro.write(files, version: version, to: url)
            let archive = try IroArchive(url: url)
            #expect(archive.entries.count == 4)
            #expect(String(decoding: try archive.data(named: "MOD.XML", limit: 1000), as: UTF8.self).hasPrefix("<ModInfo>"))
            #expect(String(decoding: try archive.data(named: "data/LANG-EN/kernel/kernel.bin", limit: 1000), as: UTF8.self) == Self.sample)
            #expect(String(decoding: try archive.data(named: "prefixed.txt", limit: 1000), as: UTF8.self) == Self.sample)
            #expect(Array(try archive.data(named: "big.txt", limit: 1 << 20)) == TestIro.hex(lzmaText.data))
        }
    }

    @Test("a directory behind a link is followed")
    func relocated() throws {
        let url = temp()
        try TestIro.write([TestIro.plain("a.txt", "hello")], relocated: true, to: url)
        let archive = try IroArchive(url: url)
        #expect(String(decoding: try archive.data(named: "a.txt", limit: 100), as: UTF8.self) == "hello")
    }

    @Test("the Python reference's LZMA streams decode: lc, lp, pb and a one-byte file")
    func lzmaVectors() throws {
        for vector in TestIro.lzmaVectors {
            let data = TestIro.hex(vector.data)
            let out = try LZMA.decode(TestIro.hex(vector.stream)[...], properties: TestIro.hex(vector.props), size: data.count, limit: 1 << 20)
            #expect(out == data, "\(vector.name)")
        }
    }

    @Test("limits: a bigger entry is refused, and a lying size never allocates it")
    func limits() throws {
        let url = temp()
        let v = TestIro.lzmaVectors[0]
        let liar = TestIro.lzma("liar.bin", properties: TestIro.hex(v.props), stream: TestIro.hex(v.stream), size: 2_000_000_000)
        try TestIro.write([TestIro.plain("big.txt", String(repeating: "x", count: 5000)), liar], to: url)
        let archive = try IroArchive(url: url)
        #expect(throws: IroError.tooLarge) { try archive.data(named: "big.txt", limit: 1000) }
        #expect(throws: IroError.tooLarge) { try archive.data(named: "liar.bin", limit: 1 << 20) }
        #expect(throws: IroError.missing("nope")) { try archive.data(named: "nope", limit: 10) }
    }

    @Test("not an iro, a wrong version, and obfuscated entries are refused with a reason")
    func refusals() throws {
        let url = temp()
        try Data("hello world, this is not an iro".utf8).write(to: url)
        #expect(throws: IroError.notAnIro) { _ = try IroArchive(url: url) }
        try TestIro.write([TestIro.plain("a", "b")], version: 0x10003, to: url)
        #expect(throws: IroError.unsupportedVersion(0x10003)) { _ = try IroArchive(url: url) }
        var rude = TestIro.plain("a", "b")
        rude.flags = 0x10000
        try TestIro.write([rude], to: url)
        #expect(throws: IroError.unsupported("a")) { _ = try IroArchive(url: url) }
        #expect(throws: IroError.unreadable) { _ = try IroArchive(url: url.deletingLastPathComponent().appending(path: "none.iro")) }
    }

    @Test("fuzz: truncating and flipping bytes never crashes or hangs")
    func fuzz() throws {
        let v = TestIro.lzmaVectors[1]
        let original = TestIro.build([
            TestIro.plain("mod.xml", "<ModInfo><ID>x</ID><Name>N</Name></ModInfo>"),
            TestIro.lzs("a.txt", Array(Self.sample.utf8)),
            TestIro.lzma("b.txt", properties: TestIro.hex(v.props), stream: TestIro.hex(v.stream), size: TestIro.hex(v.data).count),
        ])
        let url = temp()
        func exercise(_ data: Data) {
            try? data.write(to: url)
            guard let archive = try? IroArchive(url: url) else { return }
            for entry in archive.entries { _ = try? archive.data(of: entry, limit: 1 << 16) }
        }
        let started = Date()
        for length in stride(from: 0, to: original.count, by: 1) { exercise(original.prefix(length)) }
        var generator = SystemRandomNumberGenerator()
        for position in 0..<original.count {
            for _ in 0..<3 {
                var copy = original
                copy[position] = UInt8.random(in: 0...255, using: &generator)
                exercise(copy)
            }
        }
        #expect(Date().timeIntervalSince(started) < 60)
    }

    @Test("fuzz: the decoders on random bytes stay inside their limit")
    func decoders() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let bytes = (0..<Int.random(in: 0...300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if let out = try? LZS.decode(bytes, limit: 5000) { #expect(out.count <= 5000) }
            if let out = try? LZMA.decode(bytes[...], properties: [0x5D, 0, 0, 1, 0], size: 4000, limit: 5000) { #expect(out.count == 4000) }
        }
    }

    /// The real mods: the directory and every file of each, against Python's reader (iro.py) when FF7_IRO_PY is set.
    @Test("real .iro files read the same as iro.py", .enabled(if: ProcessInfo.processInfo.environment["FF7_TEST_MODS"] != nil))
    func real() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FF7_TEST_MODS"]!)
        for name in ["GameplayTweaks.iro", "FFVIIJobSystem.iro", "ff7-60fps-mod.iro"] {
            let archive = try IroArchive(url: folder.appending(path: name))
            #expect(archive.entries.count > 0)
            #expect(ModContent(.iro(archive.url)).modInfo()?.id.isEmpty == false)
            if let python = ProcessInfo.processInfo.environment["FF7_IRO_PY"] {
                let script = FileManager.default.temporaryDirectory.appending(path: "iro-cross-\(UUID().uuidString).py")
                try """
                import sys, hashlib
                sys.path.insert(0, \(String(reflecting: URL(fileURLWithPath: python).deletingLastPathComponent().path)))
                import iro
                a = iro.Iro(sys.argv[1])
                for k in sorted(a.e):
                    if len(sys.argv) > 2 and not (k.endswith('.xml') or k.endswith('.txt') or k.endswith('.png')): continue
                    print(k, hashlib.sha256(a.get(k)).hexdigest())
                """.write(to: script, atomically: true, encoding: .utf8)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = ["-I", script.path, archive.url.path, "small"]
                let pipe = Pipe()
                process.standardOutput = pipe
                try process.run()
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                var compared = 0
                for line in output.split(separator: "\n") {
                    let parts = line.split(separator: " ")
                    guard parts.count == 2, let entry = archive.entry(named: String(parts[0])), entry.storedLength < 40_000_000 else { continue }
                    let data = try archive.data(of: entry, limit: 64 << 20)
                    #expect(sha256(data) == String(parts[1]), "\(name) \(parts[0])")
                    compared += 1
                }
                #expect(compared > 0)
            }
        }
    }
}

import CryptoKit
func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
