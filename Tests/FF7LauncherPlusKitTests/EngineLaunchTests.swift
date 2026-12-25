import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("EngineLaunch")
struct EngineLaunchTests {
    struct World {
        var root: URL
        var data: URL
        var install: URL
        var app: URL
        var source: GameSource
        var engine: EngineInfo
        var profile: Profile
    }

    static let template = """
    # FFNx
    #[FULLSCREEN]
    fullscreen = true
    aspect_ratio = 0
    show_version = true
    show_renderer_backend = true
    show_fps = true
    ff7_fps_limiter = 1
    enable_uncrop = false
    internal_resolution_scale = 0
    enable_vsync = false
    external_music_volume = -1
    external_sfx_volume = -1
    enable_steam_achievements = true
    game_language = 0
    other = "keep # me"

    """

    static func world(languages: [Profile.GameLanguage] = [.en, .fr], built: Double = 1_800_000_000) throws -> World {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "ff7-launch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let install = root.appending(path: "Steam/FF7", directoryHint: .isDirectory)
        try FF7Fixture.install(at: install, languages: languages)
        let data = root.appending(path: "data", directoryHint: .isDirectory)
        // A window.bin in each language of the copy.
        for language in languages {
            let kernel = install.appending(path: "ff7/workingdir/data/lang-\(language.rawValue)/kernel")
            try fm.createDirectory(at: kernel, withIntermediateDirectories: true)
            try FontFixTests.windowBin(widths: FontFixTests.widths).write(to: kernel.appending(path: "window.bin"))
        }
        let app = root.appending(path: "GJ Materia.app", directoryHint: .isDirectory)
        let macOS = app.appending(path: "Contents/MacOS")
        let resources = app.appending(path: "Contents/Resources")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources.appending(path: "ffnx/shaders"), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: macOS.appending(path: "GJ Materia"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: macOS.appending(path: "GJ Materia").path)
        try template.write(to: resources.appending(path: "ffnx/FFNx.toml"), atomically: true, encoding: .utf8)
        try "music".write(to: resources.appending(path: "ffnx/FFNx.music.toml"), atomically: true, encoding: .utf8)
        try "v".write(to: resources.appending(path: "ffnx/shaders/a.sc"), atomically: true, encoding: .utf8)
        try "var".write(to: resources.appending(path: "7thHeaven.var"), atomically: true, encoding: .utf8)
        let sha = FF7Fixture.sha1(of: FF7Fixture.exe())
        return World(root: root, data: data, install: install, app: app,
                     source: GameSource(folderPath: install.path, found: .chosen, exeSHA1: sha, languages: languages),
                     engine: EngineInfo(recipeVersion: "9999.1", exeSHA1: sha, built: Date(timeIntervalSince1970: built)),
                     profile: Profile(name: "My Game"))
    }

