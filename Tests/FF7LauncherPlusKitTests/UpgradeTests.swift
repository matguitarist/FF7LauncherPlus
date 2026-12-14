import Foundation
import ProcessKit
import Testing
@testable import FF7LauncherPlusKit

/// Rebuilding when there is a better recipe (S-021).
@Suite("Rebuild", .serialized)
struct UpgradeTests {
    static func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ff7-upgrade-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small program that sleeps for a minute: a copy of a system program would be killed for its signature.
    static let sleeper: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ff7-sleeper-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".write(to: folder.appending(path: "main.c"), atomically: true, encoding: .utf8)
        let out = try! Shell.runSync("/usr/bin/clang", ["-arch", "arm64", "-o", folder.appending(path: "sleeper").path, folder.appending(path: "main.c").path])
        precondition(out.succeeded, out.errorText)
        return folder.appending(path: "sleeper")
    }()

    /// A kept game for a recipe version: an app whose program is a copy of `sleep`, and its engine.json.
    @discardableResult
    static func put(_ version: String, in data: URL, sha: String = "aaa", built: Double = 1_700_000_000) throws -> EngineInfo {
        let fm = FileManager.default
        let app = try temporary().appending(path: "GJ Materia.app")
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: Self.sleeper, to: app.appending(path: "Contents/MacOS/GJ Materia"))
        let info = EngineInfo(recipeVersion: version, exeSHA1: sha, built: Date(timeIntervalSince1970: built))
        try GameBuilder.install(app: app, engine: info, in: data)
        return info
    }

    @Test("Versions are compared number by number, never as text")
    func compare() {
        #expect(BuildRecipe.isOlder("2026.12.9", than: "2026.12.12"))
        #expect(BuildRecipe.isOlder("2026.12.12.1", than: "2026.12.12.10"))
        #expect(BuildRecipe.isOlder("2026.9.30.4", than: "2026.12.1.1"))
        #expect(!BuildRecipe.isOlder("2026.12.12.10", than: "2026.12.12.2"))
        #expect(BuildRecipe.compare("2026.12.12", "2026.12.12.0") == .orderedSame)
        #expect(BuildRecipe.compare("2026.12.12.1", "2026.12.12.1") == .orderedSame)
        #expect(BuildRecipe.compare("2027.1", "2026.12.31.9") == .orderedDescending)
    }

    @Test("What changed is kept in English and French, and French is not English")
    func note() {
        let note = BuildRecipe.current.whatChanged
        #expect(!note.en.isEmpty && !note.fr.isEmpty && note.en != note.fr)
        #expect(note.text(for: "fr") == note.fr && note.text(for: "fr-CA") == note.fr)
        #expect(note.text(for: "en") == note.en && note.text(for: "de") == note.en)
    }

    @Test("Only an older game gets the offer: not the same, not a newer one, not none")
    func offer() {
        var recipe = BuildRecipe.current
        recipe.version = "2026.12.12.1"
        func engine(_ version: String) -> EngineInfo { EngineInfo(recipeVersion: version, exeSHA1: "a", built: .now) }
        #expect(EngineUpgrade.isOffered(engine: engine("2026.12.9.3"), recipe: recipe))
        #expect(EngineUpgrade.isOffered(engine: engine("2026.12.12.0"), recipe: recipe))
        #expect(!EngineUpgrade.isOffered(engine: engine("2026.12.12.1"), recipe: recipe))
        #expect(!EngineUpgrade.isOffered(engine: engine("2026.12.12.2"), recipe: recipe))
        #expect(!EngineUpgrade.isOffered(engine: engine("2027.1.1"), recipe: recipe))
        #expect(!EngineUpgrade.isOffered(engine: nil, recipe: recipe))
    }

    @Test("The old game plays until the new one passes its checks; a failed build changes nothing, a good one keeps it until it is removed")
    func rebuild() async throws {
        let world = try FakeWorld()
        let fm = FileManager.default
        _ = try await world.build()
        let sha = world.installedSHA1
        // The player's saves, mods and profiles.
        let save = world.data.appending(path: "Profiles/p1/game/save/save00.ff7")
        let state = world.data.appending(path: "Profiles/p1/savestates/a.state")
        let mod = world.data.appending(path: "Mods/m1/info.json")
        let profiles = world.data.appending(path: "profiles.json")
        for (file, text) in [(save, "SAVE"), (state, "STATE"), (mod, "{}"), (profiles, "[]")] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        func theirs() -> [String] {
            ["Profiles", "Mods", "profiles.json"].flatMap { EngineLaunchTests.listing(world.data.appending(path: $0)) }
        }
        let before = theirs()
        // A better recipe arrives; the old game is still the one in use.
        world.recipe.version = "9999.2"
        #expect(EngineInfo.load(in: world.data, version: "9999.2", exeSHA1: sha)?.recipeVersion == "9999.1")
        #expect(EngineUpgrade.isOffered(engine: EngineInfo.load(in: world.data, version: "9999.2", exeSHA1: sha), recipe: world.recipe))
        // A build that fails its checks leaves everything as it was.
        world.flag("bad-sha")
        await #expect(throws: GameBuilder.Failure.rejected(.wrongSHA1(found: "0000"))) { try await world.build() }
        world.unflag("bad-sha")
        world.flag("fail-build")
        await #expect(throws: (any Error).self) { try await world.build() }
        world.unflag("fail-build")
        #expect(!fm.fileExists(atPath: EngineInfo.folder(in: world.data, version: "9999.2").path))
        #expect(EngineInfo.load(in: world.data, version: "9999.2", exeSHA1: sha)?.recipeVersion == "9999.1")
        #expect(EngineUpgrade.removeObsolete(in: world.data, keeping: "9999.2").removed.isEmpty)
        #expect(fm.fileExists(atPath: EngineInfo.app(in: world.data, version: "9999.1").path))
        // A canceled one too.
        let cancel = Shell.CancelFlag()
        cancel.cancel()
        await #expect(throws: CancellationError.self) { try await world.build(cancel: cancel) }
        #expect(EngineInfo.load(in: world.data, version: "9999.2", exeSHA1: sha)?.recipeVersion == "9999.1")
        // A good one: both games are there until the old one is removed, after the new one is in place.
        _ = try await world.build()
        #expect(EngineInfo.load(in: world.data, version: "9999.2")?.exeSHA1 == sha)
        #expect(fm.fileExists(atPath: EngineInfo.app(in: world.data, version: "9999.1").path))
        #expect(EngineUpgrade.removeObsolete(in: world.data, keeping: "9999.2").removed == ["9999.1"])
        #expect(!fm.fileExists(atPath: EngineInfo.folder(in: world.data, version: "9999.1").path))
        #expect(EngineInfo.load(in: world.data, version: "9999.2") != nil)
        // Saves, mods and profiles were never touched.
        #expect(theirs() == before)
        #expect(try String(contentsOf: save, encoding: .utf8) == "SAVE")
    }

    @Test("Only older games with a valid engine.json are removed, never one a game runs from, and never a newer one")
    func removal() async throws {
        let data = try Self.temporary()
        let fm = FileManager.default
        try Self.put("9998.1", in: data)
        try Self.put("9998.2", in: data)
        try Self.put("9999.1", in: data)
        try Self.put("9999.7", in: data)
        // Folders that are not games of ours: no engine.json, a wrong one, a staging folder, another name.
        try fm.createDirectory(at: data.appending(path: "Engine/9990.1/GJ Materia.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: data.appending(path: "Engine/9990.2"), withIntermediateDirectories: true)
        try Data(#"{"recipeVersion":"1.1","exeSHA1":"a","built":"2030-01-01T00:00:00Z"}"#.utf8).write(to: data.appending(path: "Engine/9990.2/engine.json"))
        try fm.createDirectory(at: data.appending(path: "Engine/.staging-1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: data.appending(path: "Engine/notes"), withIntermediateDirectories: true)
        // No game of the current version: nothing goes.
        #expect(EngineUpgrade.removeObsolete(in: data, keeping: "9999.3").removed.isEmpty)
        // 9998.2 has a game running from it.
        let program = EngineInfo.app(in: data, version: "9998.2").appending(path: "Contents/MacOS/GJ Materia")
        let process = Process()
        process.executableURL = program
        try process.run()
        defer { process.terminate() }
        let identity = try #require(ProcessIdentity.read(pid: process.processIdentifier))
        #expect(identity.executable.hasSuffix("9998.2/GJ Materia.app/Contents/MacOS/GJ Materia"))
        let home = data.appending(path: "Profiles/p1")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try RunRecord(identity: identity, profileID: UUID()).save(in: home)
        let first = EngineUpgrade.removeObsolete(in: data, keeping: "9999.1")
        #expect(first.removed == ["9998.1"] && first.waiting == ["9998.2"])
        #expect(fm.fileExists(atPath: EngineInfo.app(in: data, version: "9998.2").path))
        for name in ["9999.1", "9999.7", "9990.1", "9990.2", ".staging-1", "notes"] {
            #expect(fm.fileExists(atPath: data.appending(path: "Engine/\(name)").path), "\(name)")
        }
        // The game ends: the next call (the next launch) removes it.
        process.terminate()
        process.waitUntilExit()
        #expect(EngineUpgrade.removeObsolete(in: data, keeping: "9999.1").removed == ["9998.2"])
        #expect(try fm.contentsOfDirectory(atPath: data.appending(path: "Engine").path).sorted()
            == [".staging-1", "9990.1", "9990.2", "9999.1", "9999.7", "notes"])
    }

    @Test("A link inside an old game is removed as a link, and what it points at stays")
    func linkStays() throws {
        let data = try Self.temporary()
        let outside = try Self.temporary()
        try "mine".write(to: outside.appending(path: "ff7.txt"), atomically: true, encoding: .utf8)
        try Self.put("9998.1", in: data)
        try Self.put("9999.1", in: data)
        try FileManager.default.createSymbolicLink(at: EngineInfo.folder(in: data, version: "9998.1").appending(path: "link"), withDestinationURL: outside)
        #expect(EngineUpgrade.removeObsolete(in: data, keeping: "9999.1").removed == ["9998.1"])
        #expect(try String(contentsOf: outside.appending(path: "ff7.txt"), encoding: .utf8) == "mine")
    }

    @Test("The next Play puts the new game's files in a profile and leaves its saves, mods and settings alone")
    func profileGetsNewFiles() throws {
        var w = try EngineLaunchTests.world()
        var profile = w.profile
        profile.musicVolume = 40
        profile.fullScreen = false
        let first = try EngineLaunch.prepare(engineApp: w.app, engine: w.engine, source: w.source, profile: profile, data: w.data)
        let fm = FileManager.default
        let files = [(first.game.appending(path: "save/save00.ff7"), "SAVE"), (first.home.appending(path: "savestates/s.state"), "STATE"),
                     (first.home.appending(path: "mods/extra/readme.txt"), "MOD")]
        for (file, text) in files {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let stable = ["save", "savestates", "mods/extra"].flatMap { EngineLaunchTests.listing(first.home.appending(path: $0)) }
            + EngineLaunchTests.listing(first.game.appending(path: "save"))
        let profileXML = try Data(contentsOf: first.home.appending(path: "mods/profile.xml"))
        // A newer game: another template and shaders, built later, from a newer recipe.
        let resources = w.app.appending(path: "Contents/Resources/ffnx")
        try (EngineLaunchTests.template + "new_setting = 1\n").write(to: resources.appending(path: "FFNx.toml"), atomically: true, encoding: .utf8)
        try "music 2".write(to: resources.appending(path: "FFNx.music.toml"), atomically: true, encoding: .utf8)
        try "v2".write(to: resources.appending(path: "shaders/a.sc"), atomically: true, encoding: .utf8)
        try "v2".write(to: resources.appending(path: "shaders/b.sc"), atomically: true, encoding: .utf8)
        w.engine = EngineInfo(recipeVersion: "9999.2", exeSHA1: w.engine.exeSHA1, built: Date(timeIntervalSince1970: 1_900_000_000))
        let second = try EngineLaunch.prepare(engineApp: w.app, engine: w.engine, source: w.source, profile: profile, data: w.data)
        #expect(try String(contentsOf: second.game.appending(path: "FFNx.music.toml"), encoding: .utf8) == "music 2")
        #expect(try String(contentsOf: second.game.appending(path: "shaders/b.sc"), encoding: .utf8) == "v2")
        let config = try String(contentsOf: second.game.appending(path: "FFNx.toml"), encoding: .utf8)
        #expect(config.contains("new_setting = 1"))
        #expect(config.contains("external_music_volume = 40") && config.contains("fullscreen = false"))
        for (file, text) in files { #expect(try String(contentsOf: file, encoding: .utf8) == text) }
        let after = ["save", "savestates", "mods/extra"].flatMap { EngineLaunchTests.listing(second.home.appending(path: $0)) }
            + EngineLaunchTests.listing(second.game.appending(path: "save"))
        #expect(after == stable)
        #expect(try Data(contentsOf: second.home.appending(path: "mods/profile.xml")) == profileXML)
        #expect(try String(contentsOf: second.game.appending(path: ".engine-stamp"), encoding: .utf8).hasPrefix("9999.2"))
    }
}
