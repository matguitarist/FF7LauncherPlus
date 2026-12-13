import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("Profiles and saves")
struct ProfilesTests {
    /// A data folder with a profile that has been played: a link into a fake install, saves, savestates, settings.
    struct Setup {
        var root: URL
        var data: URL
        var install: URL
        var profile: Profile
        var home: URL
    }

    static func setup() throws -> Setup {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "ff7-profiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        let install = root.appending(path: "FF7/data", directoryHint: .isDirectory)
        try fm.createDirectory(at: install.appending(path: "lang-en"), withIntermediateDirectories: true)
        try "game file".write(to: install.appending(path: "lang-en/kernel.bin"), atomically: true, encoding: .utf8)
        let data = root.appending(path: "data", directoryHint: .isDirectory)
        let profile = Profile(name: "My Game", gameLanguage: .fr, mods: [.init(modID: "chibi")], playTime: 600)
        let home = EngineLaunch.home(for: profile, in: data)
        for folder in ["game/save", "savestates", "mods"] { try fm.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true) }
        try fm.createSymbolicLink(at: home.appending(path: "game/data"), withDestinationURL: install)
        try "slot1".write(to: home.appending(path: "game/save/save00.ff7"), atomically: true, encoding: .utf8)
        try "state".write(to: home.appending(path: "savestates/one.state"), atomically: true, encoding: .utf8)
        try "toml".write(to: home.appending(path: "game/FFNx.toml"), atomically: true, encoding: .utf8)
        try "xml".write(to: home.appending(path: "mods/profile.xml"), atomically: true, encoding: .utf8)
        try "log".write(to: home.appending(path: "ff7.log"), atomically: true, encoding: .utf8)
        return Setup(root: root, data: data, install: install, profile: profile, home: home)
    }

    static func listing(_ folder: URL) -> [String] { EngineLaunchTests.listing(folder) }

    /// Runs a tool and returns its output lines.
    static func run(_ tool: String, _ arguments: [String], in folder: URL? = nil) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    @Test("Duplicating copies saves, savestates, settings and mods, and the data link stays a link to the same place")
    func duplicate() throws {
        let s = try Self.setup()
        let before = Self.listing(s.install)
        let copy = try ProfileLibrary.duplicate(s.profile, existing: [s.profile], suffix: "Copy", in: s.data)
        let home = EngineLaunch.home(for: copy, in: s.data)
        let fm = FileManager.default
        #expect(copy.id != s.profile.id && copy.name == "My Game Copy" && copy.mods == s.profile.mods && copy.gameLanguage == .fr)
        #expect(copy.playTime == 0 && copy.lastPlayed == nil)
        #expect(try String(contentsOf: home.appending(path: "game/save/save00.ff7"), encoding: .utf8) == "slot1")
        #expect(try String(contentsOf: home.appending(path: "savestates/one.state"), encoding: .utf8) == "state")
        #expect(fm.fileExists(atPath: home.appending(path: "game/FFNx.toml").path) && fm.fileExists(atPath: home.appending(path: "mods/profile.xml").path))
        let link = home.appending(path: "game/data")
        #expect(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == s.install.path)
        #expect(!fm.fileExists(atPath: home.appending(path: "ff7.log").path))
        #expect(Self.listing(s.install) == before)
        // The folders are separate.
        try "changed".write(to: home.appending(path: "game/save/save00.ff7"), atomically: true, encoding: .utf8)
        #expect(try String(contentsOf: s.home.appending(path: "game/save/save00.ff7"), encoding: .utf8) == "slot1")
        // A second copy is "Copy 2".
        let again = try ProfileLibrary.duplicate(s.profile, existing: [s.profile, copy], suffix: "Copy", in: s.data)
        #expect(again.name == "My Game Copy 2")
        // A profile that was never played has no folder to copy.
        let fresh = Profile(name: "Fresh")
        let freshCopy = try ProfileLibrary.duplicate(fresh, existing: [fresh], suffix: "Copy", in: s.data)
        #expect(!fm.fileExists(atPath: EngineLaunch.home(for: freshCopy, in: s.data).path))
    }

    @Test("Deleting moves the whole folder with its link, and never touches what the link points at")
    func trash() throws {
        let s = try Self.setup()
        let before = Self.listing(s.install)
        let fm = FileManager.default
        let bin = s.root.appending(path: "Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        var trashed: [URL] = []
        try ProfileLibrary.moveToTrash(s.profile, in: s.data) { url in
            trashed.append(url)
            try fm.moveItem(at: url, to: bin.appending(path: url.lastPathComponent))
        }
        #expect(trashed == [s.home])
        #expect(!fm.fileExists(atPath: s.home.path))
        let moved = bin.appending(path: s.profile.id.uuidString)
        #expect(try String(contentsOf: moved.appending(path: "game/save/save00.ff7"), encoding: .utf8) == "slot1")
        #expect(try fm.destinationOfSymbolicLink(atPath: moved.appending(path: "game/data").path) == s.install.path)
        #expect(Self.listing(s.install) == before)
        // A profile with no folder has nothing to trash.
        try ProfileLibrary.moveToTrash(Profile(name: "x"), in: s.data) { _ in Issue.record("nothing to move") }
    }

    @Test("A backup holds the saves and savestates, is made only when they changed, and keeps the newest 20")
    func backups() async throws {
        let s = try Self.setup()
        let fm = FileManager.default
        _ = fm
        let empty = Profile(name: "Empty")
        #expect(!ProfileSaves.hasSaves(home: EngineLaunch.home(for: empty, in: s.data)))
        #expect(!ProfileSaves.changedSinceLastBackup(home: EngineLaunch.home(for: empty, in: s.data)))
        #expect(ProfileSaves.changedSinceLastBackup(home: s.home))
        let start = Date(timeIntervalSinceNow: -3600)
        let zip = try await ProfileSaves.backUp(home: s.home, profileName: "My Game", date: start)
        #expect(zip.deletingLastPathComponent() == ProfileSaves.backups(home: s.home))
        // Saves written before the backup's date: nothing changed since.
        for path in ["game/save/save00.ff7", "savestates/one.state"] {
            try fm.setAttributes([.modificationDate: start.addingTimeInterval(-10)], ofItemAtPath: s.home.appending(path: path).path)
        }
        #expect(!ProfileSaves.changedSinceLastBackup(home: s.home))
        try "slot2".write(to: s.home.appending(path: "game/save/save01.ff7"), atomically: true, encoding: .utf8)
        #expect(ProfileSaves.changedSinceLastBackup(home: s.home))
        // No game data in a backup, only the two folders.
        let listing = try Self.run("/usr/bin/unzip", ["-Z1", zip.path])
        #expect(listing.allSatisfy { $0.hasPrefix("save/") || $0.hasPrefix("savestates/") }, "\(listing)")
        // No saves: nothing to back up.
        await #expect(throws: Error.self) { try await ProfileSaves.backUp(home: EngineLaunch.home(for: empty, in: s.data), profileName: "Empty") }
        // Keep the newest 3 of 5.
        for index in 1...4 { _ = try await ProfileSaves.backUp(home: s.home, profileName: "My Game", date: start.addingTimeInterval(Double(index) * 60), keep: 3) }
        let kept = try fm.contentsOfDirectory(atPath: ProfileSaves.backups(home: s.home).path).filter { $0.hasSuffix(".zip") }
        #expect(kept.count == 3, "\(kept)")
    }

    @Test("Restoring replaces the saves and savestates, leaves the data link alone, and refuses a zip that isn't a backup")
    func restore() async throws {
        let s = try Self.setup()
        let fm = FileManager.default
        let before = Self.listing(s.install)
        let zip = try await ProfileSaves.backUp(home: s.home, profileName: "My Game")
        try "newer".write(to: s.home.appending(path: "game/save/save00.ff7"), atomically: true, encoding: .utf8)
        try "extra".write(to: s.home.appending(path: "game/save/save09.ff7"), atomically: true, encoding: .utf8)
        try fm.removeItem(at: s.home.appending(path: "savestates/one.state"))
        try await ProfileSaves.restore(zip, home: s.home)
        #expect(try String(contentsOf: s.home.appending(path: "game/save/save00.ff7"), encoding: .utf8) == "slot1")
        #expect(!fm.fileExists(atPath: s.home.appending(path: "game/save/save09.ff7").path))
        #expect(try String(contentsOf: s.home.appending(path: "savestates/one.state"), encoding: .utf8) == "state")
        #expect(try fm.destinationOfSymbolicLink(atPath: s.home.appending(path: "game/data").path) == s.install.path)
        #expect(Self.listing(s.install) == before)
        #expect(try fm.contentsOfDirectory(atPath: s.home.appending(path: "game").path).filter { $0.hasPrefix(".") }.isEmpty)
        // A zip with something else in it is refused and changes nothing.
        let other = s.root.appending(path: "other", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try "x".write(to: other.appending(path: "readme.txt"), atomically: true, encoding: .utf8)
        let bad = s.root.appending(path: "bad.zip")
        _ = try Self.run("/usr/bin/zip", ["-qr", bad.path, "readme.txt"], in: other)
        await #expect(throws: Error.self) { try await ProfileSaves.restore(bad, home: s.home) }
        #expect(try String(contentsOf: s.home.appending(path: "game/save/save00.ff7"), encoding: .utf8) == "slot1")
    }

    @Test("A game that ended while the launcher was closed counts up to its log's last write, never past now")
    func recovery() throws {
        let s = try Self.setup()
        let fm = FileManager.default
        let launched = Date(timeIntervalSince1970: 1_800_000_000)
        let gone = ProcessIdentity(pid: 999_999, executable: "/nowhere", started: 1)
        let record = RunRecord(identity: gone, profileID: s.profile.id, launched: launched)
        try record.save(in: s.home)
        #expect(RunRecovery.endedGames(in: s.data).map(\.home) == [s.home])
        try fm.setAttributes([.modificationDate: launched.addingTimeInterval(1200)], ofItemAtPath: s.home.appending(path: "ff7.log").path)
        try "x".write(to: s.home.appending(path: "game/FFNx.log"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: launched.addingTimeInterval(1800)], ofItemAtPath: s.home.appending(path: "game/FFNx.log").path)
        // The later of the two logs.
        #expect(RunRecovery.playTime(of: record, home: s.home, now: launched.addingTimeInterval(9000)).seconds == 1800)
        // Capped at the time since the start.
        let capped = RunRecovery.playTime(of: record, home: s.home, now: launched.addingTimeInterval(600))
        #expect(capped.seconds == 600 && capped.endedAt == launched.addingTimeInterval(600))
        // A log older than the start counts nothing.
        try fm.setAttributes([.modificationDate: launched.addingTimeInterval(-50)], ofItemAtPath: s.home.appending(path: "game/FFNx.log").path)
        try fm.setAttributes([.modificationDate: launched.addingTimeInterval(-50)], ofItemAtPath: s.home.appending(path: "ff7.log").path)
        #expect(RunRecovery.playTime(of: record, home: s.home, now: launched.addingTimeInterval(9000)).seconds == 0)
        // No log at all.
        try fm.removeItem(at: s.home.appending(path: "ff7.log"))
        try fm.removeItem(at: s.home.appending(path: "game/FFNx.log"))
        #expect(RunRecovery.playTime(of: record, home: s.home).seconds == 0)
        // A game that is still running is not an ended one.
        let me = try #require(ProcessIdentity.read(pid: getpid()))
        try RunRecord(identity: me, profileID: s.profile.id).save(in: s.home)
        #expect(RunRecovery.endedGames(in: s.data).isEmpty)
    }
}
