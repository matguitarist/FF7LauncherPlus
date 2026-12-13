import CryptoKit
import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("GameCheck")
struct GameCheckTests {
    let tmp: URL

    init() throws {
        tmp = FileManager.default.temporaryDirectory.appending(path: "ff7-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    private func problem(_ result: Result<GameCopy, GameProblem>) -> GameProblem? {
        if case .failure(let problem) = result { return problem }
        return nil
    }

    private func copyWithExe(_ data: Data, name: String = "game") throws -> URL {
        let folder = try FF7Fixture.install(at: tmp.appending(path: name))
        try data.write(to: folder.appending(path: GameCheck.exePath))
        return folder
    }

    @Test("A valid copy is usable, with the exe's SHA-1 and its languages")
    func valid() throws {
        let folder = try FF7Fixture.install(at: tmp.appending(path: "ok"), languages: [.en, .fr, .es])
        let copy = try GameCheck.check(folder).get()
        let expected = Insecure.SHA1.hash(data: FF7Fixture.exe()).map { String(format: "%02x", $0) }.joined()
        #expect(copy.exeSHA1 == expected)
        #expect(copy.languages == [.en, .fr, .es])
        #expect(copy.folder.standardizedFileURL.path == folder.standardizedFileURL.path)
    }

    @Test("An exe with another entry point, a 64-bit exe or another machine is the wrong version")
    func wrongExe() throws {
        #expect(problem(GameCheck.check(try copyWithExe(FF7Fixture.exe(entryRVA: 0x1000), name: "a"))) == .wrongVersion)
        #expect(problem(GameCheck.check(try copyWithExe(FF7Fixture.exe(is32Bit: false), name: "b"))) == .wrongVersion)
        #expect(problem(GameCheck.check(try copyWithExe(FF7Fixture.exe(machine: 0x8664), name: "c"))) == .wrongVersion)
        #expect(problem(GameCheck.check(try copyWithExe(FF7Fixture.exe(imageBase: 0x10000), name: "d"))) == .wrongVersion)
        #expect(problem(GameCheck.check(try copyWithExe(FF7Fixture.exe(importName: nil), name: "e"))) == .wrongVersion)
    }

    @Test("The import name is found across a read boundary")
    func needleAcrossChunks() throws {
        var bytes = [UInt8](FF7Fixture.exe(importName: nil, size: 3 << 20))
        for (index, byte) in "AF3DN.P".utf8.enumerated() { bytes[(1 << 20) * 2 - 3 + index] = byte }
        #expect(try GameCheck.check(copyWithExe(Data(bytes))).isUsable)
    }

    @Test("An empty file or garbage is not FF7")
    func garbage() throws {
        #expect(problem(GameCheck.check(try copyWithExe(Data(), name: "empty"))) == .notFF7)
        #expect(problem(GameCheck.check(try copyWithExe(Data(repeating: 0xAB, count: 5000), name: "junk"))) == .notFF7)
        var badSignature = [UInt8](FF7Fixture.exe())
        badSignature[0x80] = 0
        #expect(problem(GameCheck.check(try copyWithExe(Data(badSignature), name: "sig"))) == .notFF7)
    }

    @Test("An exe cut at any length never crashes and is never usable")
    func truncated() throws {
        let full = FF7Fixture.exe()
        var lengths = Array(0..<0x140) + [0x2FF, 0x300, 0x305, 0x306]
        lengths = lengths.filter { $0 < full.count }
        for length in lengths {
            let folder = try copyWithExe(full.prefix(length), name: "cut\(length)")
            #expect(!GameCheck.check(folder).isUsable, "length \(length)")
        }
        #expect(problem(GameCheck.check(try copyWithExe(full.prefix(0x60), name: "short"))) == .unreadable)
    }

    @Test("A huge DOS pointer is not read past the end")
    func hugePointer() throws {
        var bytes = [UInt8](FF7Fixture.exe())
        bytes[0x3C] = 0xFF; bytes[0x3D] = 0xFF; bytes[0x3E] = 0xFF; bytes[0x3F] = 0x7F
        #expect(problem(GameCheck.check(try copyWithExe(Data(bytes)))) == .notFF7)
    }

    @Test("Missing data folders are named")
    func missingData() throws {
        let folder = try FF7Fixture.install(at: tmp.appending(path: "gap"), variant: .missingData)
        #expect(problem(GameCheck.check(folder)) == .missingData(["movies", "lang-en/kernel"]))
    }

    @Test("An older release is the wrong version, and an unrelated folder is not FF7")
    func olderAndUnrelated() throws {
        let old = try FF7Fixture.install(at: tmp.appending(path: "old"), variant: .oldRelease)
        #expect(problem(GameCheck.check(old)) == .wrongVersion)
        let other = tmp.appending(path: "other")
        try FileManager.default.createDirectory(at: other.appending(path: "photos"), withIntermediateDirectories: true)
        #expect(problem(GameCheck.check(other)) == .notFF7)
        #expect(problem(GameCheck.check(tmp.appending(path: "nothing-here"))) == .unreadable)
        let wrong = try FF7Fixture.install(at: tmp.appending(path: "wrong"), variant: .wrongExe)
        #expect(problem(GameCheck.check(wrong)) == .wrongVersion)
    }

    @Test("The install is found from a folder inside it, or from steamapps and common above it")
    func locate() throws {
        let library = tmp.appending(path: "Library")
        let game = try FF7Fixture.install(at: library.appending(path: "steamapps/common/FINAL FANTASY VII Steam Edition"))
        let want = game.standardizedFileURL.path
        for start in [game, game.appending(path: "ff7"), game.appending(path: GameCheck.dataPath), game.appending(path: "ff7/workingdir/data/lang-en/kernel"),
                      library.appending(path: "steamapps/common"), library.appending(path: "steamapps"), library] {
            #expect(try GameCheck.check(start).get().folder.standardizedFileURL.path == want, "\(start.path)")
        }
        // Too far down is not searched.
        let deep = tmp.appending(path: "a/b/c/d/e")
        try FF7Fixture.install(at: deep)
        #expect(problem(GameCheck.check(tmp.appending(path: "a"))) == .notFF7)
    }

    @Test("Checking changes nothing in the folder")
    func readOnly() throws {
        let folder = try FF7Fixture.install(at: tmp.appending(path: "ro"))
        let before = Self.listing(folder)
        _ = GameCheck.check(folder)
        #expect(Self.listing(folder) == before)
    }

    static func listing(_ folder: URL) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL] ?? []
        return ([folder] + items).map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return "\(url.path) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(values?.fileSize ?? -1)"
        }.sorted()
    }
}

extension Result where Success == GameCopy {
    var isUsable: Bool {
        if case .success = self { return true }
        return false
    }
}
