import ArchiveKit
import Foundation
import ProcessKit
import Testing
@testable import FF7LauncherPlusKit

/// Save import (S-022). Every save here is made up in code (`SaveFile.made`), never a real one.
@Suite("Save import", .serialized)
struct SaveImportTests {
    static var fm: FileManager { .default }

    static func scratch() throws -> URL {
        let url = fm.temporaryDirectory.appending(path: "ff7-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A file with `count` saves; the first one's play time is `seconds`.
    static func save(_ count: Int = 3, seconds: Int = 3600, place: String = "Icicle Inn", level: Int = 43, damaged: [Int] = []) -> Data {
        SaveFile.made((0..<count).map { SaveFile.Made(level: level - $0, seconds: seconds - $0 * 60, place: $0 == 0 ? place : "Nibelheim") }, damaged: damaged)
    }

    static func put(_ data: Data, _ path: String, in root: URL) throws {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func listing(_ folder: URL) -> [String] { EngineLaunchTests.listing(folder) }

    static func run(_ tool: String, _ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(tool) \(arguments)")
    }

    // MARK: The format

    @Test("A file tells used, damaged and empty slots apart by checksum, and reads level, place and time")
    func reads() throws {
        let file = try #require(SaveFile.parse(Self.save(4, seconds: 76_440, place: "Icicle Inn", level: 43, damaged: [5])))
        #expect(file.used == 4 && file.damaged == 1 && file.saves == 5)
        #expect(file.slots.filter { $0.state == .empty }.count == 10)
        let latest = try #require(file.latest)
        #expect(latest.index == 0 && latest.level == 43 && latest.place == "Icicle Inn" && SaveFile.timeText(latest.playSeconds) == "21:14")
        #expect(file.slots[1].place == "Nibelheim")
        #expect(file.isUsable)
    }

    @Test("A slot with its bit set and a wrong checksum is damaged, an all-zero one too; a bit clear with a right checksum counts as used")
    func damagedAndUnmarked() throws {
        var zeros = [UInt8](repeating: 0, count: SaveFile.fileSize)
        zeros.replaceSubrange(0..<4, with: SaveFile.magic)
        zeros[5] = 1
        let allZero = try #require(SaveFile.parse(Data(zeros)))
        #expect(allZero.damaged == 1 && allZero.used == 0 && !allZero.isUsable)
        let blank = try #require(SaveFile.parse(Data(Array(SaveFile.magic) + [UInt8](repeating: 0, count: SaveFile.fileSize - 4))))
        #expect(blank.saves == 0 && blank.latest == nil)
        let unmarked = try #require(SaveFile.parse(SaveFile.made([.init(level: 9, seconds: 60, place: "Midgar")], markedUsed: false)))
        #expect(unmarked.used == 1 && unmarked.slots[0].level == 9)
    }

    @Test("Anything that isn't a save file is nil and nothing traps")
    func boundsChecked() {
        let good = Self.save()
        for size in [0, 1, 4, 8, 9, 10, 0x10F4, SaveFile.fileSize - 1, SaveFile.fileSize + 1, 100_000] {
            let data = Data(good.prefix(size)) + Data(count: max(0, size - good.count))
            #expect(SaveFile.parse(data) == nil || size == SaveFile.fileSize)
        }
        var wrongMagic = good
        wrongMagic[0] = 0
        #expect(SaveFile.parse(wrongMagic) == nil && !SaveFile.looksLikeSave(wrongMagic))
        var noise = Data(count: SaveFile.fileSize)
        for index in noise.indices { noise[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
        noise.replaceSubrange(0..<4, with: SaveFile.magic)
        noise[5] = 0xFF; noise[6] = 0xFF
        let parsed = SaveFile.parse(noise)
        #expect(parsed?.damaged == 15 && parsed?.isUsable == false)
    }

    @Test("Only saveNN.ff7, 00 to 09, in any case, has a number")
    func numbers() {
        #expect(SaveImport.number(of: "save00.ff7") == 0 && SaveImport.number(of: "SAVE05.FF7") == 5 && SaveImport.number(of: "Save09.ff7") == 9)
        for name in ["save10.ff7", "save5.ff7", "save0a.ff7", "save05.ff7.bak", "snowboard-start.ff7", "save05.sav", "save0٣.ff7"] {
            #expect(SaveImport.number(of: name) == nil, "\(name)")
        }
    }

    // MARK: Gather

    @Test("A file, a folder with subfolders to depth 4, links skipped, wrong sizes left out; the originals are untouched")
    func gatherFilesAndFolders() async throws {
        let root = try Self.scratch()
        defer { try? Self.fm.removeItem(at: root) }
        try Self.put(Self.save(15), "one/save00.ff7", in: root)
        try Self.put(Self.save(2), "one/a/b/c/d/SAVE03.FF7", in: root)
        try Self.put(Self.save(2), "one/a/b/c/d/e/save04.ff7", in: root)
        try Self.put(Self.save(1), "one/other name.dat", in: root)
        try Self.put(Data(count: 1000), "one/save07.ff7", in: root)
        try Self.put(Data(SaveFile.magic) + Data(count: 100), "one/save08.ff7", in: root)
        try Self.put(Self.save(1), "outside/save09.ff7", in: root)
        try Self.fm.createSymbolicLink(at: root.appending(path: "one/link"), withDestinationURL: root.appending(path: "outside"))
        try Self.fm.createSymbolicLink(at: root.appending(path: "one/save01.ff7"), withDestinationURL: root.appending(path: "outside/save09.ff7"))
        try Self.put(Self.save(1), "single/save02.ff7", in: root)
        let before = Self.listing(root)
        let got = try await SaveImport.gather([root.appending(path: "one"), root.appending(path: "single/save02.ff7")])
        #expect(got.found.map(\.name) == ["save00.ff7", "save02.ff7", "SAVE03.FF7", "other name.dat"])
        #expect(got.found.map(\.number) == [0, 2, 3, nil])
        #expect(got.ignored == 2 && !got.truncated && got.skipped.isEmpty)
        #expect(Self.listing(root) == before)
        let missing = try await SaveImport.gather([root.appending(path: "nope")])
        #expect(missing.found.isEmpty && missing.skipped.count == 1)
    }

    @Test("At most 100 files are kept")
    func capped() async throws {
        let root = try Self.scratch()
        defer { try? Self.fm.removeItem(at: root) }
        for n in 0..<105 { try Self.put(Self.save(1, seconds: n), "f/x\(n).bin", in: root) }
        let got = try await SaveImport.gather([root])
        #expect(got.found.count == 100 && got.truncated)
    }

    static func rar5(name: String, data: Data) -> Data {
        func vint(_ n: UInt64) -> [UInt8] {
            var n = n, out: [UInt8] = []
            repeat { let b = UInt8(n & 0x7F); n >>= 7; out.append(n > 0 ? b | 0x80 : b) } while n > 0
            return out
        }
        func crc32(_ bytes: [UInt8]) -> [UInt8] {
            var table = [UInt32](repeating: 0, count: 256)
            for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }; table[i] = c }
            var crc: UInt32 = 0xFFFFFFFF
            for b in bytes { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
            crc ^= 0xFFFFFFFF
            return (0..<4).map { UInt8(truncatingIfNeeded: crc >> (8 * UInt32($0))) }
        }
        func block(_ body: [UInt8]) -> [UInt8] { let header = vint(UInt64(body.count)) + body; return crc32(header) + header }
        let nameBytes = Array(name.utf8)
        let file = vint(2) + vint(0x02) + vint(UInt64(data.count)) + vint(0x04) + vint(UInt64(data.count)) + vint(0o100644) + crc32([UInt8](data))
            + vint(0) + vint(1) + vint(UInt64(nameBytes.count)) + nameBytes
        let bytes = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00] + block(vint(1) + vint(0) + vint(0)) + block(file) + Array(data) + block(vint(5) + vint(0) + vint(0))
        return Data(bytes)
    }

    @Test("A .zip, a .7z and a .rar are unpacked in a staging folder that is deleted, and the archive is left alone")
    func gatherArchives() async throws {
        let root = try Self.scratch()
        defer { try? Self.fm.removeItem(at: root) }
        let content = root.appending(path: "content")
        try Self.put(Self.save(15), "pack/saves/save00.ff7", in: content)
        try Self.put(Self.save(3), "pack/saves/save05.ff7", in: content)
        try Self.put(Data("readme".utf8), "pack/readme.txt", in: content)
        try Self.put(Data(count: 10), "pack/__MACOSX/._save00.ff7", in: content)
        try Self.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "pack", "../pack.zip"], in: content)
        try Self.run("/usr/bin/tar", ["--format", "7zip", "-cf", "../pack.7z", "pack"], in: content)
        try Self.put(Self.rar5(name: "inner/save03.ff7", data: Self.save(7)), "pack.rar", in: root)
        let stagingBefore = ((try? Self.fm.contentsOfDirectory(atPath: Self.fm.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("SaveImport-") }
        for (file, names) in [("pack.zip", ["save00.ff7", "save05.ff7"]), ("pack.7z", ["save00.ff7", "save05.ff7"]), ("pack.rar", ["save03.ff7"])] {
            let archive = root.appending(path: file)
            let snapshot = Self.listing(root)
            let got = try await SaveImport.gather([archive])
            #expect(got.found.map(\.name) == names, "\(file): \(got)")
            #expect(got.found.first?.file.saves == (file == "pack.rar" ? 7 : 15))
            #expect(Self.listing(root) == snapshot, "\(file) is only read")
        }
        let stagingAfter = ((try? Self.fm.contentsOfDirectory(atPath: Self.fm.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("SaveImport-") }
        #expect(stagingAfter == stagingBefore)
    }

    @Test("Archives are untrusted: a link pointing out is refused, a link is never a file, and over 200 MB is refused")
    func untrusted() async throws {
        let root = try Self.scratch()
        defer { try? Self.fm.removeItem(at: root) }
        let content = root.appending(path: "content")
        try Self.put(Self.save(2), "real/save01.ff7", in: root)
        try Self.fm.createDirectory(at: content, withIntermediateDirectories: true)
        try Self.fm.createSymbolicLink(at: content.appending(path: "save00.ff7"), withDestinationURL: root.appending(path: "real/save01.ff7"))
        try Self.run("/usr/bin/tar", ["--format", "7zip", "-cf", "../link.7z", "save00.ff7"], in: content)
        let got = try await SaveImport.gather([root.appending(path: "link.7z")])
        #expect(got.found.isEmpty)
        // A link that stays inside the archive is never counted as a file.
        try Self.put(Self.save(2), "inside/save00.ff7", in: root.appending(path: "c2"))
        try Self.fm.createSymbolicLink(at: root.appending(path: "c2/inside/save02.ff7"), withDestinationURL: URL(fileURLWithPath: "save00.ff7"))
        try Self.run("/usr/bin/tar", ["--format", "7zip", "-cf", "../inside.7z", "inside"], in: root.appending(path: "c2"))
        let inside = try await SaveImport.gather([root.appending(path: "inside.7z")])
        #expect(inside.found.map(\.name) == ["save00.ff7"])
        let big = root.appending(path: "big.7z")
        #expect(Self.fm.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(SaveImport.maxArchiveBytes + 1))
        try handle.close()
        let refused = try await SaveImport.gather([big])
        #expect(refused.found.isEmpty && refused.skipped.first?.failure == .tooLarge("big.7z"))
    }

    // MARK: Plan

    static func found(_ number: Int?, saves: Int = 3, seconds: Int = 600, damaged: [Int] = []) -> FoundSave {
        let data = save(saves, seconds: seconds, damaged: damaged)
        return FoundSave(name: number.map(SaveImport.fileName) ?? "other.dat", origin: "x", number: number, file: SaveFile.parse(data)!, data: data)
    }

    @Test("Into an empty profile the file numbers are kept")
    func planEmpty() {
        let rows = (0..<10).map { Self.found($0) }
        let plan = SaveImport.Plan(found: rows, current: [:])
        #expect(plan.rows.map(\.into) == (0..<10).map { $0 })
        #expect(plan.rows.allSatisfy { $0.include } && plan.fileCount == 10 && plan.saveCount == 30 && !plan.replacesAnything)
    }

    @Test("Into a used profile a taken number goes to the first free one, else the row is off")
    func planUsed() {
        let current = [0: SaveImport.Current(saves: 5, readable: true), 1: .init(saves: 0, readable: true), 2: .init(saves: 0, readable: false)]
        var plan = SaveImport.Plan(found: [Self.found(0), Self.found(1), Self.found(nil), Self.found(2)], current: current)
        // 0 is taken, 1 is empty so free, 2 isn't a save file so taken.
        #expect(plan.rows.map(\.into) == [3, 1, 4, 5])
        #expect(plan.rows.allSatisfy { $0.include })
        #expect(plan.replacesAnything == false)
        #expect(plan.replaces(0)?.saves == 5 && plan.replaces(1) == nil)
        // Choosing a taken number replaces it.
        #expect(plan.choose(0, for: plan.rows[0].id) && plan.rows[0].into == 0 && plan.replacesAnything && plan.replacedSaves == 5)
        // Two rows can't have the same number.
        #expect(!plan.choose(0, for: plan.rows[1].id) && plan.rows[1].into == 1)
        #expect(!plan.canChoose(0, for: plan.rows[1].id) && plan.canChoose(0, for: plan.rows[0].id))
        // All ten taken: a row is off, and turning it on picks a number nobody else has.
        let full = Dictionary(uniqueKeysWithValues: (0..<10).map { ($0, SaveImport.Current(saves: 1, readable: true)) })
        var all = SaveImport.Plan(found: [Self.found(4)], current: full)
        #expect(!all.rows[0].include && all.rows[0].into == nil && !all.canImport)
        #expect(all.set(true, for: all.rows[0].id) && all.rows[0].include && all.rows[0].into == 0)
    }

    @Test("A numbered file keeps its number over an unnumbered one found first; a duplicate number takes the next free one")
    func planOrder() {
        let plan = SaveImport.Plan(found: [Self.found(nil), Self.found(0), Self.found(0)], current: [:])
        #expect(plan.rows.map(\.into) == [1, 0, 2])
    }

    @Test("A file with nothing usable is off and can't be turned on")
    func planUnusable() {
        var plan = SaveImport.Plan(found: [Self.found(1, saves: 0, damaged: [0, 1]), Self.found(2)], current: [:])
        #expect(!plan.rows[0].isUsable && !plan.rows[0].include && plan.rows[0].into == nil)
        #expect(!plan.set(true, for: plan.rows[0].id) && !plan.choose(1, for: plan.rows[0].id) && !plan.rows[0].include)
        #expect(plan.chosen.map(\.number) == [2])
        #expect(plan.set(false, for: plan.rows[1].id) && !plan.canImport)
    }

    // MARK: Apply

    @Test("Apply adds the files as saveNN.ff7, keeps the other files and the savestates, and swaps all or nothing")
    func apply() throws {
        let s = try ProfilesTests.setup()
        defer { try? Self.fm.removeItem(at: s.root) }
        let save = ProfileSaves.saveFolder(home: s.home)
        let old = Self.save(2)
        try old.write(to: save.appending(path: "save00.ff7"))
        try Data("keep".utf8).write(to: save.appending(path: "notes.txt"))
        let one = Self.save(5, place: "Kalm"), two = Self.save(9, place: "Costa")
        let states = Self.listing(ProfileSaves.savestates(home: s.home))
        let linkBefore = try Self.fm.destinationOfSymbolicLink(atPath: s.home.appending(path: "game/data").path)
        let done = try SaveImport.apply([(0, one), (6, two)], home: s.home)
        #expect(done == SaveImport.Applied(files: 2, saves: 14))
        #expect(try Data(contentsOf: save.appending(path: "save00.ff7")) == one && Data(contentsOf: save.appending(path: "save06.ff7")) == two)
        #expect(try String(contentsOf: save.appending(path: "notes.txt"), encoding: .utf8) == "keep")
        #expect(Self.listing(ProfileSaves.savestates(home: s.home)) == states)
        #expect(try Self.fm.destinationOfSymbolicLink(atPath: s.home.appending(path: "game/data").path) == linkBefore)
        #expect(ProfileSaves.entries(s.home.appending(path: "game")).sorted() == ["FFNx.toml", "data", "save"])
        #expect(SaveImport.current(home: s.home)[0]?.saves == 5)
    }

    @Test("A failed import leaves the saves as they were and nothing behind")
    func applyFails() throws {
        let s = try ProfilesTests.setup()
        defer { try? Self.fm.removeItem(at: s.root); try? Self.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home.appending(path: "game").path) }
        let save = ProfileSaves.saveFolder(home: s.home)
        let old = Self.save(2)
        try old.write(to: save.appending(path: "save00.ff7"))
        let before = Self.listing(s.home.appending(path: "game"))
        // A file that isn't a save file, and the same number twice, are refused before anything is made.
        #expect(throws: SaveImportFailure.self) { try SaveImport.apply([(1, Self.save()), (2, Data("not a save".utf8))], home: s.home) }
        #expect(throws: SaveImportFailure.self) { try SaveImport.apply([(1, Self.save()), (1, Self.save())], home: s.home) }
        // The folder can't be written to.
        try Self.fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: s.home.appending(path: "game").path)
        #expect(throws: SaveImportFailure.self) { try SaveImport.apply([(1, Self.save())], home: s.home) }
        try Self.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.home.appending(path: "game").path)
        #expect(Self.listing(s.home.appending(path: "game")) == before)
        #expect(try Data(contentsOf: save.appending(path: "save00.ff7")) == old)
    }

    @Test("A profile never played gets game/save, and the first Play's preparation still works and keeps the saves")
    func neverPlayed() throws {
        let w = try EngineLaunchTests.world()
        defer { try? Self.fm.removeItem(at: w.root) }
        let home = EngineLaunch.home(for: w.profile, in: w.data)
        #expect(!Self.fm.fileExists(atPath: home.path))
        let data = Self.save(4)
        let done = try SaveImport.apply([(5, data)], home: home)
        #expect(done.files == 1 && ProfileSaves.entries(ProfileSaves.saveFolder(home: home)) == ["save05.ff7"])
        #expect(ProfileSaves.entries(home.appending(path: "game")) == ["save"])
        let prepared = try EngineLaunch.prepare(engineApp: w.app, engine: w.engine, source: w.source, profile: w.profile, data: w.data)
        #expect(try Data(contentsOf: prepared.game.appending(path: "save/save05.ff7")) == data)
        #expect((try? Self.fm.destinationOfSymbolicLink(atPath: prepared.game.appending(path: "data").path)) != nil)
        #expect(Self.fm.fileExists(atPath: prepared.game.appending(path: "ff7_en.exe").path) && Self.fm.fileExists(atPath: prepared.game.appending(path: "FFNx.toml").path))
        // And again with a played profile.
        _ = try SaveImport.apply([(6, Self.save(1))], home: home)
        #expect(ProfileSaves.entries(ProfileSaves.saveFolder(home: home)).sorted() == ["save05.ff7", "save06.ff7"])
    }

    // MARK: A real pack (env-gated, read only)

    /// `FF7_TEST_SAVES=<folder with save00.ff7 to save09.ff7>` and `FF7_TEST_SAVES_ARCHIVE=<the same pack as a .7z>`:
    /// the ten files hold 143 saves and none is damaged, and the archive gives the same files. Nothing is written in them.
    @Test("A real pack reads as 143 saves, none damaged, from a folder and from its archive",
          .enabled(if: ProcessInfo.processInfo.environment["FF7_TEST_SAVES"] != nil))
    func realPack() async throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try #require(environment["FF7_TEST_SAVES"]), isDirectory: true)
        let names = (0..<10).map(SaveImport.fileName)
        let before = Self.listing(folder)
        let files = try names.map { try Data(contentsOf: folder.appending(path: $0)) }
        let parsed = try files.map { try #require(SaveFile.parse($0)) }
        #expect(parsed.map(\.saves).reduce(0, +) == 143 && parsed.map(\.damaged).reduce(0, +) == 0)
        for file in parsed { #expect(file.latest.map { !$0.place.isEmpty && $0.level > 0 } == true) }
        #expect(parsed[5].latest?.place == "Junon Area" && parsed[5].latest?.level == 38 && parsed[5].latest?.playSeconds == 161_080)
        let fromFolder = try await SaveImport.gather([folder])
        #expect(Set(names).isSubset(of: Set(fromFolder.found.map(\.name))))
        if let path = environment["FF7_TEST_SAVES_ARCHIVE"] {
            let archive = URL(fileURLWithPath: path)
            let fromArchive = try await SaveImport.gather([archive])
            #expect(fromArchive.skipped.isEmpty && fromArchive.found.count == 10, "\(fromArchive.found.map(\.name)) \(fromArchive.skipped)")
            #expect(fromArchive.found.map(\.name) == names)
            #expect(fromArchive.found.map(\.data) == files)
            #expect(fromArchive.found.map(\.file.saves).reduce(0, +) == 143)
        }
        #expect(Self.listing(folder) == before)
    }
}