    static func listing(_ folder: URL) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL] ?? []
        return items.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return "\(url.path) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(values?.fileSize ?? -1)"
        }.sorted()
    }

    func prepare(_ w: World, profile: Profile? = nil, test: [String: String] = [:]) throws -> EngineLaunch.Prepared {
        try EngineLaunch.prepare(engineApp: w.app, engine: w.engine, source: w.source, profile: profile ?? w.profile, data: w.data, test: test)
    }

    @Test("The profile's folders, exe, link, settings, mod list and font fix are made; your copy is not touched")
    func layout() throws {
        let w = try Self.world()
        let before = Self.listing(w.install)
        let p = try prepare(w)
        let fm = FileManager.default
        #expect(p.home.path == w.data.appending(path: "Profiles/\(w.profile.id.uuidString)").path)
        #expect(fm.contents(atPath: p.game.appending(path: "ff7_en.exe").path) == FF7Fixture.exe())
        #expect(try fm.destinationOfSymbolicLink(atPath: p.game.appending(path: "data").path) == w.install.appending(path: "ff7/workingdir/data").path)
        for name in ["save", "shaders"] { #expect(fm.fileExists(atPath: p.game.appending(path: name).path)) }
        for name in ["savestates", "icloud", "mods/fixes/data/lang-en/kernel", "mods/fixes/data/lang-fr/kernel"] {
            #expect(fm.fileExists(atPath: p.home.appending(path: name).path), "\(name)")
        }
        #expect(!fm.fileExists(atPath: p.home.appending(path: "mods/fixes/data/lang-de").path))
        #expect(fm.fileExists(atPath: p.game.appending(path: "FFNx.music.toml").path))
        #expect(try String(contentsOf: p.home.appending(path: "mods/7thHeaven.var"), encoding: .utf8) == "var")
        let fixed = try #require(fm.contents(atPath: p.home.appending(path: "mods/fixes/data/lang-en/kernel/window.bin").path))
        #expect(fixed == FontFix.fix(FontFixTests.windowBin(widths: FontFixTests.widths)))
        #expect(Self.listing(w.install) == before)
        #expect(FileManager.default.isReadableFile(atPath: p.executable.path))
    }

    @Test("FFNx.toml has the keys we set and the rest of the template as it was")
    func config() throws {
        let w = try Self.world()
        var profile = w.profile
        profile.gameLanguage = .fr
        let p = try prepare(w, profile: profile)
        let text = try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8)
        let expected = Self.template
            .replacingOccurrences(of: "fullscreen = true", with: "fullscreen = false")
            .replacingOccurrences(of: "aspect_ratio = 0", with: "aspect_ratio = 2")
            .replacingOccurrences(of: "show_version = true", with: "show_version = false")
            .replacingOccurrences(of: "show_renderer_backend = true", with: "show_renderer_backend = false")
            .replacingOccurrences(of: "show_fps = true", with: "show_fps = false")
            .replacingOccurrences(of: "ff7_fps_limiter = 1", with: "ff7_fps_limiter = 3")
            .replacingOccurrences(of: "enable_uncrop = false", with: "enable_uncrop = true")
            .replacingOccurrences(of: "enable_vsync = false", with: "enable_vsync = true")
            .replacingOccurrences(of: "external_music_volume = -1", with: "external_music_volume = 100")
            .replacingOccurrences(of: "external_sfx_volume = -1", with: "external_sfx_volume = 100")
            .replacingOccurrences(of: "enable_steam_achievements = true", with: "enable_steam_achievements = false")
            .replacingOccurrences(of: "game_language = 0", with: "game_language = 2")
        #expect(text == expected)
    }

    @Test("A mod's FFNxConfig applies only while it is on and its option holds, lowest first, and never over the player's own choice")
    func modConfig() async throws {
        let w = try Self.world()
        let toml = w.app.appending(path: "Contents/Resources/ffnx/FFNx.toml")
        try (Self.template + "hext_patching_path = \"mods/Hext\"\ninternal_scale_x = 1\nshow_fps_extra = 1\n").write(to: toml, atomically: true, encoding: .utf8)
        let downloads = w.root.appending(path: "dl", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        func add(_ name: String, _ id: String, _ extra: String) async throws -> String {
            let file = downloads.appending(path: "\(name).iro")
            try Fixtures.iro([("mod.xml", Fixtures.modXML(id: id, name: name, extra: extra))]).write(to: file)
            return try await ModAdder.add(file, to: w.data).added[0].record.id
        }
        let ids = "aaaaaaaa-0000-0000-0000-00000000000"
        let low = try await add("Low", ids + "1", "<ConfigOption><Name>Big</Name><ID>Big</ID><Type>Bool</Type><Default>0</Default></ConfigOption><FFNxConfig><hext_patching_path>null</hext_patching_path><internal_scale_x big='1'>4</internal_scale_x><fullscreen>true</fullscreen><aspect_ratio>3</aspect_ratio><show_fps_extra>2</show_fps_extra><enable_vsync>true</enable_vsync><not_a_key>1</not_a_key><internal_resolution_scale>9</internal_resolution_scale></FFNxConfig>")
        let top = try await add("Top", ids + "2", "<FFNxConfig><show_fps_extra>7</show_fps_extra><hext_patching_path>../outside</hext_patching_path></FFNxConfig>")
        var profile = w.profile
        profile.mods = [.init(modID: top), .init(modID: low)]
        func config(_ profile: Profile) throws -> String {
            let p = try EngineLaunch.prepare(engineApp: w.app, engine: w.engine, source: w.source, profile: profile, data: w.data)
            return try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8)
        }
        var text = try config(profile)
        #expect(text.contains("hext_patching_path = \"null\""))            // null stays the text, quoted, as GJ Materia's launcher writes it
        #expect(text.contains("show_fps_extra = 7"))                        // the top mod wins
        #expect(text.contains("internal_scale_x = 1"))                       // its option isn't on yet
        #expect(text.contains("fullscreen = false") && text.contains("aspect_ratio = 2"))   // the player's and the window's keys
        #expect(text.contains("enable_vsync = true"))                        // not an explicit choice of the player
        #expect(text.contains("internal_resolution_scale = 9"))              // resolution is Automatic, so a mod may set it
        #expect(!text.contains("not_a_key") && !text.contains("outside"))
        profile.mods[1].optionValues = ["BIG": 1]
        text = try config(profile)
        #expect(text.contains("internal_scale_x = 4"))
        profile.resolutionScale = 2
        #expect(try config(profile).contains("internal_resolution_scale = 2"))
        profile.mods[1].isOn = false
        text = try config(profile)
        #expect(text.contains("hext_patching_path = \"mods/Hext\"") && text.contains("internal_scale_x = 1"))
    }

    @Test("Controls: keymap.txt only for changed keys and removed when they are standard; boosters.txt gets the rumble line and keeps the rest")
    func controls() throws {
        let w = try Self.world()
        var profile = w.profile
        var p = try prepare(w, profile: profile)
        let keymap = p.home.appending(path: "keymap.txt"), boosters = p.home.appending(path: "boosters.txt")
        #expect(!FileManager.default.fileExists(atPath: keymap.path))
        #expect(try String(contentsOf: boosters, encoding: .utf8) == "rumble=0\n")
        profile.keyMap.assign(0, to: .ok)
        profile.rumble = .strong
        try "speed=3\n".write(to: boosters, atomically: true, encoding: .utf8)
        p = try prepare(w, profile: profile)
        #expect(KeyMap.parse(try String(contentsOf: keymap, encoding: .utf8)) == profile.keyMap)
        #expect(try String(contentsOf: boosters, encoding: .utf8) == "speed=3\nrumble=2\n")
        profile.keyMap.reset()
        _ = try prepare(w, profile: profile)
        #expect(!FileManager.default.fileExists(atPath: keymap.path))
    }

    @Test("Display and sound settings change only their own keys; a volume out of range is clamped")
    func settings() throws {
        let w = try Self.world()
        var profile = w.profile
        profile.shape = .fourThree
        profile.resolutionScale = 3
        profile.frameRate = .battles30
        profile.musicVolume = 40
        profile.effectsVolume = 0
        var p = try prepare(w, profile: profile)
        var text = try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8)
        let expected = Self.template
            .replacingOccurrences(of: "fullscreen = true", with: "fullscreen = false")
            .replacingOccurrences(of: "show_version = true", with: "show_version = false")
            .replacingOccurrences(of: "show_renderer_backend = true", with: "show_renderer_backend = false")
            .replacingOccurrences(of: "show_fps = true", with: "show_fps = false")
            .replacingOccurrences(of: "ff7_fps_limiter = 1", with: "ff7_fps_limiter = 2")
            .replacingOccurrences(of: "internal_resolution_scale = 0", with: "internal_resolution_scale = 3")
            .replacingOccurrences(of: "enable_vsync = false", with: "enable_vsync = true")
            .replacingOccurrences(of: "external_music_volume = -1", with: "external_music_volume = 40")
            .replacingOccurrences(of: "external_sfx_volume = -1", with: "external_sfx_volume = 0")
            .replacingOccurrences(of: "enable_steam_achievements = true", with: "enable_steam_achievements = false")
            .replacingOccurrences(of: "game_language = 0", with: "game_language = 1")
        #expect(text == expected)
        #expect(p.environment["FF7_ASPECT"] == "0")
        for (shape, aspect, uncrop) in [(Profile.Shape.sixteenNine, "2", "true"), (.sixteenTen, "3", "true"), (.twentyOneNine, "4", "true")] {
            profile.shape = shape
            p = try prepare(w, profile: profile)
            text = try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8)
            #expect(text.contains("aspect_ratio = \(aspect)\n") && text.contains("enable_uncrop = \(uncrop)\n"))
            #expect(p.environment["FF7_ASPECT"] == aspect)
        }
        profile.musicVolume = 250
        profile.effectsVolume = -9
        profile.resolutionScale = 99
        _ = try prepare(w, profile: profile)
        text = try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8)
        #expect(text.contains("external_music_volume = 100\n") && text.contains("external_sfx_volume = 0\n") && text.contains("internal_resolution_scale = 4\n"))
    }

    @Test("The language is the profile's when the copy has it, else English")
    func language() throws {
        let w = try Self.world(languages: [.en, .fr])
        var profile = w.profile
        profile.gameLanguage = .de
        let p = try prepare(w, profile: profile)
        #expect(try String(contentsOf: p.game.appending(path: "FFNx.toml"), encoding: .utf8).contains("game_language = 1"))
        #expect(try String(contentsOf: p.home.appending(path: "mods/profile.xml"), encoding: .utf8).contains("Language=\"en\""))
        #expect(EngineLaunch.language(of: Profile(name: "x", gameLanguage: .fr), in: w.source) == .fr)
    }

    @Test("Saves and savestates are never touched, and a second Play changes nothing that was already right")
    func savesStay() throws {
        let w = try Self.world()
        let p = try prepare(w)
        let save = p.game.appending(path: "save/ff7slot1.ff7")
        let state = p.home.appending(path: "savestates/one.state")
        try "SAVE".write(to: save, atomically: true, encoding: .utf8)
        try "STATE".write(to: state, atomically: true, encoding: .utf8)
        let before = Self.listing(p.home)
        _ = try prepare(w)
        #expect(Self.listing(p.home) == before)
        #expect(try String(contentsOf: save, encoding: .utf8) == "SAVE")
        #expect(try String(contentsOf: state, encoding: .utf8) == "STATE")
    }

    @Test("The exe copy is made again when it differs; a link that points elsewhere is replaced")
    func refresh() throws {
        let w = try Self.world()
        let p = try prepare(w)
        let fm = FileManager.default
        try Data("old".utf8).write(to: p.game.appending(path: "ff7_en.exe"))
        let elsewhere = w.root.appending(path: "elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.removeItem(at: p.game.appending(path: "data"))
        try fm.createSymbolicLink(at: p.game.appending(path: "data"), withDestinationURL: elsewhere)
        _ = try prepare(w)
        #expect(fm.contents(atPath: p.game.appending(path: "ff7_en.exe").path) == FF7Fixture.exe())
        #expect(try fm.destinationOfSymbolicLink(atPath: p.game.appending(path: "data").path) == w.install.appending(path: "ff7/workingdir/data").path)
        #expect(fm.fileExists(atPath: elsewhere.path))
    }

    @Test("A real folder where the link goes is refused and left alone")
    func realFolder() throws {
        let w = try Self.world()
        let game = EngineLaunch.home(for: w.profile, in: w.data).appending(path: "game")
        try FileManager.default.createDirectory(at: game.appending(path: "data"), withIntermediateDirectories: true)
        try "mine".write(to: game.appending(path: "data/file"), atomically: true, encoding: .utf8)
        #expect(throws: EngineLaunch.Failure.dataIsNotALink(game.appending(path: "data").path)) { try prepare(w) }
        #expect(try String(contentsOf: game.appending(path: "data/file"), encoding: .utf8) == "mine")
    }

    @Test("The engine's files are copied again when its recipe or build date changes, and not before")
    func resourcesRefresh() throws {
        var w = try Self.world()
        let p = try prepare(w)
        let stray = p.game.appending(path: "shaders/stray.txt")
        try "x".write(to: stray, atomically: true, encoding: .utf8)
        _ = try prepare(w)
        #expect(FileManager.default.fileExists(atPath: stray.path))
        w.engine.built = Date(timeIntervalSince1970: 1_900_000_000)
        _ = try prepare(w)
        #expect(!FileManager.default.fileExists(atPath: stray.path))
        #expect(FileManager.default.fileExists(atPath: p.game.appending(path: "shaders/a.sc").path))
        try "x".write(to: stray, atomically: true, encoding: .utf8)
        w.engine.recipeVersion = "9999.2"
        _ = try prepare(w)
        #expect(!FileManager.default.fileExists(atPath: stray.path))
    }

    @Test("A drive that is gone, a changed exe and a missing engine are named before anything starts")
    func problems() throws {
        let w = try Self.world()
        // The data folder is gone.
        try FileManager.default.removeItem(at: w.install.appending(path: "ff7/workingdir/data"))
        #expect(EngineLaunch.problem(with: w.source) == .dataMissing(w.install.appending(path: "ff7/workingdir/data").path))
        #expect(throws: EngineLaunch.Failure.self) { try prepare(w) }
        #expect(!FileManager.default.fileExists(atPath: w.data.path))
        // The whole copy is gone.
        let gone = GameSource(folderPath: w.root.appending(path: "unplugged").path, found: .chosen)
        #expect(EngineLaunch.problem(with: gone) == .installMissing(gone.folderPath))
        // Another exe.
        let w2 = try Self.world()
        var other = w2.engine
        other.exeSHA1 = String(repeating: "0", count: 40)
        #expect(throws: EngineLaunch.Failure.copyChanged) {
            try EngineLaunch.prepare(engineApp: w2.app, engine: other, source: w2.source, profile: w2.profile, data: w2.data)
        }
        // No engine.
        #expect(throws: EngineLaunch.Failure.engineMissing) {
            try EngineLaunch.prepare(engineApp: w2.root.appending(path: "none.app"), engine: w2.engine, source: w2.source, profile: w2.profile, data: w2.data)
        }
    }

    @Test("The game's environment is ours and a few of the system's, with no FF7_ variable from outside")
    func environment() throws {
        let w = try Self.world()
        let p = try prepare(w, test: ["FF7_QUICKBOOT": "newgame", "FF7_GAME_DIR": "/elsewhere", "FF7_ICLOUD_DRIVE": "/real", "OTHER": "x"])
        let system = ["HOME": "/Users/x", "TMPDIR": "/tmp/x/", "LANG": "fr_CA.UTF-8", "USER": "x", "FF7_HOME": "/outside", "SECRET": "s", "FF7_FULLSCREEN": "1"]
        let env = EngineLaunch.environment(home: p.home, game: p.game, fullScreen: false, test: ["FF7_QUICKBOOT": "newgame", "FF7_GAME_DIR": "/elsewhere", "OTHER": "x"], system: system)
        #expect(Set(env.keys) == ["FF7_GAME_DIR", "FF7_HOME", "FF7_ICLOUD_DRIVE", "FF7_NO_LAUNCHER", "FF7_ASPECT", "FF7_QUICKBOOT",
                                  "HOME", "TMPDIR", "LANG", "USER", "PATH"])
        #expect(env["FF7_GAME_DIR"] == p.game.path && env["FF7_HOME"] == p.home.path)
        #expect(env["FF7_ICLOUD_DRIVE"] == p.home.appending(path: "icloud").path)
        #expect(env["FF7_NO_LAUNCHER"] == "1" && env["FF7_ASPECT"] == "2" && env["FF7_FULLSCREEN"] == nil)
        #expect(env["HOME"] == "/Users/x" && env["LANG"] == "fr_CA.UTF-8" && env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        let full = EngineLaunch.environment(home: p.home, game: p.game, fullScreen: true, system: system)
        #expect(full["FF7_FULLSCREEN"] == "1")
        #expect(p.environment["FF7_GAME_DIR"] == p.game.path)
        #expect(p.environment["FF7_QUICKBOOT"] == "newgame")
        #expect(p.environment["OTHER"] == nil)
        // FF7_ICLOUD_DRIVE is inside the profile's folder, always.
        #expect(p.environment["FF7_ICLOUD_DRIVE"]!.hasPrefix(w.data.path))
    }
}

