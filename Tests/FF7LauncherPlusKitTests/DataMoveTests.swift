import Foundation
import Testing
@testable import FF7LauncherPlusKit

/// Space used, and moving the data folder (S-024).
@Suite("Data folder", .serialized)
struct DataMoveTests {
    struct World {
        var root: URL
        /// The player's copy of FF7: never copied, never written.
        var game: URL
        var data: URL
        var parent: URL
    }

    static func world() throws -> World {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "ff7-data-\(UUID().uuidString)", directoryHint: .isDirectory)
        let game = root.appending(path: "Steam/FF7", directoryHint: .isDirectory)
        let data = root.appending(path: "Support/FF7LauncherPlus", directoryHint: .isDirectory)
        let parent = root.appending(path: "Games", directoryHint: .isDirectory)
        try fm.createDirectory(at: game.appending(path: "ff7/workingdir/data"), withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: game.appending(path: "ff7/workingdir/data/big.bin"))
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        func put(_ path: String, _ bytes: Data) throws {
            let file = data.appending(path: path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        for index in 0..<12 { try put("Mods/m\(index)/mod.iro", Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* (index + 3)) })) }
        try put("Profiles/p1/game/save/save00.ff7", Data((0..<65_109).map { UInt8(truncatingIfNeeded: $0) }))
        try put("Profiles/p1/savestates/a.state", Data("state".utf8))
        try put("Profiles/p1/Backups/b.zip", Data(count: 5_000))
        try put("Engine/2026.1/engine.json", Data("{}".utf8))
        try put("Engine/2026.1/GJ Materia.app/Contents/MacOS/GJ Materia", Data(count: 20_000))
        try put("Downloads/x/job.json", Data("{}".utf8))
        try put("empty-file", Data())
        try fm.createDirectory(at: data.appending(path: "Profiles/p1/empty-folder"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: data.appending(path: "Profiles/p1/game/data").path,
                                  withDestinationPath: game.appending(path: "ff7/workingdir/data").path)
        try fm.createSymbolicLink(atPath: data.appending(path: "Profiles/p1/dangling").path, withDestinationPath: "/nowhere/at all")
        return World(root: root, game: game, data: data, parent: parent)
    }

    static func defaults() -> (UserDefaults, String) {
        let name = "ff7-test-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    // MARK: Where the data is

    @Test("The chosen folder is kept outside the data, a missing one is missing and makes nothing, and a renamed drive is found by its bookmark")
    func location() throws {
        let w = try Self.world()
        let (defaults, name) = Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let standard = w.root.appending(path: "Standard", directoryHint: .isDirectory)
        let location = DataLocation(defaults: defaults, standard: standard)
        #expect(location.resolve() == .standard(standard))
        #expect(!FileManager.default.fileExists(atPath: standard.path))
        try location.choose(w.data)
        #expect(location.resolve() == .chosen(URL(fileURLWithPath: w.data.path, isDirectory: true)))
        // Renamed: the bookmark finds it, and the path is updated.
        let renamed = w.data.deletingLastPathComponent().appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: w.data, to: renamed)
        #expect(location.resolve().url?.standardizedFileURL.path == renamed.standardizedFileURL.path)
        #expect(location.chosenPath.map { DataMove.realPath(URL(fileURLWithPath: $0)) } == DataMove.realPath(renamed))
        // Gone (a drive pulled out): missing, named, and nothing is created anywhere.
        try FileManager.default.removeItem(at: renamed)
        let before = try FileManager.default.contentsOfDirectory(atPath: w.root.path).sorted()
        #expect(location.resolve().isMissing)
        #expect(!FileManager.default.fileExists(atPath: standard.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.root.path).sorted() == before)
        defaults.set("/Volumes/Games/FF7LauncherPlus", forKey: DataLocation.pathKey)
        defaults.removeObject(forKey: DataLocation.bookmarkKey)
        #expect(location.resolve() == .missing(path: "/Volumes/Games/FF7LauncherPlus", drive: "Games"))
        #expect(DataLocation.drive(of: "/Users/me/Data") == nil)
        location.useStandard()
        #expect(location.resolve() == .standard(standard))
    }

    @Test("A staging folder a quit left is removed once, and only one with our name")
    func leftoverStaging() throws {
        let w = try Self.world()
        let (defaults, name) = Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let location = DataLocation(defaults: defaults, standard: w.data)
        let leftover = w.parent.appending(path: DataMove.stagingPrefix + "ABC", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover.appending(path: "Mods"), withIntermediateDirectories: true)
        location.stagingInProgress = leftover
        location.removeLeftoverStaging()
        #expect(!FileManager.default.fileExists(atPath: leftover.path) && location.stagingInProgress == nil)
        // Anything else is never deleted, even if the setting names it.
        location.stagingInProgress = w.data
        location.removeLeftoverStaging()
        #expect(FileManager.default.fileExists(atPath: w.data.path) && location.stagingInProgress == nil)
    }

    // MARK: Moving

    @Test("A move keeps every file, folder and link as it was, never copies what a link points at, and deletes the old folder only after the switch")
    func moves() throws {
        let w = try Self.world()
        let fm = FileManager.default
        let before = try DataMove.entries(in: w.data)
        let gameBefore = try DataMove.entries(in: w.game)
        for forceCopy in [false, true] {
            let parent = w.root.appending(path: forceCopy ? "Copy" : "Clone", directoryHint: .isDirectory)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            var switched: URL?
            let progress = Recorder<Int64>()
            let moved = try DataMove.move(data: w.data, into: parent, game: w.game, progress: { done, _ in progress.add(done) },
                                          forceCopy: forceCopy, switchTo: { destination in
                // Checked and in place, with the old folder still whole.
                let placed = try DataMove.entries(in: destination), old = try DataMove.entries(in: w.data)
                #expect(placed == before && old == before)
                switched = destination
            })
            #expect(moved.destination.lastPathComponent == "FF7LauncherPlus" && switched == moved.destination && !moved.oldFolderLeft)
            #expect(!fm.fileExists(atPath: w.data.path))
            #expect(try DataMove.entries(in: moved.destination) == before)
            #expect(progress.values.last == DataMove.size(of: before) && progress.values.sorted() == progress.values)
            // The link is a link to the same place; nothing of FF7 came along, and FF7 is as it was.
            let link = moved.destination.appending(path: "Profiles/p1/game/data")
            #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == w.game.appending(path: "ff7/workingdir/data").path)
            #expect(!before.contains { $0.path.contains("big.bin") })
            #expect(try DataMove.entries(in: w.game) == gameBefore)
            #expect(try fm.contentsOfDirectory(atPath: parent.path) == ["FF7LauncherPlus"])
            // Back for the second round.
            try fm.createDirectory(at: w.data.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: moved.destination, to: w.data)
        }
    }

    @Test("A stop, a failed copy, a failed switch and a copy that doesn't match leave the old folder in use and whole, with no staging")
    func leavesOldWhole() throws {
        let w = try Self.world()
        let fm = FileManager.default
        let before = try DataMove.entries(in: w.data)
        func untouched(_ note: String) throws {
            #expect(try DataMove.entries(in: w.data) == before, "\(note)")
            #expect(try fm.contentsOfDirectory(atPath: w.parent.path).isEmpty, "\(note)")
        }
        // Stopped partway (the stop is asked between files).
        var asked = 0
        #expect(throws: CancellationError.self) {
            try DataMove.move(data: w.data, into: w.parent, stop: { asked += 1; return asked > 6 }, forceCopy: true) { _ in Issue.record("switched") }
        }
        #expect(asked > 6)
        try untouched("stopped")
        // Stopped before anything.
        #expect(throws: CancellationError.self) { try DataMove.move(data: w.data, into: w.parent, stop: { true }) { _ in } }
        try untouched("stopped first")
        // A file that can't be read: the copy fails.
        let locked = w.data.appending(path: "Mods/m3/mod.iro")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        do {
            try DataMove.move(data: w.data, into: w.parent, forceCopy: true) { _ in Issue.record("switched") }
            Issue.record("a file that can't be read was copied")
        } catch let failure as DataMove.Failure {
            guard case .copyFailed = failure else { Issue.record("\(failure)"); return }
        }
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        try untouched("unreadable")
        // The switch fails: the new folder goes, the old one is used.
        struct Nope: Error {}
        #expect(throws: DataMove.Failure.switchFailed(Nope().localizedDescription)) {
            try DataMove.move(data: w.data, into: w.parent) { _ in throw Nope() }
        }
        try untouched("switch failed")
        // A copy whose bytes differ (same size) is caught when the copy is not made of clones, and the staging goes.
        let original = try DataMove.entries(in: w.data)
        let copy = w.root.appending(path: "Copied", directoryHint: .isDirectory)
        try FileClone_copy(w.data, copy)
        var bytes = try Data(contentsOf: copy.appending(path: "Profiles/p1/game/save/save00.ff7"))
        bytes[100] = bytes[100] &+ 1
        try bytes.write(to: copy.appending(path: "Profiles/p1/game/save/save00.ff7"))
        #expect(throws: DataMove.Failure.verifyFailed("Profiles/p1/game/save/save00.ff7")) { try DataMove.verify(source: w.data, copy: copy, deep: true, stop: { false }) }
        try DataMove.verify(source: w.data, copy: copy, deep: false, stop: { false })
        // A missing file, a changed link and an extra folder are caught either way.
        try fm.removeItem(at: copy.appending(path: "Mods/m1/mod.iro"))
        #expect(throws: DataMove.Failure.verifyFailed("Mods/m1/mod.iro")) { try DataMove.verify(source: w.data, copy: copy, deep: false, stop: { false }) }
        try Data(count: 40_000).write(to: copy.appending(path: "Mods/m1/mod.iro"))
        try fm.removeItem(at: copy.appending(path: "Profiles/p1/dangling"))
        try fm.createSymbolicLink(atPath: copy.appending(path: "Profiles/p1/dangling").path, withDestinationPath: "/elsewhere")
        #expect(throws: DataMove.Failure.verifyFailed("Profiles/p1/dangling")) { try DataMove.verify(source: w.data, copy: copy, deep: false, stop: { false }) }
        #expect(try DataMove.entries(in: w.data) == original)
    }

    @Test("A save written while the data is copied is never lost: the move stops and the old folder stays in use")
    func writtenDuringTheCopy() throws {
        let w = try Self.world()
        let save = w.data.appending(path: "Profiles/p1/game/save/save00.ff7")
        // Same size, so only the time it was written tells.
        let newer = Data(repeating: 7, count: 65_109)
        let written = Recorder<Bool>()
        #expect(throws: DataMove.Failure.changed("Profiles/p1/game/save/save00.ff7")) {
            try DataMove.move(data: w.data, into: w.parent, progress: { done, total in
                if done == total, written.values.isEmpty { written.add(true); try? newer.write(to: save) }
            }) { _ in Issue.record("switched") }
        }
        #expect(try Data(contentsOf: save) == newer)
        #expect(try FileManager.default.contentsOfDirectory(atPath: w.parent.path).isEmpty)
    }

    private func FileClone_copy(_ from: URL, _ to: URL) throws {
        try FileManager.default.copyItem(at: from, to: to)
    }

    @Test("A folder that can't be used is refused with the reason, and a full destination names how much is needed")
    func refusals() throws {
        let w = try Self.world()
        let fm = FileManager.default
        func reason(_ parent: URL, game: URL? = nil, roots: [URL] = []) -> DataMove.Unusable? {
            DataMove.check(parent: parent, data: w.data, game: game ?? w.game, iCloudRoots: roots)
        }
        #expect(reason(w.parent) == nil)
        #expect(reason(w.data) == .insideData)
        #expect(reason(w.data.appending(path: "Mods")) == .insideData)
        #expect(reason(w.game) == .insideGame)
        #expect(reason(w.game.appending(path: "ff7")) == .insideGame)
        #expect(reason(w.root.appending(path: "nothing")) == .notAFolder)
        #expect(reason(w.data.deletingLastPathComponent()) == .sameAsNow)
        #expect(reason(w.parent, roots: [w.root]) == .iCloud)
        let locked = w.root.appending(path: "Locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(reason(locked) == .readOnly)
        // A FF7LauncherPlus folder that is already there is never merged into or written over, even an empty one.
        try fm.createDirectory(at: w.parent.appending(path: "FF7LauncherPlus"), withIntermediateDirectories: true)
        #expect(throws: DataMove.Failure.destinationExists(w.parent.appending(path: "FF7LauncherPlus").path)) {
            try DataMove.move(data: w.data, into: w.parent) { _ in }
        }
        #expect(try fm.contentsOfDirectory(atPath: w.parent.path) == ["FF7LauncherPlus"])
        #expect(try fm.contentsOfDirectory(atPath: w.parent.appending(path: "FF7LauncherPlus").path).isEmpty)
        // Not enough room: how much is needed, and nothing is made.
        let other = w.root.appending(path: "Small", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let needed = DataMove.size(of: try DataMove.entries(in: w.data))
        #expect(throws: DataMove.Failure.notEnoughSpace(needed: needed, available: 1_000)) {
            try DataMove.move(data: w.data, into: other, freeSpace: { _ in 1_000 }, forceCopy: true) { _ in }
        }
        #expect(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
        // The plan says where, and how much.
        let plan = try DataMove.plan(data: w.data, into: other, game: w.game)
        #expect(plan.needed == needed && plan.destination.lastPathComponent == "FF7LauncherPlus")
    }

    // MARK: Space used and Clear

    @Test("Sizes are counted by part, a link is never followed, and the total is the folder's")
    func sizes() async throws {
        let w = try Self.world()
        let tree = w.root.appending(path: "Caches/Build/engine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try Data(count: 1_000_000).write(to: tree.appending(path: "big.o"))
        let usage = try await StorageUsage.measure(data: w.data, buildTree: tree)
        #expect(usage.mods >= 12 * 40_000 && usage.mods < 12 * 40_000 + 12 * 8192)
        #expect(usage.game >= 20_000 && usage.profiles >= 70_000)
        // FF7's 3 MB behind the link is in nobody's total.
        #expect(usage.profiles < 400_000 && usage.total < 1_000_000 + 12 * 40_000 + 400_000)
        #expect(usage.downloads >= 1_000_000)
        #expect(usage.total >= usage.game + usage.mods + usage.profiles + 1_000_000)
        let inside = try await StorageUsage.measure(data: w.data, buildTree: w.data.appending(path: "Downloads"))
        #expect(inside.total < usage.total)
    }

    @Test("Clear removes the downloads that are over, the catalog's cache and the build folder, and never Mods, Profiles, Engine or the saves")
    func clearing() async throws {
        let w = try Self.world()
        let fm = FileManager.default
        func put(_ path: String, in base: URL? = nil) throws {
            let file = (base ?? w.data).appending(path: path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 10_000).write(to: file)
        }
        let work = w.root.appending(path: "Caches/Build", directoryHint: .isDirectory)
        try put("engine/src/a.c", in: work)
        try Data("{}".utf8).write(to: work.appending(path: "tree.json"))
        try put("Downloads/done/leftover.part")
        try put("Downloads/loose.tmp")
        try put("Catalog/feed.xml")
        try put("Catalog/Pictures/a.heic")
        try fm.createSymbolicLink(atPath: work.appending(path: "engine/data").path, withDestinationPath: w.game.path)
        // A paused download (it has a job) is the player's: it stays.
        let job = ModDownload(id: "42", name: "Mod", version: "1", links: [], sizeBytes: 100, kind: .add)
        try fm.createDirectory(at: w.data.appending(path: "Downloads/42"), withIntermediateDirectories: true)
        try JSONEncoder().encode(job).write(to: w.data.appending(path: "Downloads/42/job.json"))
        try put("Downloads/42/mod.part")
        let kept = ["Mods", "Profiles", "Engine"].flatMap { try! DataMove.entries(in: w.data.appending(path: $0)) }
        let freed = try StorageUsage.clear(data: w.data, buildWork: work)
        #expect(freed > 30_000)
        #expect(!fm.fileExists(atPath: w.data.appending(path: "Downloads/done").path))
        #expect(!fm.fileExists(atPath: w.data.appending(path: "Downloads/loose.tmp").path))
        #expect(!fm.fileExists(atPath: w.data.appending(path: "Catalog").path))
        #expect(!fm.fileExists(atPath: work.appending(path: "engine").path) && !fm.fileExists(atPath: work.appending(path: "tree.json").path))
        #expect(fm.fileExists(atPath: w.data.appending(path: "Downloads/42/mod.part").path))
        #expect(["Mods", "Profiles", "Engine"].flatMap { try! DataMove.entries(in: w.data.appending(path: $0)) } == kept)
        // What the build tree's link pointed at is untouched.
        #expect(fm.fileExists(atPath: w.game.appending(path: "ff7/workingdir/data/big.bin").path))
        // A running build holds the lock: nothing of its folder goes.
        try put("engine/src/b.c", in: work)
        let lock = try #require(BuildLock(folder: work))
        #expect(throws: GameBuilder.Failure.alreadyBuilding) { try StorageUsage.clear(data: w.data, buildWork: work) }
        #expect(fm.fileExists(atPath: work.appending(path: "engine/src/b.c").path))
        lock.release()
    }
}