@Suite("Running a game")
struct GameProcessTests {
    static func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        return process
    }

    @Test("A process is the one we recorded only while its program and start time match")
    func identity() throws {
        let process = try Self.sleeper()
        defer { process.terminate() }
        let identity = try #require(ProcessIdentity.read(pid: process.processIdentifier))
        #expect(identity.executable.hasSuffix("/sleep"))
        #expect(identity.isRunning)
        // A recycled process id: same id, another start time or program.
        var later = identity
        later.started += 5
        #expect(!later.isRunning)
        var other = identity
        other.executable = "/usr/bin/true"
        #expect(!other.isRunning)
        process.terminate()
        process.waitUntilExit()
        #expect(!identity.isRunning)
        #expect(ProcessIdentity.read(pid: 0) == nil && ProcessIdentity.read(pid: -4) == nil)
    }

    @Test("The record survives a restart, and play time leaves out time before it")
    func record() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ff7-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let id = ProcessIdentity(pid: 123, executable: "/x/y", started: 1_800_000_000.25)
        let record = RunRecord(identity: id, profileID: UUID(), launched: Date(timeIntervalSince1970: 1_800_000_000), uptimeStart: 5_000_000_000)
        try record.save(in: home)
        #expect(RunRecord.load(in: home) == record)
        #expect(record.playSeconds(now: 65_000_000_000) == 60)
        #expect(record.playSeconds(now: 1) == 0)
        RunRecord.remove(in: home)
        #expect(RunRecord.load(in: home) == nil)
    }

    @Test("Running games are found by their records, and a recycled id is not one")
    func running() throws {
        let data = FileManager.default.temporaryDirectory.appending(path: "ff7-run-\(UUID().uuidString)")
        let process = try Self.sleeper()
        defer { process.terminate() }
        let identity = try #require(ProcessIdentity.read(pid: process.processIdentifier))
        let live = data.appending(path: "Profiles/live"), stale = data.appending(path: "Profiles/stale")
        for home in [live, stale] { try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true) }
        try RunRecord(identity: identity, profileID: UUID()).save(in: live)
        var recycled = identity
        recycled.started -= 100
        try RunRecord(identity: recycled, profileID: UUID()).save(in: stale)
        let found = EngineLaunch.runningGames(in: data)
        #expect(found.map(\.home.lastPathComponent) == ["live"])
    }

    @Test("Stop still sends SIGTERM before SIGKILL when the Mac stalls past both delays")
    func stoppingAfterAStall() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ff7-stall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let process = try Self.sleeper()
        defer { process.terminate() }
        let identity = try #require(ProcessIdentity.read(pid: process.processIdentifier))
        let log = Log()
        // One poll outlasts both delays, as it does when the Mac is too busy to run the loop.
        let timing = GameStop.Timing(termAfter: .milliseconds(50), killAfter: .milliseconds(100), poll: .milliseconds(400))
        let ended = await GameStop.stop(RunRecord(identity: identity, profileID: UUID()), home: home, timing: timing,
                                        terminate: { _ in log.add("terminate") },
                                        signal: { pid, signal in
                                            log.add("signal \(signal)")
                                            if signal == SIGKILL { kill(pid, SIGKILL) }
                                        })
        #expect(ended)
        #expect(Array(log.items.prefix(3)) == ["terminate", "signal \(SIGTERM)", "signal \(SIGKILL)"])
    }

    @Test("Stop asks politely, then SIGTERM, then SIGKILL, and only for the process in the record")
    func stopping() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ff7-stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let process = try Self.sleeper()
        defer { process.terminate() }
        let identity = try #require(ProcessIdentity.read(pid: process.processIdentifier))
        let record = RunRecord(identity: identity, profileID: UUID())
        let log = Log()
        let timing = GameStop.Timing(termAfter: .milliseconds(200), killAfter: .seconds(2), poll: .milliseconds(20))
        // A game that ignores the polite quit and SIGTERM, which we fake by not sending them, dies of SIGKILL.
        let ended = await GameStop.stop(record, home: home, timing: timing,
                                       terminate: { pid in log.add("terminate \(pid)") },
                                       signal: { pid, signal in
                                           log.add("signal \(signal)")
                                           if signal == SIGKILL { kill(pid, SIGKILL) }
                                       })
        process.waitUntilExit()
        #expect(ended)
        #expect(log.items == ["terminate \(identity.pid)", "signal \(SIGTERM)", "signal \(SIGKILL)"] || log.items.first == "terminate \(identity.pid)")
        #expect(log.items.contains("signal \(SIGTERM)") && log.items.last == "signal \(SIGKILL)")
        #expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
        #expect(RunRecord.load(in: home)?.stopRequested == true)

        // A recorded process that is no longer there (or was recycled): nothing is sent.
        let other = try Self.sleeper()
        defer { other.terminate() }
        var wrong = try #require(ProcessIdentity.read(pid: other.processIdentifier))
        wrong.started -= 50
        let quiet = Log()
        let result = await GameStop.stop(RunRecord(identity: wrong, profileID: UUID()), home: home, timing: timing,
                                         terminate: { _ in quiet.add("terminate") }, signal: { _, _ in quiet.add("signal") })
        #expect(result && quiet.items.isEmpty)
        #expect(ProcessIdentity.read(pid: other.processIdentifier)?.isRunning == false || other.isRunning)
        #expect(other.isRunning)
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ text: String) { lock.lock(); list.append(text); lock.unlock() }
        var items: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    @Test("A run that ends by a signal we didn't send, a bad status or too soon is unexpected; a quit is not")
    func classify() {
        let clean = "[ff7] game exited (0)\n[ff7] game finished with 0\n"
        #expect(RunEnding.classify(status: 0, signal: nil, stopRequested: false, seconds: 600, log: clean) == .normal)
        #expect(RunEnding.classify(status: 0, signal: nil, stopRequested: false, seconds: 3, log: clean) == .normal)
        #expect(RunEnding.classify(status: 0, signal: nil, stopRequested: false, seconds: 600, log: "") == .normal)
        #expect(RunEnding.classify(status: 0, signal: nil, stopRequested: false, seconds: 3, log: "[mods] 0") == .unexpected(.tooQuick))
        #expect(RunEnding.classify(status: 1, signal: nil, stopRequested: false, seconds: 600, log: clean) == .unexpected(.status(1)))
        #expect(RunEnding.classify(status: nil, signal: SIGKILL, stopRequested: false, seconds: 600, log: clean) == .unexpected(.signal(SIGKILL)))
        #expect(RunEnding.classify(status: nil, signal: SIGSEGV, stopRequested: false, seconds: 5, log: "") == .unexpected(.signal(SIGSEGV)))
        #expect(RunEnding.classify(status: nil, signal: SIGTERM, stopRequested: true, seconds: 5, log: "") == .stopped)
        // A game we found again after a restart: its log has to say it finished.
        #expect(RunEnding.classify(status: nil, signal: nil, stopRequested: false, seconds: 600, log: "[ff7] frame") == .unexpected(.noCleanExit))
        #expect(RunEnding.classify(status: nil, signal: nil, stopRequested: false, seconds: 600, log: clean) == .normal)
        #expect(RunEnding.classify(status: nil, signal: nil, stopRequested: true, seconds: 600, log: "") == .stopped)
    }
}
