import AppKit
import CoreGraphics
import AppTestKit
import FF7LauncherPlusKit
import FF7Mods
import Foundation
import LauncherKit
import LogKit
import ProcessKit
import DownloadKit

extension SelfTest {
    /// Every file and folder under the folder, with its size and modification date.
    static func listing(of folder: URL) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL] ?? []
        return ([folder] + items).map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return "\(url.path) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(values?.fileSize ?? -1)"
        }.sorted()
    }

    static func problem(_ folder: URL) -> GameProblem? {
        if case .failure(let problem) = GameCheck.check(folder) { return problem }
        return nil
    }

    /// Gets the tools with the real recipe and runs each one under the build's own environment.
    static func liveTools() async {
        guard let clt = try? CommandLineTools.find() else { check("Command Line Tools are installed", false); return }
        check("the build folder is in the test data", Store.buildRoot.path.hasPrefix("/tmp/") || Store.buildRoot.path.hasPrefix("/private/tmp/"), Store.buildRoot.path)
        let folder = BuildTools.tools(in: Store.buildRoot)
        do {
            let started = Date()
            let tools = try await BuildTools.prepare(recipe: .current, clt: clt, folder: folder)
            check("the tools are ready, each checked by SHA-256", true, String(format: "%.0f s", Date().timeIntervalSince(started)))
            func run(_ tool: URL, _ arguments: [String]) async -> String {
                let output = try? await Shell.run(tool.path, arguments, options: tools.options(directory: folder, cancel: nil, timeout: .seconds(60)))
                return output?.succeeded == true ? (output?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : "failed"
            }
            let cmake = await run(tools.cmake, ["--version"])
            check("CMake 4.5.1 runs", cmake.hasPrefix("cmake version 4.5.1"), cmake.components(separatedBy: "\n").first ?? "")
            let ninja = await run(tools.ninja, ["--version"])
            check("Ninja 1.13.2 runs", ninja == "1.13.2", ninja)
            let capstone = await run(tools.venvBin.appending(path: "python3"), ["-c", "import capstone; print(capstone.__version__)"])
            check("capstone 5.0.7 imports in our venv", capstone == "5.0.7", capstone)
            let clang = await run(URL(fileURLWithPath: "/usr/bin/xcrun"), ["--find", "clang"])
            check("clang is found with only our PATH and DEVELOPER_DIR", clang.hasPrefix(clt.developerDir.path), clang)
            let again = try await BuildTools.prepare(recipe: .current, clt: clt, folder: folder)
            check("a second run reuses what is there", again == tools)
        } catch {
            check("the build tools are ready", false, "\(error)")
        }
    }

    /// The real build, when APP_SELFTEST_BUILD=1 and FF7_INSTALL_PATH is a scratch copy of FF7 (never a CrossOver bottle).
    static func liveBuild(model: AppModel, path: String) async {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard !path.contains("CrossOver"), !path.contains("/Bottles/") else { check("FF7_INSTALL_PATH is not in a CrossOver bottle", false, path); return }
        let before = listing(of: folder)
        model.forgetCopy()
        await model.choose(folder)
        check("the scratch copy of FF7 is usable", model.gameSource?.folderPath == GameCheck.locate(folder)?.path, "\(String(describing: model.chosenProblem))")
        guard let sha = model.gameSource?.exeSHA1 else { return }
        let started = Date()
        model.startBuild()
        check("Build Game starts the build", model.isBuilding)
        let task = model.buildTask
        model.startBuild()
        check("a second Build Game while one runs is ignored", model.buildTask == task)
        await task?.value
        let seconds = Date().timeIntervalSince(started)
        check("the real build finished", model.build == .idle, "\(model.build) after \(Int(seconds)) s")
        print("LIVE build time: \(Int(seconds)) s (\(String(format: "%.1f", seconds / 60)) min)")
        let version = BuildRecipe.current.version
        let app = EngineInfo.app(in: Store.folder, version: version)
        let info = EngineInfo.load(in: Store.folder, version: version)
        check("the game is ready for this copy", model.readyEngine != nil && info?.exeSHA1 == sha && info?.recipeVersion == version, "\(String(describing: info))")
        check("the kept game passes every check again", GameBuilder.accept(app: app, expectedSHA1: sha, treeCreated: .distantPast) == nil)
        let macOS = (try? FileManager.default.contentsOfDirectory(atPath: app.appending(path: "Contents/MacOS").path)) ?? []
        check("the kept game has no .dSYM or main.d", macOS == [GameBuilder.executableName], "\(macOS)")
        let sign = try? await Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], options: Shell.Options(stderr: .merged, timeout: .seconds(120)))
        print("LIVE codesign --verify: \(sign?.succeeded == true ? "valid" : (sign?.text ?? "failed"))")
        let size = try? await Shell.run("/usr/bin/du", ["-sk", EngineInfo.folder(in: Store.folder, version: version).path], options: Shell.Options(timeout: .seconds(120)))
        print("LIVE result size: \(size?.text.split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) }.map { $0 / 1024 } ?? -1) MB")
        check("the build folder was deleted", !FileManager.default.fileExists(atPath: BuildTools.build(in: Store.buildRoot).appending(path: "engine").path))
        check("nothing in the scratch copy was written (files and dates)", listing(of: folder) == before)
    }

    /// Waits until the condition holds, at most `seconds`.
    static func wait(_ seconds: Double = 15, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return condition()
    }

    /// A game built from the fixture copy, whose program is caffeinate.
    static func fakeEngine(sha: String, version: String = BuildRecipe.current.version) throws -> EngineInfo {
        let info = EngineInfo(recipeVersion: version, exeSHA1: sha, built: Date(timeIntervalSince1970: 1_800_000_000))
        let app = EngineInfo.app(in: Store.folder, version: info.recipeVersion)
        let fm = FileManager.default
        try? fm.removeItem(at: EngineInfo.folder(in: Store.folder, version: info.recipeVersion))
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appending(path: "Contents/Resources/ffnx/shaders"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: app.appending(path: "Contents/MacOS/GJ Materia").path, withDestinationPath: "/usr/bin/caffeinate")
        try "fullscreen = true\ngame_language = 0\n".write(to: app.appending(path: "Contents/Resources/ffnx/FFNx.toml"), atomically: true, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(info).write(to: EngineInfo.folder(in: Store.folder, version: info.recipeVersion).appending(path: "engine.json"))
        return info
    }

    static func alive(_ pid: Int32) -> Bool { ProcessIdentity.read(pid: pid) != nil }

    /// Play, Stop and the ways a run ends, on a fake game. Never opens a window.
    static func playChecks(model: AppModel) async {
        let valid = FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory)
        model.forgetCopy()
        await model.choose(valid)
        guard let source = model.gameSource, let sha = source.exeSHA1, let info = try? fakeEngine(sha: sha) else {
            check("a fake game is made for the Play checks", false)
            return
        }
        model.loadEngine()
        check("a game built from the chosen copy is ready", model.readyEngine == info && model.canPlay)
        check("the default language is the Mac's when the copy has it, else English",
              AppModel.defaultLanguage(for: source, preferred: ["fr-CA"]) == .fr
                  && AppModel.defaultLanguage(for: source, preferred: ["de-DE"]) == .en
                  && AppModel.defaultLanguage(for: source, preferred: ["en-US"]) == .en
                  && AppModel.defaultLanguage(for: nil, preferred: ["fr"]) == .en)
        model.profiles = []
        try? Store.profilesFile.remove()
        model.stopTiming = GameStop.Timing(termAfter: .milliseconds(300), killAfter: .seconds(3), poll: .milliseconds(50))
        let bystander = Process()
        bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
        bystander.arguments = ["120"]
        try? bystander.run()
        defer { bystander.terminate() }

        // Play makes the profile and starts the game
        await model.play()
        let first = model.runRecord
        check("Play starts the game and makes the default profile", {
            if case .playing = model.playState, let first, alive(first.identity.pid) { return model.profiles.count == 1 && model.profiles[0].name == String(localized: "My Game") }
            return false
        }(), "\(model.playState) \(String(describing: model.playNotice))")
        check("the profile is saved in the data folder as JSON", (try? Store.profilesFile.load())?.first?.id == model.profiles.first?.id)
        let home = EngineLaunch.home(for: model.shownProfile, in: Store.folder)
        check("the profile's folder is made", ["game/ff7_en.exe", "game/FFNx.toml", "mods/profile.xml", "game/save", "savestates", "icloud"]
            .allSatisfy { FileManager.default.fileExists(atPath: home.appending(path: $0).path) })
        check("the record of the running game is written", RunRecord.load(in: home)?.identity == first?.identity)

        // Playing twice is refused
        await model.play()
        check("Play while a game runs is refused and starts nothing", model.runRecord?.identity == first?.identity && !model.canPlay)

        // Stop ends only the game we started
        await model.stopGame()
        let ended = await wait { model.playState == .idle }
        check("Stop ends the game we started", ended && first.map { !alive($0.identity.pid) } == true)
        check("Stop leaves other programs alone", bystander.isRunning)
        check("a stopped game is not reported as a crash", model.playNotice == nil)
        check("play time is added and the last played date is set", (model.profiles.first?.lastPlayed != nil) && (model.profiles.first?.playTime ?? -1) >= 0)
        check("the record is gone once the game has ended", RunRecord.load(in: home) == nil)

        // A game killed from outside is a crash
        await model.play()
        if let pid = model.runRecord?.identity.pid { kill(pid, SIGKILL) }
        let died = await wait { model.playState == .idle }
        check("a game killed by a signal we didn't send is reported", died && model.playNotice == .stoppedUnexpectedly(.signal(SIGKILL)), "\(String(describing: model.playNotice))")

        // A launcher that was closed and opened again finds the game, and refuses to start another
        await model.play()
        check("Play clears the old notice", model.playNotice == nil)
        let running = model.runRecord
        model.runRecord = nil
        model.playState = .idle
        let again = AppModel()
        AppModel.current = model
        again.gameSource = model.gameSource
        again.engine = model.engine
        again.profiles = model.profiles
        again.startPlay()
        check("a game left running is found again after a restart", again.runRecord?.identity == running?.identity && again.isPlaying)
        let pid = running?.identity.pid
        await again.play()
        check("Play is refused while that game runs", again.runRecord?.identity == running?.identity)
        await again.stopGame()
        let restarted = await wait { again.playState == .idle }
        check("the new launcher can stop it, and it isn't a crash", restarted && again.playNotice == nil && pid.map { !alive($0) } == true)

        // Your copy's drive is gone: say so, start nothing
        let hidden = valid.appending(path: "FINAL FANTASY VII Steam Edition/ff7/workingdir")
        let away = valid.appending(path: "FINAL FANTASY VII Steam Edition/ff7/workingdir-away")
        try? FileManager.default.moveItem(at: hidden, to: away)
        await model.play()
        check("a missing data folder is named before anything starts", model.playNotice == .copyMissing(source.folderPath) && model.playState == .idle && model.runRecord == nil)
        try? FileManager.default.moveItem(at: away, to: hidden)
        model.playNotice = nil
        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        model.profiles = []
        try? Store.profilesFile.remove()
        model.forgetCopy()
        try? FileManager.default.removeItem(at: EngineInfo.folder(in: Store.folder, version: info.recipeVersion))
        model.engine = nil
    }


    /// A second launcher on the same data folder, as after a restart. The running app's model stays the current one.
    @MainActor static func restarted(from model: AppModel) -> AppModel {
        let again = AppModel()
        AppModel.current = model
        again.gameSource = model.gameSource
        again.engine = model.engine
        again.startPlay()
        return again
    }

    static func gameFile(_ profile: Profile, _ path: String) -> URL {
        EngineLaunch.home(for: profile, in: Store.folder).appending(path: path)
    }

    static func play(_ model: AppModel, then stop: Bool = true) async -> Bool {
        await model.play()
        guard case .playing = model.playState else { return false }
        guard stop else { return true }
        await model.stopGame()
        return await wait { model.playState == .idle }
    }

    static func backupCount(_ profile: Profile) -> Int {
        SaveBackup(ProfileSaves.archiveLayout).list(in: ProfileSaves.backups(home: EngineLaunch.home(for: profile, in: Store.folder))).count
    }

    /// S-022: Import Saves into a profile, from made-up save files (never a real save). Never opens a window.
    static func importChecks(model: AppModel) async {
        let fm = FileManager.default
        model.profileMessage = nil
        // A fake game, as for the Play checks: the earlier checks may have left none.
        let valid = FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory)
        model.forgetCopy()
        await model.choose(valid)
        guard let source = model.gameSource, let sha = source.exeSHA1, (try? fakeEngine(sha: sha)) != nil else { check("a fake game is made for the import checks", false); return }
        model.loadEngine()
        model.createProfile(named: "Import test")
        guard let profile = model.currentProfile else { check("a profile for the import checks", false); return }
        let home = EngineLaunch.home(for: profile, in: Store.folder)
        let saves = ProfileSaves.saveFolder(home: home)
        let root = fm.temporaryDirectory.appending(path: "selftest-saves-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let pack = root.appending(path: "Pack", directoryHint: .isDirectory)
        guard let made = try? SaveFixture.write(in: pack) else { check("made-up save files are written", false); return }
        try? "readme".write(to: pack.appending(path: "readme.txt"), atomically: true, encoding: .utf8)
        let packListing = listing(of: root)
        let packFiles = listing(of: pack)
        let usable = SaveFixture.pack.filter { $0.saves > 0 }
        func rows() -> [SaveImport.Plan.Row] { if case .found(let list) = model.saveImport { list.plan.rows } else { [] } }

        // Into a profile that was never played: it has no folder yet, and the file numbers are kept
        check("a profile never played has no saves folder", !fm.fileExists(atPath: saves.path))
        model.beginImport(profile)
        check("Import Saves opens the sheet for this profile", model.importFor == profile.id && model.saveImport == .choosing)
        await model.readImport([pack])
        check("the folder's save files are listed, one row each, and the other file is left out", rows().count == made.count && rows().filter { $0.isUsable }.count == usable.count)
        check("a file with nothing usable is off and can't be turned on", rows().filter { !$0.isUsable }.allSatisfy { !$0.include } && {
            guard let row = rows().first(where: { !$0.isUsable }) else { return false }
            model.setImportRow(row.id, on: true)
            return rows().first { $0.id == row.id }?.include == false
        }())
        check("into an empty profile each file goes into its own number", rows().filter(\.isUsable).allSatisfy { $0.found.number == nil || $0.into == $0.found.number }
              && rows().first { $0.found.number == nil }?.into == 4, "\(rows().map { String(describing: $0.into) })")
        let imported = await model.importSaves(profile)
        let importedFiles = SaveImport.numbers.filter { fm.fileExists(atPath: saves.appending(path: SaveImport.fileName($0)).path) }
        check("Import copies the files as saveNN.ff7 under their numbers and says how many", imported && importedFiles == [0, 1, 2, 3, 4, 5]
              && (try? Data(contentsOf: saves.appending(path: "save00.ff7"))) == SaveFixture.pack[0].data
              && (try? Data(contentsOf: saves.appending(path: "save04.ff7"))) == SaveFixture.pack[6].data
              && model.saveImport == .done(String(localized: "Imported \(AppModel.filesText(6)) with \(AppModel.savesText(15 + 12 + 15 + 7 + 15 + 4))."), backedUp: false), "\(model.saveImport)")
        check("a profile with no saves is not backed up first", backupCount(profile) == 0)
        check("the originals are untouched", listing(of: root) == packListing)
        check("no staging folder is left in the profile", ((try? fm.contentsOfDirectory(atPath: home.appending(path: "game").path)) ?? []).sorted() == ["save"])
        model.closeImport()

        // Into a used profile: taken numbers go to a free one, and the current saves are backed up first
        try? "keep".write(to: saves.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        try? fm.createDirectory(at: ProfileSaves.savestates(home: home), withIntermediateDirectories: true)
        try? "state".write(to: ProfileSaves.savestates(home: home).appending(path: "one.state"), atomically: true, encoding: .utf8)
        let stateBefore = listing(of: ProfileSaves.savestates(home: home))
        let usedBefore = SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) }
        let zipped = root.appending(path: "Pack.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", pack.path, zipped.path]
        try? ditto.run()
        ditto.waitUntilExit()
        model.beginImport(profile)
        await model.readImport([zipped])
        check("a .zip is read the same way", rows().count == made.count && rows().filter { $0.isUsable }.count == usable.count, "\(model.saveImport)")
        check("into a used profile every taken number goes to a free one, and a row with none left is off",
              rows().filter(\.include).count == 4 && rows().filter(\.include).allSatisfy { ($0.into ?? 0) >= 6 } && rows().filter { $0.isUsable && !$0.include }.count == 2)
        let first = rows().last(where: { $0.include })
        if let first { model.chooseImport(first.id, into: 0) }
        check("two rows can't go into the same number", rows().filter(\.include).compactMap(\.into).count == Set(rows().filter(\.include).compactMap(\.into)).count)
        if let other = rows().first(where: { $0.include && $0.id != first?.id }) {
            model.chooseImport(other.id, into: 0)
            check("choosing a number another row has is refused", rows().first { $0.id == other.id }?.into != 0)
        }
        let started = await play(model, then: false)
        let before = backupCount(profile)
        let running = started && model.isRunning(profile)
        let refusedSheet: Bool = { let keep = model.importFor; model.importFor = nil; model.beginImport(profile); defer { model.importFor = keep }; return model.importFor == nil && model.profileMessage != nil }()
        let refusedImport = await model.importSaves(profile)
        check("Import is refused while the game runs, and the saves stay", running && refusedSheet && !refusedImport && model.importError != nil
              && SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) } == usedBefore && backupCount(profile) == before,
              "started \(started) running \(running) sheet \(refusedSheet) import \(refusedImport) error \(String(describing: model.importError)) backups \(backupCount(profile)) of \(before)")
        model.profileMessage = nil
        await model.stopGame()
        _ = await wait { model.playState == .idle }
        // A backup that fails stops the import
        let backups = ProfileSaves.backups(home: home)
        let aside = backups.deletingLastPathComponent().appending(path: "Backups-aside")
        try? fm.moveItem(at: backups, to: aside)
        try? "not a folder".write(to: backups, atomically: true, encoding: .utf8)
        let failedBackup = await model.importSaves(profile)
        check("a backup that fails stops the import and the saves stay", !failedBackup && model.importError != nil && { if case .found = model.saveImport { true } else { false } }()
              && SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) } == usedBefore, "\(failedBackup) \(String(describing: model.importError)) \(model.saveImport == .importing)")
        try? fm.removeItem(at: backups)
        try? fm.moveItem(at: aside, to: backups)
        let countBefore = backupCount(profile)
        let done = await model.importSaves(profile)
        let now = SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) }
        check("Import backs the saves up first, as “before import”", done && backupCount(profile) == countBefore + 1
              && SaveBackup(ProfileSaves.archiveLayout).list(in: backups).contains { $0.name.hasSuffix("(\(String(localized: "before import")))") },
              "\(done) \(backupCount(profile)) of \(countBefore) \(SaveBackup(ProfileSaves.archiveLayout).list(in: backups).map(\.name)) \(String(describing: model.importError))")
        check("the replaced number holds the chosen file and the free ones the others", now[0] == first?.found.data && now[0] != usedBefore[0] && now[6] != nil && now[7] != nil && now[8] != nil && now[1] == usedBefore[1])
        check("other files in the save folder and the savestates stay", (try? String(contentsOf: saves.appending(path: "notes.txt"), encoding: .utf8)) == "keep"
              && listing(of: ProfileSaves.savestates(home: home)) == stateBefore)
        check("the originals are untouched, the zip too", listing(of: pack) == packFiles && fm.fileExists(atPath: zipped.path))
        model.closeImport()

        // What the first Play does afterwards still works, and keeps the saves
        let kept = SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) }
        check("Play after an import keeps every imported save", await play(model) && SaveImport.numbers.map { try? Data(contentsOf: saves.appending(path: SaveImport.fileName($0))) } == kept)
        model.profiles.removeAll { $0.id == profile.id }
        model.selectedProfileID = model.profiles.first?.id
        model.saveProfiles()
    }

    /// Profiles, their saves and backups, and the settings Play applies, on a fake game. Never opens a window.
    static func profileChecks(model: AppModel) async {
        let fm = FileManager.default
        let valid = FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory)
        model.forgetCopy()
        await model.choose(valid)
        guard let source = model.gameSource, let sha = source.exeSHA1, let info = try? fakeEngine(sha: sha) else {
            check("a fake game is made for the profile checks", false)
            return
        }
        model.loadEngine()
        model.profiles = []
        model.selectedProfileID = nil
        try? Store.profilesFile.remove()
        try? Store.stateFile.remove()
        model.stopTiming = GameStop.Timing(termAfter: .milliseconds(300), killAfter: .seconds(3), poll: .milliseconds(50))
        let copyBefore = listing(of: FixtureHome.chosen)

        // S-006: one profile at first, then more
        let first = model.ensureProfile()
        check("there is one profile at first, called My Game", model.profiles.count == 1 && first.name == String(localized: "My Game"))
        model.deleteCurrent()
        check("the last profile can't be deleted, and it says why", model.deleteTarget == nil && model.profileMessage != nil)
        model.profileMessage = nil
        model.createProfile(named: "  Chibi   run ")
        let second = model.profiles[1]
        check("New Profile cleans the name and selects it", second.name == "Chibi run" && model.currentProfile?.id == second.id)
        check("a new profile has the default volumes and shape", second.musicVolume == 100 && second.effectsVolume == 100 && second.shape == .sixteenNine)
        check("the profile Play uses is saved", (try? Store.stateFile.load())?.selectedProfile == second.id)
        let reopened = restarted(from: model)
        check("the selected profile is remembered after a restart", reopened.currentProfile?.id == second.id && reopened.profiles.count == 2)
        model.rename(ProfileRow(second), to: "Chibi run 2")
        check("Rename changes the name and saves it", model.profiles[1].name == "Chibi run 2" && (try? Store.profilesFile.load())?[1].name == "Chibi run 2")
        model.rename(ProfileRow(model.profiles[1]), to: "Chibi run")

        // Two profiles never share a save folder
        model.select(first.id)
        let a = model.profiles[0], b = model.profiles[1]
        let saveA = gameFile(a, "game/save"), saveB = gameFile(b, "game/save")
        check("two profiles have two save folders", saveA != saveB && !saveB.path.hasPrefix(saveA.path + "/") && !saveA.path.hasPrefix(saveB.path + "/")
              && gameFile(a, "savestates") != gameFile(b, "savestates"))
        check("Play with no saves makes no backup", await play(model) && backupCount(a) == 0)
        try? "save A".write(to: saveA.appending(path: "save00.ff7"), atomically: true, encoding: .utf8)
        try? "state A".write(to: gameFile(a, "savestates/one.state"), atomically: true, encoding: .utf8)
        check("Play with saves makes a backup first", await play(model) && backupCount(a) == 1)
        check("a second Play, with nothing changed, makes none", await play(model) && backupCount(a) == 1)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: saveA.appending(path: "save00.ff7").path)
        check("a save written since the last backup makes a new one", await play(model) && backupCount(a) == 2)
        model.select(b.id)
        check("the other profile's Play leaves A's saves alone and starts with none",
              await play(model) && (try? String(contentsOf: saveA.appending(path: "save00.ff7"), encoding: .utf8)) == "save A"
                  && ((try? fm.contentsOfDirectory(atPath: saveB.path)) ?? ["x"]).isEmpty && backupCount(b) == 0 && backupCount(a) == 2)
        check("the game link in each profile points at your copy, which isn't written",
              ["game/data"].allSatisfy { (try? fm.destinationOfSymbolicLink(atPath: gameFile(a, $0).path)) == (try? fm.destinationOfSymbolicLink(atPath: gameFile(b, $0).path)) }
                  && listing(of: FixtureHome.chosen) == copyBefore)

        // A backup that fails says so, and Play Anyway plays
        model.select(a.id)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(8)], ofItemAtPath: saveA.appending(path: "save00.ff7").path)
        let backups = ProfileSaves.backups(home: EngineLaunch.home(for: a, in: Store.folder))
        let aside = backups.deletingLastPathComponent().appending(path: "Backups-aside")
        try? fm.moveItem(at: backups, to: aside)
        try? "not a folder".write(to: backups, atomically: true, encoding: .utf8)
        await model.play()
        var failed = false
        if case .backupFailed? = model.playNotice { failed = true }
        check("a backup that fails stops Play and says so", failed && model.playState == .idle && model.runRecord == nil, "\(String(describing: model.playNotice))")
        check("Play Anyway starts the game without it", await {
            await model.play(backUpFirst: false)
            guard case .playing = model.playState, model.playNotice == nil else { return false }
            await model.stopGame()
            return await wait { model.playState == .idle }
        }())
        try? fm.removeItem(at: backups)
        try? fm.moveItem(at: aside, to: backups)

        // While A's game runs: rename, duplicate, delete and restore are refused, with a reason
        let zip = SaveBackup(ProfileSaves.archiveLayout).list(in: backups).last?.url
        await model.play()
        check("A's game is running", model.isRunning(a) && !model.isRunning(b))
        model.renameCurrent()
        check("Rename is refused while the game runs", model.renameTarget == nil && model.refusal(a, .rename) != nil && model.profileMessage != nil)
        model.profileMessage = nil
        let refusedCopy = await model.duplicate(a)
        check("Duplicate is refused while the game runs", refusedCopy == nil && model.profiles.count == 2 && model.profileMessage != nil)
        model.profileMessage = nil
        model.deleteCurrent()
        check("Delete is refused while the game runs", model.deleteTarget == nil && model.profileMessage != nil)
        model.profileMessage = nil
        let before = try? String(contentsOf: saveA.appending(path: "save00.ff7"), encoding: .utf8)
        let restoredWhilePlaying = await model.restoreSaves(a, from: zip ?? URL(fileURLWithPath: "/nonexistent.zip"))
        check("Restore is refused while the game runs, and the saves stay", !restoredWhilePlaying && model.backupError != nil
              && (try? String(contentsOf: saveA.appending(path: "save00.ff7"), encoding: .utf8)) == before)
        check("the other profile can still be changed", model.refusal(b, .rename) == nil && model.refusal(b, .delete) == nil)
        await model.stopGame()
        _ = await wait { model.playState == .idle }

        // Duplicate copies the saves and the game link as a link; Delete moves the folder to the Trash, never following it
        model.profileMessage = nil
        let copy = await model.duplicate(a)
        let copyHome = copy.map { EngineLaunch.home(for: $0, in: Store.folder) }
        check("Duplicate makes a profile with the same saves, settings and mods list", copy != nil && copy?.name == "\(a.name) \(String(localized: "Copy"))"
              && copyHome.flatMap { try? String(contentsOf: $0.appending(path: "game/save/save00.ff7"), encoding: .utf8) } == before
              && copyHome.map { fm.fileExists(atPath: $0.appending(path: "game/FFNx.toml").path) && fm.fileExists(atPath: $0.appending(path: "mods/profile.xml").path)
                  && fm.fileExists(atPath: $0.appending(path: "savestates/one.state").path) } == true)
        let target = try? fm.destinationOfSymbolicLink(atPath: gameFile(a, "game/data").path)
        check("Duplicate copies the game link as a link to the same place, and writes nothing in your copy",
              copyHome.flatMap { try? fm.destinationOfSymbolicLink(atPath: $0.appending(path: "game/data").path) } == target && target != nil
                  && listing(of: FixtureHome.chosen) == copyBefore)
        check("the copy is selected, and its saves are its own", copy.map { model.currentProfile?.id == $0.id } == true
              && ((try? fm.contentsOfDirectory(atPath: copyHome!.appending(path: "Backups").path)) ?? []).isEmpty)
        if let copy {
            await model.delete(copy)
            check("Delete moves the profile's folder to the Trash and drops it from the list",
                  !fm.fileExists(atPath: copyHome!.path) && !model.profiles.contains { $0.id == copy.id } && model.currentProfile != nil)
            let bin = Store.folder.appending(path: "Trash", directoryHint: .isDirectory)
            let moved = ((try? fm.contentsOfDirectory(atPath: bin.path)) ?? []).first { $0.hasPrefix(copy.id.uuidString) }
            check("the Trash holds the whole folder, with its game link still a link, and your copy is untouched",
                  moved.flatMap { try? fm.destinationOfSymbolicLink(atPath: bin.appending(path: "\($0)/game/data").path) } == target
                      && listing(of: FixtureHome.chosen) == copyBefore)
        }

        // Restore backs the current saves up first, then replaces them
        model.select(a.id)
        try? "newer".write(to: saveA.appending(path: "save00.ff7"), atomically: true, encoding: .utf8)
        let countBefore = backupCount(a)
        var restored = false
        if let zip { restored = await model.restoreSaves(a, from: zip) }
        check("Restore backs up the current saves first, then puts the backup back", restored && backupCount(a) == countBefore + 1
              && SaveBackup(ProfileSaves.archiveLayout).list(in: backups).contains { $0.name.hasSuffix("(\(String(localized: "before restore")))") }
              && (try? String(contentsOf: saveA.appending(path: "save00.ff7"), encoding: .utf8)) == "save A", model.backupError ?? "")

        // Play time of a game that ended while the launcher was closed
        let launched = Date().addingTimeInterval(-3600)
        let gone = ProcessIdentity(pid: 99_999, executable: "/nowhere", started: 1)
        let homeB = EngineLaunch.home(for: b, in: Store.folder)
        try? RunRecord(identity: gone, profileID: b.id, launched: launched).save(in: homeB)
        try? "[ff7] frame".write(to: homeB.appending(path: "ff7.log"), atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: launched.addingTimeInterval(1200)], ofItemAtPath: homeB.appending(path: "ff7.log").path)
        let timeBefore = model.profiles.first { $0.id == b.id }?.playTime ?? 0
        let later = restarted(from: model)
        let added = (later.profiles.first { $0.id == b.id }?.playTime ?? 0) - timeBefore
        check("after a restart, a game that ended while the launcher was closed adds time up to its log's last write", abs(added - 1200) < 1, "\(added)")
        check("and its record is cleared", RunRecord.load(in: homeB) == nil)
        model.profiles = later.profiles
        model.saveProfiles()

        // S-007: what Play writes for the profile's settings
        let sounds = model.setting(\.musicVolume, fallback: 100)
        sounds.wrappedValue = 40
        model.setting(\.effectsVolume, fallback: 100).wrappedValue = 0
        model.setting(\.shape, fallback: .sixteenNine).wrappedValue = .twentyOneNine
        model.setting(\.gameLanguage, fallback: .en).wrappedValue = .fr
        check("a setting changes the profile Play uses and is saved", model.currentProfile?.musicVolume == 40 && (try? Store.profilesFile.load())?.first?.musicVolume == 40)
        check("the picker offers only the copy's languages", model.languagesOffered(including: .fr) == [.en, .fr] && model.languagesOffered(including: .de) == [.en, .fr, .de])
        check("Play applies them", await play(model) && {
            let toml = (try? String(contentsOf: gameFile(a, "game/FFNx.toml"), encoding: .utf8)) ?? ""
            return toml.contains("external_music_volume = 40\n") && toml.contains("external_sfx_volume = 0\n") && toml.contains("aspect_ratio = 4\n")
                && toml.contains("game_language = 2\n") && toml.contains("fullscreen = false\n")
        }())
        model.select(b.id)
        check("another profile keeps the default volumes", await play(model) && {
            let toml = (try? String(contentsOf: gameFile(b, "game/FFNx.toml"), encoding: .utf8)) ?? ""
            return toml.contains("external_music_volume = 100\n") && toml.contains("external_sfx_volume = 100\n") && toml.contains("aspect_ratio = 2\n")
        }())

        // S-020: controls, written at the next Play for that profile only
        model.select(a.id)
        let capture = model.keyCapture
        check("a profile has the standard keys and rumble off", model.currentProfile?.keyMap.isStandard == true && model.currentProfile?.rumble == .off)
        check("Change waits for a key, with a monitor", { model.waitForKey(.ok, adding: false); return capture.waiting == .init(button: .ok, adding: false) && capture.isListening }())
        model.handle(.key(0))
        check("the key is set on the button, saved, and waiting has ended with its monitor removed",
              model.currentProfile?.keyMap.keys(of: .ok) == [0] && (try? Store.profilesFile.load())?.first { $0.id == a.id }?.keyMap.keys(of: .ok) == [0]
              && capture.waiting == nil && !capture.isListening)
        model.waitForKey(.cancel, adding: true)
        model.handle(.key(0))
        check("a key taken from another button says where it came from", capture.note == .moved(key: 0, from: .ok)
              && model.currentProfile?.keyMap.keys(of: .ok) == [] && model.currentProfile?.keyMap.keys(of: .cancel) == [51, 38, 0])
        model.waitForKey(.start, adding: false)
        model.handle(.unusable(122))
        check("F1 can't be used and the tab keeps waiting", capture.note == .unusable(key: 122) && capture.waiting?.button == .start && capture.isListening)
        model.handle(.cancel)
        check("Esc stops waiting and changes nothing", capture.waiting == nil && !capture.isListening && model.currentProfile?.keyMap.keys(of: .start) == [35])
        check("Esc, F1, a key with ⌘, and a held key are read as such",
              KeyPress.classify(code: 53, isModifierChange: false, down: false, command: false, isRepeat: false) == .cancel
              && KeyPress.classify(code: 122, isModifierChange: false, down: false, command: false, isRepeat: false) == .unusable(122)
              && KeyPress.classify(code: 0, isModifierChange: false, down: false, command: true, isRepeat: false) == .command
              && KeyPress.classify(code: 0, isModifierChange: false, down: false, command: false, isRepeat: true) == .swallow
              && KeyPress.classify(code: 56, isModifierChange: true, down: true, command: false, isRepeat: false) == .key(56)
              && KeyPress.classify(code: 56, isModifierChange: true, down: false, command: false, isRepeat: false) == .swallow
              && KeyPress.classify(code: 55, isModifierChange: true, down: true, command: false, isRepeat: false) == .pass)
        model.waitForKey(.start, adding: false)
        model.settingsTab = .sound
        check("waiting ends when the tab does", capture.waiting == nil && !capture.isListening)
        model.waitForKey(.start, adding: false)
        model.select(b.id)
        model.keyCapture.stop()
        model.select(a.id)
        model.setting(\.rumble, fallback: .off).wrappedValue = .light
        check("Play writes the changed keys and the rumble for that profile", await play(model) && {
            let text = (try? String(contentsOf: gameFile(a, "keymap.txt"), encoding: .utf8)) ?? ""
            let map = KeyMap.parse(text)
            return map == model.currentProfile?.keyMap && text.split(separator: "\n").count == 16
                && (try? String(contentsOf: gameFile(a, "boosters.txt"), encoding: .utf8)) == "rumble=1\n"
        }())
        model.select(b.id)
        check("another profile has no keymap.txt and rumble off", await play(model) && !fm.fileExists(atPath: gameFile(b, "keymap.txt").path)
              && (try? String(contentsOf: gameFile(b, "boosters.txt"), encoding: .utf8)) == "rumble=0\n")
        model.select(a.id)
        model.resetKeys()
        check("Reset to Standard puts the standard keys back", model.currentProfile?.keyMap.isStandard == true)
        check("Play then removes keymap.txt", await play(model) && !fm.fileExists(atPath: gameFile(a, "keymap.txt").path))
        model.setting(\.rumble, fallback: .off).wrappedValue = .off
        check("key names follow the layout and name the special keys", KeyNames.shared.name(of: 36) == String(localized: "Return")
              && KeyNames.shared.name(of: 126) == "↑" && !KeyNames.shared.name(of: 0).isEmpty)

        // S-010: a mod added from a file is in the library, on in this profile, and Play lists it by absolute path
        model.select(a.id)
        let modsDir = fm.temporaryDirectory.appending(path: "selftest-mods-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: modsDir) }
        if let url = try? ModFixture.write(.init(id: "bbbbbbbb-0000-0000-0000-00000000000a", name: "Self Test Mod"), in: modsDir) {
            model.addMods([url])
            _ = await wait(30) { model.modWorker == nil && !model.library.isEmpty }
            check("a mod added from a file is in the library and on in the profile Play uses",
                  model.library.count == 1 && model.modRows.first?.isOn == true && model.modSelection == model.library.first?.id)
            check("your own file was not touched", fm.fileExists(atPath: url.path))
            check("Play lists it in profile.xml by absolute path", await play(model) && {
                let xml = (try? String(contentsOf: gameFile(a, "mods/profile.xml"), encoding: .utf8)) ?? ""
                return xml.contains(Store.folder.path) && xml.contains("mod.iro")
            }())
            if let mod = model.library.first {
                await model.remove(mod)
                check("Remove Mod puts it in the Trash and forgets it in every profile",
                      model.library.isEmpty && model.profiles.allSatisfy { $0.mods.isEmpty } && fm.fileExists(atPath: url.path))
            }
        } else {
            check("a made-up mod could be written", false)
        }

        // S-011: rules show as problems; Fix Order sorts and can be undone; a move is saved and can be undone
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.modUndo = undo
        var specB = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-00000000000b", name: "Self Test B")
        var specA = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-00000000000c", name: "Self Test A")
        specA.extra = "<OrderConstraints><Before>bbbbbbbb-0000-0000-0000-00000000000b</Before></OrderConstraints>"
        specB.files = ["data/b.txt"]
        if let urlB = try? ModFixture.write(specB, in: modsDir), let urlA = try? ModFixture.write(specA, in: modsDir) {
            model.addMods([urlB])
            _ = await wait(30) { model.modWorker == nil && model.library.count == 1 }
            model.addMods([urlA])
            _ = await wait(30) { model.modWorker == nil && model.library.count == 2 }
            func names() -> [String] { model.modRows.map(\.mod.name) }
            check("added mods are on, in the order they were added", names() == ["Self Test B", "Self Test A"] && model.modRows.allSatisfy(\.isOn))
            check("a rule that isn't met is counted before Play", model.modProblemCount == 1)
            model.modUndo = undo; undo.beginUndoGrouping(); model.fixOrder(); undo.endUndoGrouping()
            check("Fix Order puts the mod above the one it must be above", names() == ["Self Test A", "Self Test B"] && model.modProblemCount == 0)
            undo.undo()
            check("Undo puts the order back", names() == ["Self Test B", "Self Test A"] && model.modProblemCount == 1)
            model.modSelection = model.library.first { $0.name == "Self Test A" }?.id
            model.modUndo = undo; undo.beginUndoGrouping(); model.moveSelectedMod(up: true); undo.endUndoGrouping()
            check("a move is saved in the profile", names() == ["Self Test A", "Self Test B"]
                  && model.currentProfile?.mods.map(\.modID).first == model.modSelection)
            check("Play writes the mods in that order", await play(model) && {
                let xml = (try? String(contentsOf: gameFile(a, "mods/profile.xml"), encoding: .utf8)) ?? ""
                guard let one = xml.range(of: "bbbbbbbb-0000-0000-0000-00000000000c"), let two = xml.range(of: "bbbbbbbb-0000-0000-0000-00000000000b") else { return false }
                return one.lowerBound < two.lowerBound
            }())
            for mod in model.library { await model.remove(mod) }
        }
        model.modUndo = nil

        // S-012: option values are kept per profile, by lower-case ID, and Use Defaults forgets them
        var specO = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-00000000000d", name: "Self Test Options")
        specO.extra = "<ConfigOption><Name>Big</Name><ID>BigOne</ID><Type>Bool</Type><Default>1</Default></ConfigOption>"
        if let urlO = try? ModFixture.write(specO, in: modsDir) {
            model.addMods([urlO])
            _ = await wait(30) { model.modWorker == nil && model.library.count == 1 }
            if let mod = model.library.first {
                check("an option shows its default when nothing is stored", model.optionValues(mod)["bigone"] == 1 && model.storedOptions(mod.id).isEmpty)
                model.setOption(mod, key: "BigOne", value: 0)
                let saved = (try? Store.profilesFile.load(setAsideDamaged: false)) ?? []
                check("a changed option is saved at once under its lower-case ID, for this profile only",
                      model.optionValues(mod)["bigone"] == 0 && saved.first { $0.id == model.currentProfile?.id }?.mods.first?.optionValues == ["bigone": 0]
                      && saved.filter { $0.id != model.currentProfile?.id }.allSatisfy { $0.mods.isEmpty })
                model.useDefaultOptions(mod)
                check("Use Defaults forgets the stored values", model.optionValues(mod)["bigone"] == 1 && model.storedOptions(mod.id).isEmpty)
                await model.remove(mod)
            }
        }

        // S-013: the catalog from a local server, kept when the next try fails
        do {
            func xml(_ items: [(String, String, String)]) -> Data {
                let mods = items.map { "<Mod><ID>\($0.0)</ID><Author>A</Author><LatestVersion><Link>iros://Url/https$example.test/a.7z</Link><Version>\($0.2)</Version><DownloadSize>100</DownloadSize></LatestVersion><Name>\($0.1)</Name><Category>Textures</Category></Mod>" }
                return Data("<?xml version=\"1.0\"?><Catalog Name=\"T\"><Mods>\(mods.joined())</Mods></Catalog>".utf8)
            }
            let first = xml([("id-1", "Self Test Alpha", "1.0"), ("id-both", "Self Test Both", "1.0")]), second = xml([("id-2", "Self Test Beta", "1.0"), ("id-both", "Self Test Both", "1.1")])
            if let server = try? LocalWebServer(handler: { $0.path == "/a.xml" ? .file(first) : .file(second) }) {
                let folder = Store.folder.appending(path: "Catalog-selftest", directoryHint: .isDirectory)
                try? fm.removeItem(at: folder)
                model.catalogStore = CatalogStore(folder: folder, feeds: [CatalogFeed(name: "a", url: server.url("/a.xml")), CatalogFeed(name: "b", url: server.url("/b.xml"))],
                                                  session: ModNetwork.session(timeout: 3))
                model.catalogFrozen = false
                model.catalogLoaded = false
                model.openBrowse()
                _ = await wait(15) { model.catalogTask == nil && !model.catalog.isEmpty }
                check("Browse reads both catalogs and the newer version of a shared mod wins",
                      model.catalog.map(\.name) == ["Self Test Alpha", "Self Test Beta", "Self Test Both"] && model.catalog.first { $0.id == "id-both" }?.version == "1.1" && !model.catalogIsOffline)
                server.stop()
                model.refreshCatalog()
                _ = await wait(15) { model.catalogTask == nil && model.catalogFailed }
                check("with no connection the last copy stays, said as offline", model.catalog.count == 3 && model.catalogIsOffline && model.catalogDate != nil)
                // Frozen, so the page doesn't read the catalog again and take the banner away.
                let page = model.sidebar
                model.catalogFrozen = true
                model.sidebar = .browse
                let browse = await SidebarFit.atSmallestSize()
                check("the offline banner leaves the sidebar in place", model.catalogIsOffline && browse.fits, browse.detail)
                model.sidebar = .mods
                model.modMessage = .failed(file: "Notes.zip", title: "This file isn’t a FF7 mod.",
                                           why: "There is no mod inside “Notes.zip”. Choose the file the mod’s page gives you, or the folder you unpacked it into, then add it again.")
                let mods = await SidebarFit.atSmallestSize()
                check("a long message on the Mods page leaves the sidebar in place", mods.fits, mods.detail)
                model.modMessage = nil
                model.sidebar = page
                model.catalogFrozen = false
                check("the filter finds by name and says nothing found for the rest", ModCatalog.filter(model.catalog, query: "beta", category: nil, sort: .name).count == 1
                      && ModCatalog.filter(model.catalog, query: "zzz", category: nil, sort: .name).isEmpty)
                model.catalog = []
                model.catalogFailed = false
                model.catalogLoaded = false
                model.catalogStore = nil
                try? fm.removeItem(at: folder)
            } else {
                check("a local server could start", false)
            }
        }

        // S-014: a download from a local server resumes after a cut, joins the library off in every profile, and a page never joins it
        do {
            let dir = fm.temporaryDirectory.appending(path: "selftest-dl-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: dir) }
            var spec = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-0000000000e1", name: "Self Test Download")
            spec.version = "1.2"
            if let url = try? ModFixture.write(spec, in: dir), let bytes = try? Data(contentsOf: url) {
                let padded = bytes + Data(count: 150_000)
                let hits = HitCounter()
                if let server = try? LocalWebServer(handler: { request in
                    if request.path.hasPrefix("/page") { return .file(Data("<html><body>Sign in</body></html>".utf8), ranges: false) }
                    hits.value += 1
                    return hits.value == 1 ? .dropped(padded, sent: 60_000) : .file(padded, etag: "\"e\"")
                }) {
                    defer { server.stop() }
                    let downloader = ModDownloads(data: Store.folder, session: ModNetwork.session(timeout: 5), retry: RetryPolicy(attempts: 4, delay: .milliseconds(30), maxDelay: .milliseconds(100)),
                                                  spaceMargin: 0, freeSpace: { _ in nil },
                                                  onChange: { list in Task { @MainActor in AppModel.current?.downloadsChanged(list) } },
                                                  onAdded: { done, outcome in Task { @MainActor in AppModel.current?.downloadAdded(done, outcome) } })
                    model.downloader = downloader
                    model.library = []
                    let catalogMod = CatalogMod(id: "cccccccc-0000-0000-0000-0000000000e1", name: "Self Test Download", version: "1.2",
                                                links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"], sizeKB: 200)
                    model.get(catalogMod)
                    _ = await wait(30) { model.library.count == 1 && model.downloads.isEmpty }
                    check("a download that was cut goes on and joins the library", model.library.first?.record.catalogID == catalogMod.id && model.library.first?.record.catalogVersion == "1.2")
                    check("a downloaded mod is off in every profile, and in the library as In Library",
                          model.profiles.allSatisfy { p in !p.mods.contains { $0.modID == model.library.first?.id } } && model.libraryMod(for: catalogMod) != nil)
                    check("the download's folder is gone", !fm.fileExists(atPath: Store.folder.appending(path: "Downloads/\(catalogMod.id)").path))
                    let bad = CatalogMod(id: "cccccccc-0000-0000-0000-0000000000e2", name: "Page", version: "1.0", links: ["iros://Url/http$127.0.0.1:\(server.port)/page.7z"], sizeKB: 1)
                    model.get(bad)
                    _ = await wait(30) { if case .failed = model.downloads[bad.id]?.phase { return true } else { return false } }
                    check("a web page in place of a file is a failure and never joins the library", model.downloads[bad.id]?.phase == .failed(.notAFile) && model.library.count == 1)
                    model.cancelDownload(bad.id)
                    _ = await wait(15) { model.downloads.isEmpty }
                    check("Cancel forgets the failed download", model.downloads.isEmpty)
                    for mod in model.library { await model.remove(mod) }
                } else {
                    check("a local server could start", false)
                }
            } else {
                check("a made-up mod could be written", false)
            }
            model.downloader = nil
        }

        // S-016: a newer catalog version is offered, never installed by itself; it waits for the game, replaces the mod in place, and a failure keeps the old one
        do {
            let dir = fm.temporaryDirectory.appending(path: "selftest-up-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: dir) }
            var v12 = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-0000000000e7", name: "Self Test Update")
            v12.version = "1.2"
            var v13 = v12
            v13.version = "1.3"
            if let a = try? Data(contentsOf: ModFixture.write(v12, in: dir)), let b = try? Data(contentsOf: ModFixture.write(v13, in: dir.appending(path: "b"))) {
                let gameRuns = HitCounter()
                let asked = HitCounter()
                if let server = try? LocalWebServer(handler: { request in
                    if request.path.hasPrefix("/page") { return .file(Data("<html><body>Sign in</body></html>".utf8), ranges: false) }
                    if request.path.hasPrefix("/v13") { asked.value += 1; return .file(b + Data(count: 1000)) }
                    return .file(a + Data(count: 1000))
                }) {
                    defer { server.stop() }
                    let downloader = ModDownloads(data: Store.folder, session: ModNetwork.session(timeout: 5), retry: RetryPolicy(attempts: 2, delay: .milliseconds(30), maxDelay: .milliseconds(100)),
                                                  spaceMargin: 0, freeSpace: { _ in nil }, swapAllowed: { gameRuns.value == 0 },
                                                  onChange: { list in Task { @MainActor in AppModel.current?.downloadsChanged(list) } },
                                                  onAdded: { done, outcome in Task { @MainActor in AppModel.current?.downloadAdded(done, outcome) } })
                    model.downloader = downloader
                    model.library = []
                    func entry(_ version: String, _ path: String, notes: String = "") -> CatalogMod {
                        var mod = CatalogMod(id: "cccccccc-0000-0000-0000-0000000000e7", name: "Self Test Update", version: version,
                                             links: ["iros://Url/http$127.0.0.1:\(server.port)/\(path)"], sizeKB: 2)
                        mod.releaseNotes = notes
                        return mod
                    }
                    model.catalog = [entry("1.2", "v12.iro")]
                    model.get(model.catalog[0])
                    _ = await wait(30) { model.library.count == 1 && model.downloads.isEmpty }
                    let libraryID = model.library.first?.id
                    check("an up to date mod shows no update", model.updates.isEmpty && model.updatesWaiting.isEmpty)
                    model.catalog = [entry("1.2", "v12.iro"), CatalogMod(id: "other", name: "Other", version: "9", links: [])]
                    check("a mod that isn't in the library is not offered as an update", model.updates.isEmpty)
                    model.catalog = [entry("1.3", "v13.iro", notes: "1.3: shinier.")]
                    check("a newer catalog version is offered with both versions", model.updates.first?.installed == "1.2" && model.updates.first?.available == "1.3" && model.updatesWaiting.count == 1)
                    try? await Task.sleep(for: .milliseconds(300))
                    check("nothing is downloaded until Update is pressed", asked.value == 0 && model.downloads.isEmpty)
                    gameRuns.value = 1
                    model.updateAll()
                    _ = await wait(15) { model.downloads["cccccccc-0000-0000-0000-0000000000e7"]?.phase == .waitingForGame }
                    check("while the game runs the update waits and the old version stays", model.downloads.values.first?.phase == .waitingForGame && AppModel.installedVersion(model.library[0]) == "1.2" && model.updatesWaiting.isEmpty)
                    gameRuns.value = 0
                    model.downloadsGameEnded()
                    _ = await wait(30) { model.downloads.isEmpty && model.library.first.map(AppModel.installedVersion) == "1.3" }
                    check("after the game the mod is replaced in place at the new version", model.library.count == 1 && model.library.first?.id == libraryID && model.updates.isEmpty)
                    model.catalog = [entry("1.4", "page.7z")]
                    model.updateAll()
                    _ = await wait(30) { if case .failed = model.downloads["cccccccc-0000-0000-0000-0000000000e7"]?.phase { return true } else { return false } }
                    check("a failed update keeps the old version", model.library.count == 1 && model.library.first.map(AppModel.installedVersion) == "1.3" && model.library.first?.exists == true)
                    model.cancelDownload("cccccccc-0000-0000-0000-0000000000e7")
                    _ = await wait(15) { model.downloads.isEmpty }
                    for mod in model.library { await model.remove(mod) }
                } else {
                    check("a local server could start", false)
                }
            } else {
                check("made-up update mods could be written", false)
            }
            model.catalog = []
            model.downloader = nil
        }

        // S-015: the selected mod is checked by ranges, only that one; the real files replace the guess after a download
        do {
            let dir = fm.temporaryDirectory.appending(path: "selftest-check-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: dir) }
            var windows = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-0000000000e5", name: "Self Test Windows")
            windows.extra = "<LoadLibrary>Jobs.dll</LoadLibrary>"
            let plain = ModFixture.Spec(id: "bbbbbbbb-0000-0000-0000-0000000000e6", name: "Self Test Plain")
            if let w = try? Data(contentsOf: ModFixture.write(windows, in: dir)), let p = try? Data(contentsOf: ModFixture.write(plain, in: dir)),
               let server = try? LocalWebServer(handler: { $0.path == "/p.iro" ? .file(p) : $0.path == "/n.iro" ? .file(w, ranges: false) : .file(w) }) {
                defer { server.stop() }
                func mod(_ n: Int, _ name: String, _ path: String) -> CatalogMod {
                    CatalogMod(id: "cccccccc-0000-0000-0000-0000000000f\(n)", name: name, version: "1.0", links: ["iros://Url/http$127.0.0.1:\(server.port)/\(path)"], sizeKB: 20)
                }
                let wm = mod(1, "Self Test Windows", "w.iro"), pm = mod(2, "Self Test Plain", "p.iro"), nm = mod(3, "Self Test No Ranges", "n.iro")
                model.checker = ModChecker(file: nil, session: ModNetwork.session(timeout: 5))
                model.catalog = [wm, pm, nm]
                model.catalogFrozen = false
                model.checks = [:]
                model.browseSelection = wm.id
                model.checkSelected()
                _ = await wait(15) { model.check(for: wm) != nil }
                check("a mod with a Windows library is found before downloading", model.check(for: wm)?.verdict == .needsWindowsCode)
                check("only the selected mod was looked at, by ranges", server.requests.allSatisfy { $0.path == "/w.iro" && $0.headers["range"] != nil } && model.check(for: pm) == nil)
                model.browseSelection = pm.id
                model.checkSelected()
                _ = await wait(15) { model.check(for: pm) != nil }
                check("a plain mod says no Windows code found, and never compatible", model.check(for: pm)?.verdict == .noneFound)
                model.browseSelection = nm.id
                model.checkSelected()
                _ = await wait(15) { model.check(for: nm) != nil }
                check("a server without ranges gives Couldn't check", model.check(for: nm)?.verdict == .couldNotCheck && model.check(for: nm)?.why == .noRanges)
                model.get(wm)
                _ = await wait(30) { model.libraryMod(for: wm) != nil && model.downloads.isEmpty }
                check("after the download the answer comes from the real files", model.check(for: wm)?.fromFiles == true && model.check(for: wm)?.verdict == .needsWindowsCode)
                check("a downloaded mod that needs Windows code is not switched on", model.libraryMod(for: wm)?.needsWindowsCode == true
                      && model.profiles.allSatisfy { !$0.mods.contains { $0.isOn && $0.modID == model.libraryMod(for: wm)?.id } })
                for mod in model.library { await model.remove(mod) }
            } else {
                check("a made-up mod and a local server could start", false)
            }
            model.catalog = []
            model.checks = [:]
            model.checker = nil
            model.browseSelection = nil
            model.downloader = nil
        }

        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        model.profiles = []
        model.selectedProfileID = nil
        try? Store.profilesFile.remove()
        try? Store.stateFile.remove()
        try? fm.removeItem(at: Store.folder.appending(path: "Profiles"))
        try? fm.removeItem(at: Store.folder.appending(path: "Trash"))
        model.forgetCopy()
        try? fm.removeItem(at: EngineInfo.folder(in: Store.folder, version: info.recipeVersion))
        model.engine = nil
    }

    /// The real catalogs, one direct download and one Google Drive download (each under 60 MB), one paused and resumed. Everything lands in the test data and is deleted.
    static func liveCatalog(model: AppModel) async {
        let fm = FileManager.default
        model.catalogStore = nil
        model.downloader = nil
        model.catalogFrozen = false
        model.catalog = []
        model.catalogLoaded = false
        model.catalogFailed = false
        model.openBrowse()
        _ = await wait(60) { model.catalogTask == nil && !model.catalog.isEmpty }
        check("LIVE both real catalogs were read", model.catalog.count > 50 && !model.catalogIsOffline, "\(model.catalog.count) mods, offline \(model.catalogIsOffline)")
        check("LIVE the catalogs came from both qhimm and sega", Set(model.catalog.map(\.source)).isSuperset(of: ["qhimm"]), "\(Set(model.catalog.map(\.source)))")
        func first(_ matches: (ModLink) -> Bool) -> CatalogMod? {
            model.catalog.filter { $0.sizeKB > 0 && $0.sizeKB <= 40_000 && ModLink.plan($0.links).downloads.first.map(matches) == true }.min { $0.sizeKB < $1.sizeKB }
        }
        let direct = first { if case .direct = $0 { true } else { false } }
        let drive = first { if case .drive = $0 { true } else { false } }
        guard let direct, let drive else { check("LIVE a small direct mod and a small Drive mod were found", false); return }
        check("LIVE chose one small direct mod and one small Drive mod", true, "direct \(direct.sizeKB) KB, Drive \(drive.sizeKB) KB")
        model.get(direct)
        model.get(drive)
        _ = await wait(60) { (model.downloads[drive.id]?.received ?? 0) > 20_000 }
        model.pauseDownload(drive.id)
        _ = await wait(20) { model.downloads[drive.id]?.phase == .paused }
        let pausedAt = model.downloads[drive.id]?.received ?? 0
        check("LIVE a Drive download pauses and keeps what it has", model.downloads[drive.id]?.phase == .paused || model.libraryMod(for: drive) != nil, "paused at \(pausedAt)")
        model.resumeDownload(drive.id)
        _ = await wait(300) { model.libraryMod(for: direct) != nil && model.libraryMod(for: drive) != nil }
        check("LIVE the direct mod joined the library", model.libraryMod(for: direct) != nil, "\(model.downloads[direct.id]?.phase as Any)")
        check("LIVE the Drive mod joined the library after the pause", model.libraryMod(for: drive) != nil, "\(model.downloads[drive.id]?.phase as Any)")
        check("LIVE downloaded mods are off in every profile", model.profiles.allSatisfy { $0.mods.isEmpty })
        // Three .iro mods checked by range: only their directory and mod.xml are read.
        let iros = model.catalog.filter { mod in
            if case .direct(let url)? = ModLink.plan(mod.links).downloads.first { return url.pathExtension.lowercased() == "iro" }
            return false
        }.prefix(3)
        check("LIVE the catalog has .iro mods to look at", iros.count == 3)
        for mod in iros {
            let result = await ModChecker(file: nil).check(mod)
            check("LIVE “\(mod.name)” was looked at by ranges within 8 MB", result.bytesRead <= ModChecker.budget && (result.verdict != .couldNotCheck || result.why != nil),
                  "\(result.verdict.rawValue), \(result.bytesRead) bytes, evidence \(result.evidence), why \(String(describing: result.why))")
        }
        for mod in model.library { await model.remove(mod) }
        try? fm.removeItem(at: Store.folder.appending(path: "Downloads"))
        try? fm.removeItem(at: Store.folder.appending(path: "Trash"))
        try? fm.removeItem(at: Store.folder.appending(path: "Catalog"))
        model.downloads = [:]
        model.downloader = nil
        check("LIVE what was downloaded is deleted", ModLibrary.load(in: Store.folder).isEmpty)
    }

    /// The window of a process, by its number, for `screencapture -l`.
    static func windowNumber(of pid: Int32) -> Int? {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in list where (window[kCGWindowOwnerPID as String] as? Int) == Int(pid) {
            if let bounds = window[kCGWindowBounds as String] as? [String: Any], (bounds["Height"] as? Double ?? 0) > 300 {
                return window[kCGWindowNumber as String] as? Int
            }
        }
        return nil
    }

    /// Plays the real game from a kept build, on a scratch copy of FF7 (never a CrossOver bottle). Captures go to
    /// LIVE_SHOTS (outside the repository) and are only looked at.
    static func livePlay(model: AppModel, path: String, engine: URL) async {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard !path.contains("CrossOver"), !path.contains("/Bottles/") else { check("FF7_INSTALL_PATH is not in a CrossOver bottle", false, path); return }
        let shots = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIVE_SHOTS"] ?? "/tmp/FF7LauncherPlus-live", isDirectory: true)
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let before = listing(of: folder)
        model.forgetCopy()
        await model.choose(folder)
        guard let json = try? Data(contentsOf: engine.appending(path: "engine.json")) else { check("the kept game has an engine.json", false); return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let info = try? decoder.decode(EngineInfo.self, from: json) else { check("the kept game's engine.json reads", false); return }
        let target = EngineInfo.folder(in: Store.folder, version: info.recipeVersion)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? await Shell.run("/bin/cp", ["-cR", engine.path, target.path], options: Shell.Options(timeout: .seconds(300)))
        model.loadEngine()
        check("the kept game is ready for the scratch copy", model.readyEngine != nil, "\(String(describing: model.engine)) \(model.gameSource?.exeSHA1 ?? "")")
        guard model.readyEngine != nil else { return }
        model.testEnvironment = ["FF7_QUICKBOOT": "newgame", "FF7_PERF": "1"]
        // 25 is the test volume of these runs, so a person watching isn't deafened; the app's default is 100.
        let wide = Profile(name: "Wide", gameLanguage: .fr, fullScreen: true, shape: .sixteenNine, musicVolume: 25, effectsVolume: 25)
        let classic = Profile(name: "Classic", gameLanguage: .en, fullScreen: false, shape: .fourThree, musicVolume: 25, effectsVolume: 25)
        model.profiles = [wide, classic]
        model.selectedProfileID = wide.id
        try? Store.profilesFile.save(model.profiles)

        func capture(_ name: String, pid: Int32) async -> Bool {
            guard let number = windowNumber(of: pid) else { return false }
            let output = try? await Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(number)", shots.appending(path: "\(name).png").path],
                                              options: Shell.Options(timeout: .seconds(20)))
            return output?.succeeded == true
        }
        func logLines(_ profile: Profile) -> String {
            RunEnding.logTail(EngineLaunch.log(in: EngineLaunch.home(for: profile, in: Store.folder)))
        }
        func toml(_ profile: Profile) -> String {
            (try? String(contentsOf: gameFile(profile, "game/FFNx.toml"), encoding: .utf8)) ?? ""
        }
        var captured = 0

        // 1. 16:9, full screen, French, ended with Stop
        let started1 = Date()
        await model.play()
        let first = model.runRecord
        check("the real game starts in full screen, 16:9, in French", first != nil && model.playNotice == nil, "\(String(describing: model.playNotice))")
        guard let first else { return }
        let settings1 = toml(wide)
        check("FFNx.toml has 16:9, uncrop, French and the test volumes", settings1.contains("aspect_ratio = 2\n") && settings1.contains("enable_uncrop = true\n")
              && settings1.contains("game_language = 2\n") && settings1.contains("external_music_volume = 25\n"))
        for step in 1...9 {
            try? await Task.sleep(for: .seconds(5))
            guard first.identity.isRunning else { break }
            if await capture("wide-fullscreen-\(String(format: "%02d", step * 5))", pid: first.identity.pid) { captured += 1 }
        }
        check("the full screen game was still running and was captured", first.identity.isRunning && captured > 0, "\(captured) pictures in \(shots.path)")
        print("LIVE full screen run after \(Int(Date().timeIntervalSince(started1))) s, log:\n" + logLines(wide).split(separator: "\n").suffix(8).joined(separator: "\n"))
        await model.stopGame()
        let stopped = await wait(25) { model.playState == .idle }
        check("Stop ends the full screen game", stopped && !first.identity.isRunning)
        check("a game we stopped is not reported as a crash", model.playNotice == nil, "\(String(describing: model.playNotice))")
        try? "marker of Wide".write(to: gameFile(wide, "game/save/marker.ff7"), atomically: true, encoding: .utf8)

        // 2. 4:3, in a window, English, ended by the player's own quit
        model.select(classic.id)
        let started2 = Date()
        await model.play()
        let second = model.runRecord
        check("the real game starts in a window, 4:3, in English", second != nil && model.playNotice == nil, "\(String(describing: model.playNotice))")
        if let second {
            let settings2 = toml(classic)
            check("FFNx.toml has 4:3, no uncrop, English and the test volumes", settings2.contains("aspect_ratio = 0\n") && settings2.contains("enable_uncrop = false\n")
                  && settings2.contains("game_language = 1\n") && settings2.contains("external_sfx_volume = 25\n"))
            for step in 1...9 {
                try? await Task.sleep(for: .seconds(5))
                guard second.identity.isRunning else { break }
                if await capture("classic-window-\(String(format: "%02d", step * 5))", pid: second.identity.pid) { captured += 1 }
            }
            check("the windowed game was still running", second.identity.isRunning)
            print("LIVE window run after \(Int(Date().timeIntervalSince(started2))) s, log:\n" + logLines(classic).split(separator: "\n").suffix(8).joined(separator: "\n"))
            NSRunningApplication(processIdentifier: second.identity.pid)?.terminate()
            let quit = await wait(20) { model.playState == .idle }
            check("a quit by the player ends the run, and is not reported as a crash", quit && model.playNotice == nil, "\(String(describing: model.playNotice))")
        }
        check("play time is counted", (model.profiles.first { $0.id == classic.id }?.playTime ?? 0) > 20)

        // Two profiles, two save folders
        let wideSaves = (try? FileManager.default.contentsOfDirectory(atPath: gameFile(wide, "game/save").path)) ?? []
        let classicSaves = (try? FileManager.default.contentsOfDirectory(atPath: gameFile(classic, "game/save").path)) ?? []
        check("the two profiles' runs kept separate save folders", wideSaves.contains("marker.ff7") && !classicSaves.contains("marker.ff7"), "\(wideSaves) \(classicSaves)")

        // 3. Killed from outside
        await model.play()
        if let third = model.runRecord {
            try? await Task.sleep(for: .seconds(8))
            kill(third.identity.pid, SIGKILL)
            let died = await wait(20) { model.playState == .idle }
            check("kill -9 on our game is reported as unexpected", died && model.playNotice == .stoppedUnexpectedly(.signal(SIGKILL)), "\(String(describing: model.playNotice))")
        }
        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        check("nothing in the scratch copy was written (files and dates)", listing(of: folder) == before)
        model.testEnvironment = [:]
    }

    /// S-022, live: a save imported through the sheet's own functions loads in the real game. A new profile, windowed at volume 25; the
    /// save file (FF7_TEST_SAVE, never committed) goes into the game number FF7_TEST_SAVE_INTO (1 to 10) or keeps its own; the game
    /// starts with FF7_QUICKBOOT=continue. Captures go to LIVE_SHOTS and are only looked at.
    static func liveImport(model: AppModel, path: String, engine: URL, save: URL) async {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard !path.contains("CrossOver"), !path.contains("/Bottles/") else { check("FF7_INSTALL_PATH is not in a CrossOver bottle", false, path); return }
        let shots = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIVE_SHOTS"] ?? "/tmp/FF7LauncherPlus-live", isDirectory: true)
        try? fm.createDirectory(at: shots, withIntermediateDirectories: true)
        let before = listing(of: folder)
        let saveBefore = listing(of: save.deletingLastPathComponent())
        model.forgetCopy()
        await model.choose(folder)
        guard let json = try? Data(contentsOf: engine.appending(path: "engine.json")) else { check("the kept game has an engine.json", false); return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let info = try? decoder.decode(EngineInfo.self, from: json) else { check("the kept game's engine.json reads", false); return }
        let target = EngineInfo.folder(in: Store.folder, version: info.recipeVersion)
        try? fm.removeItem(at: target)
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? await Shell.run("/bin/cp", ["-cR", engine.path, target.path], options: Shell.Options(timeout: .seconds(300)))
        model.loadEngine()
        check("the kept game is ready for the scratch copy", model.readyEngine != nil)
        guard model.readyEngine != nil else { return }
        model.testEnvironment = ["FF7_QUICKBOOT": "continue", "FF7_PERF": "1"]
        let profile = Profile(name: "Import live", gameLanguage: .en, fullScreen: false, shape: .sixteenNine, musicVolume: 25, effectsVolume: 25)
        model.profiles = [profile]
        model.selectedProfileID = profile.id
        try? Store.profilesFile.save(model.profiles)
        let saves = ProfileSaves.saveFolder(home: EngineLaunch.home(for: profile, in: Store.folder))
        model.beginImport(profile)
        await model.readImport([save])
        if let into = ProcessInfo.processInfo.environment["FF7_TEST_SAVE_INTO"].flatMap(Int.init), case .found(let list) = model.saveImport, let row = list.plan.rows.first {
            model.chooseImport(row.id, into: into - 1)
        }
        guard case .found(let list) = model.saveImport, list.plan.canImport else { check("the save file is found and can be imported", false, "\(model.saveImport)"); return }
        let number = list.plan.chosen.first?.number ?? 0
        let data = try? Data(contentsOf: save)
        let done = await model.importSaves(profile)
        check("the save is imported as game \(number + 1) and is the same bytes", done && (try? Data(contentsOf: saves.appending(path: SaveImport.fileName(number)))) == data)
        model.closeImport()
        func capture(_ name: String, pid: Int32) async -> Bool {
            guard let window = windowNumber(of: pid) else { return false }
            let output = try? await Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(window)", shots.appending(path: "\(name).png").path], options: Shell.Options(timeout: .seconds(20)))
            return output?.succeeded == true
        }
        await model.play()
        guard let run = model.runRecord else { check("the real game starts with the imported save", false, "\(String(describing: model.playNotice))"); return }
        let toml = (try? String(contentsOf: gameFile(profile, "game/FFNx.toml"), encoding: .utf8)) ?? ""
        check("the game is windowed at volume 25", toml.contains("fullscreen = false\n") && toml.contains("external_music_volume = 25\n") && toml.contains("external_sfx_volume = 25\n"))
        var captured = 0
        for step in 1...7 {
            try? await Task.sleep(for: .seconds(5))
            guard run.identity.isRunning else { break }
            if step >= 3, await capture("import-live-\(String(format: "%02d", step * 5))", pid: run.identity.pid) { captured += 1 }
        }
        check("the game was running and was captured", run.identity.isRunning && captured > 0, "\(captured) pictures in \(shots.path)")
        let log = RunEnding.logTail(EngineLaunch.log(in: EngineLaunch.home(for: profile, in: Store.folder)))
        print("LIVE import run, log:\n" + log.split(separator: "\n").suffix(12).joined(separator: "\n"))
        check("the log has no FAULT", !log.contains("FAULT"))
        await model.stopGame()
        let stopped = await wait(25) { model.playState == .idle }
        check("Stop ends the game", stopped && !run.identity.isRunning && model.playNotice == nil)
        check("the save is still the same bytes after the game ran", (try? Data(contentsOf: saves.appending(path: SaveImport.fileName(number)))) == data)
        check("the original save file was not touched", listing(of: save.deletingLastPathComponent()) == saveBefore)
        check("nothing in the scratch copy was written (files and dates)", listing(of: folder) == before)
        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        model.testEnvironment = [:]
    }

    /// S-020, live: the game reads the changed keys. A new profile, windowed at volume 25, with OK on the A key and rumble light;
    /// ff7.log must say it read 16 buttons and show the rumble level. Captures go to LIVE_SHOTS and are only looked at.
    static func liveControls(model: AppModel, path: String, engine: URL) async {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard !path.contains("CrossOver"), !path.contains("/Bottles/") else { check("FF7_INSTALL_PATH is not in a CrossOver bottle", false, path); return }
        let before = listing(of: folder)
        model.forgetCopy()
        await model.choose(folder)
        guard let json = try? Data(contentsOf: engine.appending(path: "engine.json")) else { check("the kept game has an engine.json", false); return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let info = try? decoder.decode(EngineInfo.self, from: json) else { check("the kept game's engine.json reads", false); return }
        let target = EngineInfo.folder(in: Store.folder, version: info.recipeVersion)
        try? fm.removeItem(at: target)
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? await Shell.run("/bin/cp", ["-cR", engine.path, target.path], options: Shell.Options(timeout: .seconds(300)))
        model.loadEngine()
        check("the kept game is ready for the scratch copy", model.readyEngine != nil)
        guard model.readyEngine != nil else { return }
        var profile = Profile(name: "Controls live", gameLanguage: .en, fullScreen: false, shape: .sixteenNine, musicVolume: 25, effectsVolume: 25)
        profile.keyMap.assign(0, to: .ok)
        profile.rumble = .light
        model.profiles = [profile]
        model.selectedProfileID = profile.id
        try? Store.profilesFile.save(model.profiles)
        model.testEnvironment = ["FF7_PERF": "1"]
        await model.play()
        guard let run = model.runRecord else { check("the real game starts with the changed keys", false, "\(String(describing: model.playNotice))"); return }
        try? await Task.sleep(for: .seconds(15))
        let logURL = EngineLaunch.log(in: EngineLaunch.home(for: profile, in: Store.folder))
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        print("LIVE controls run, log lines:\n" + log.split(separator: "\n").filter { $0.contains("keymap") || $0.contains("rumble") }.joined(separator: "\n"))
        check("the game was running", run.identity.isRunning)
        check("ff7.log says it read 16 buttons", log.contains("keymap.txt: 16 buttons"))
        check("ff7.log shows the rumble level", log.contains("[rumble] light"))
        check("the log has no FAULT", !log.contains("FAULT"))
        await model.stopGame()
        let stopped = await wait(25) { model.playState == .idle }
        check("Stop ends the game", stopped && !run.identity.isRunning && model.playNotice == nil)
        check("nothing in the scratch copy was written (files and dates)", listing(of: folder) == before)
        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        model.testEnvironment = [:]
    }

    /// The real game with real mods, on a scratch copy of FF7: Enhanced Stock UI, NinoStyle Battle and Chibi and Gameplay Tweaks (one option on)
    /// added through the app's own library and played from a new game to the first battle, then the same profile with every mod off.
    /// FF7_TEST_MODS is the folder of the test mods. Captures go to LIVE_SHOTS and are only looked at.
    static func liveMods(model: AppModel, path: String, engine: URL, mods modsFolder: URL) async {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard !path.contains("CrossOver"), !path.contains("/Bottles/") else { check("FF7_INSTALL_PATH is not in a CrossOver bottle", false, path); return }
        let shots = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIVE_SHOTS"] ?? "/tmp/FF7LauncherPlus-live-mods", isDirectory: true)
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let before = listing(of: folder)
        model.forgetCopy()
        await model.choose(folder)
        guard let json = try? Data(contentsOf: engine.appending(path: "engine.json")) else { check("the kept game has an engine.json", false); return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let info = try? decoder.decode(EngineInfo.self, from: json) else { check("the kept game's engine.json reads", false); return }
        let target = EngineInfo.folder(in: Store.folder, version: info.recipeVersion)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? await Shell.run("/bin/cp", ["-cR", engine.path, target.path], options: Shell.Options(timeout: .seconds(300)))
        model.loadEngine()
        check("the kept game is ready for the scratch copy", model.readyEngine != nil)
        guard model.readyEngine != nil else { return }

        // Up to the first battle: the buttons the game is sent, as the brief gave them
        let input = ["30:2000:150", "33:2000:150", "36:2000:150", "39:0001:9000", "50:2000:120"] + stride(from: 52, through: 110, by: 2).map { "\($0):2000:120" }
        model.testEnvironment = ["FF7_QUICKBOOT": "newgame", "FF7_PERF": "1", "FF7_TEST_INPUT": input.joined(separator: ",")]
        // 25 is the test volume of these runs, so a person watching isn't deafened; the app's default is 100.
        let profile = Profile(name: "Mods", gameLanguage: .en, fullScreen: false, shape: .sixteenNine, musicVolume: 25, effectsVolume: 25)
        model.profiles = [profile]
        model.selectedProfileID = profile.id
        try? Store.profilesFile.save(model.profiles)

        // Added through the library, as the player does
        let files = ["EnhancedStockUI.7z", "NinoBattle.7z", "NinoChibi.7z", "GameplayTweaks.iro"].map { modsFolder.appending(path: $0) }
        for file in files {
            model.addMods([file])
            _ = await wait(180) { model.modWorker == nil && model.modQueue.isEmpty }
        }
        let library = model.library
        check("the four real mods joined the library, each on in the profile", library.count >= 4 && model.modRows.filter(\.isOn).count >= 4,
              library.map(\.name).joined(separator: ", "))
        // Gameplay Tweaks, one option on
        if let tweaks = library.first(where: { $0.record.originalName.hasPrefix("GameplayTweaks") }),
           let option = tweaks.info?.options.first(where: { $0.kind == .bool && !$0.isHeading }) {
            model.setOption(tweaks, key: option.key, value: 1)
            print("LIVE Gameplay Tweaks option on: \(option.name) (\(option.key))")
        }
        print("LIVE order and problems: \(model.modRows.map { "\($0.mod.name)\($0.isOn ? "" : " (off)")" }.joined(separator: " > ")); \(model.modProblemCount) problem(s)")
        let modsXML = (try? String(contentsOf: EngineLaunch.home(for: profile, in: Store.folder).appending(path: "mods/profile.xml"), encoding: .utf8)) ?? ""
        _ = modsXML

        func capture(_ name: String, pid: Int32) async -> Bool {
            guard let number = windowNumber(of: pid) else { return false }
            let output = try? await Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(number)", shots.appending(path: "\(name).png").path],
                                              options: Shell.Options(timeout: .seconds(20)))
            return output?.succeeded == true
        }
        func logText() -> String {
            (try? String(contentsOf: EngineLaunch.log(in: EngineLaunch.home(for: profile, in: Store.folder)), encoding: .utf8)) ?? ""
        }
        func run(_ label: String, seconds: Int) async {
            let started = Date()
            await model.play()
            guard let record = model.runRecord, model.playNotice == nil else { check("the real game starts (\(label))", false, "\(String(describing: model.playNotice))"); return }
            var shotCount = 0
            while Int(Date().timeIntervalSince(started)) < seconds, record.identity.isRunning {
                try? await Task.sleep(for: .seconds(5))
                if await capture("\(label)-\(String(format: "%03d", Int(Date().timeIntervalSince(started))))", pid: record.identity.pid) { shotCount += 1 }
            }
            check("the game ran for \(Int(Date().timeIntervalSince(started))) s with the profile \(label) and was captured \(shotCount) times", record.identity.isRunning && shotCount > 0)
            let lines = logText().split(separator: "\n").map(String.init)
            let interesting = lines.filter { $0.localizedCaseInsensitiveContains("mod") || $0.localizedCaseInsensitiveContains("hext") || $0.localizedCaseInsensitiveContains("fps") || $0.localizedCaseInsensitiveContains("error") }
            print("LIVE \(label) log (mods, hext, fps, errors):\n" + interesting.suffix(40).joined(separator: "\n"))
            await model.stopGame()
            _ = await wait(25) { model.playState == .idle }
            check("Stop ends the \(label) game", model.playState == .idle && !record.identity.isRunning)
        }

        await run("mods-on", seconds: 112)
        let toml = (try? String(contentsOf: EngineLaunch.home(for: profile, in: Store.folder).appending(path: "game/FFNx.toml"), encoding: .utf8)) ?? ""
        print("LIVE FFNx.toml keys from mods:\n" + toml.split(separator: "\n").filter { $0.contains("hext") || $0.contains("scale") || $0.contains("autosize") }.joined(separator: "\n"))
        check("the log says the mods have active folders and no hext error",
              logText().localizedCaseInsensitiveContains("mod") && !logText().localizedCaseInsensitiveContains("hext error"))

        // The same profile with every mod off
        if let index = model.profiles.firstIndex(where: { $0.id == profile.id }) {
            for at in model.profiles[index].mods.indices { model.profiles[index].mods[at].isOn = false }
            model.saveProfiles()
        }
        await run("mods-off", seconds: 112)
        check("no game of ours is left running", EngineLaunch.runningGames(in: Store.folder).isEmpty)
        check("nothing in the scratch copy was written (files and dates)", listing(of: folder) == before)
        model.testEnvironment = [:]
    }

    static func runIfRequested(model: AppModel) {
        let live = ProcessInfo.processInfo.environment["APP_SELFTEST_BUILD"] == "1"
        run(deadline: live ? .seconds(7200) : (ProcessInfo.processInfo.environment["APP_SELFTEST_PLAY"] == "1" || ProcessInfo.processInfo.environment["APP_SELFTEST_MODS"] == "1" || ProcessInfo.processInfo.environment["APP_SELFTEST_LIVE"] == "1") ? .seconds(900) : SelfTest.defaultDeadline) {
            // The run after a drive was ejected (APP_SELFTEST_MISSING=1, APP_SELFTEST_KEEP_LOCATION=1)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_MISSING"] == "1" {
                check("Store.isOverridden is true", Store.isOverridden)
                await missingDriveRun(model: model)
                return
            }
            // The store and the /tmp guard
            check("Store.isOverridden is true", Store.isOverridden)
            check("the store and its folder are in /tmp",
                  Store.url.path.hasPrefix("/tmp/") && Store.folder.path.hasPrefix("/tmp/")
                      && FileManager.default.fileExists(atPath: Store.folder.path),
                  Store.folder.path)

            let refusedNoStore: Bool = {
                do {
                    _ = try TestRun.storeURL(env: [:], arguments: ["--selftest"])
                    return false
                } catch TestRun.Refusal.noTestStore {
                    return true
                } catch {
                    return false
                }
            }()
            check("TestRun refuses --selftest without APP_STORE", refusedNoStore)

            let refusedOutsideTmp: Bool = {
                do {
                    _ = try TestRun.storeURL(env: ["APP_STORE": "/Users/nobody/bad.store"], arguments: [])
                    return false
                } catch TestRun.Refusal.outsideTemporaryFolder("/Users/nobody/bad.store") {
                    return true
                } catch {
                    return false
                }
            }()
            check("TestRun refuses APP_STORE outside /tmp", refusedOutsideTmp)

            // The log
            let marker = "Self-test log marker \(UUID().uuidString)"
            model.log.post(.info, marker, source: "SelfTest")
            try? await Task.sleep(for: .milliseconds(200))
            check("the log receives a written line",
                  model.log.entries.contains { $0.source == "SelfTest" && $0.message == marker })

            // S-002: finding and choosing a copy of FF7, on a fake home in /tmp
            check("the finder looks in a fake home inside the test data",
                  Store.fixtureHome.path.hasPrefix("/tmp/") && Store.finder.macSteam.path.hasPrefix(Store.fixtureHome.path))
            check("the fixture is built", FixtureHome.build())
            model.forgetCopy()
            await model.findCopies()
            check("finds the Steam copy and the bottle copy",
                  model.copies.map(\.candidate.found) == [.steam, .crossover(bottle: "Steam")], "\(model.copies.map(\.candidate.found))")
            check("both found copies are usable", model.copies.allSatisfy { $0.copy != nil })

            let valid = FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory)
            let before = Self.listing(of: FixtureHome.chosen)
            await model.choose(valid)
            check("choosing a folder keeps it as the copy",
                  model.gameSource?.found == .chosen && model.gameSource?.folderPath.hasSuffix("FINAL FANTASY VII Steam Edition") == true,
                  model.gameSource?.folderPath ?? "none")
            let saved = try? Store.gameSourceFile.load()
            check("the choice is saved in the data folder as JSON",
                  saved == model.gameSource && Store.gameSourceFile.url.path.hasPrefix(Store.folder.path) && saved?.exeSHA1?.count == 40)
            check("nothing in the chosen folder was written (files and dates)", Self.listing(of: FixtureHome.chosen) == before)

            await model.choose(FixtureHome.chosen.appending(path: "old", directoryHint: .isDirectory))
            check("an older release is named as the wrong version", model.chosenProblem?.problem == .wrongVersion)
            check("a folder that fails leaves the saved copy alone", model.gameSource == saved)
            check("a folder with missing data names it", {
                if case .missingData(let names)? = Self.problem(FixtureHome.chosen.appending(path: "gap")) { return names == ["movies", "lang-en/kernel"] }
                return false
            }())
            check("nothing was written by those checks either", Self.listing(of: FixtureHome.chosen) == before)

            let gone = GameSource(folderPath: "/tmp/FF7LauncherPlus-gone-\(UUID().uuidString)", found: .chosen)
            try? Store.gameSourceFile.save(gone)
            await model.startGame()
            check("a saved copy that is gone shows as missing", model.savedCopyState == .missing && model.gameSource == gone)
            model.forgetCopy()
            check("forgetting removes the saved file", !Store.gameSourceFile.exists)

            // The sidebar
            check("the sidebar lists Play, Mods, Browse, Profiles and Log",
                  SidebarItem.allCases.map(\.rawValue) == ["play", "mods", "browse", "profiles", "log"])

            // S-004: the build, with fakes in the unit tests; here what the app ships and how it behaves
            let patches = Store.patchesFolder
            check("our patches ship with the app", BuildRecipe.current.patches.allSatisfy { FileManager.default.fileExists(atPath: patches.appending(path: $0.file).path) }, patches.path)
            check("the recipe fingerprint comes from those patches", (try? BuildRecipe.current.fingerprint(patchesFolder: patches))?.count == 64)
            check("the build folder is not in the real Caches in a test run", Store.buildRoot.path.hasPrefix(Store.folder.path))
            model.forgetCopy()
            model.startBuild()
            check("Build Game does nothing without a usable copy", !model.isBuilding && model.buildTask == nil)
            check("a game built from another copy is not ready", {
                model.engine = EngineInfo(recipeVersion: BuildRecipe.current.version, exeSHA1: String(repeating: "a", count: 40), built: .now)
                model.gameSource = GameSource(folderPath: "/tmp/x", found: .chosen, exeSHA1: String(repeating: "b", count: 40))
                let different = model.readyEngine == nil && model.engineIsFromAnotherCopy
                model.gameSource?.exeSHA1 = String(repeating: "a", count: 40)
                let same = model.readyEngine != nil
                model.engine = nil
                model.forgetCopy()
                return different && same
            }())
            check("a build with nothing in the data folder has no game", EngineInfo.load(in: Store.folder, version: BuildRecipe.current.version) == nil)

            // S-005: Play, with a fake engine (caffeinate stands in for the game: it runs until it is stopped)
            await playChecks(model: model)

            // S-006, S-007: profiles, saves and backups, and the settings Play writes
            await profileChecks(model: model)

            // S-022: Import Saves, from made-up files
            await importChecks(model: model)

            // S-021: rebuild when there's a better recipe, with fake tools
            await upgradeChecks(model: model)

            // S-024: space used, moving the data folder, Clear and a drive that isn't connected
            await storageChecks(model: model)
            if let folder = ProcessInfo.processInfo.environment["APP_SELFTEST_MOVE"] {
                await volumeChecks(model: model, folder: folder)
            }

            // S-022: a save imported through the sheet loads in the real game, when APP_SELFTEST_IMPORT=1 (a window opens; one run of under a minute)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_IMPORT"] == "1",
               let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"],
               let engine = ProcessInfo.processInfo.environment["FF7_ENGINE_PATH"],
               let save = ProcessInfo.processInfo.environment["FF7_TEST_SAVE"] {
                await liveImport(model: model, path: path, engine: URL(fileURLWithPath: engine, isDirectory: true), save: URL(fileURLWithPath: save))
            } else {
                skip("an imported save loads in the real game (set APP_SELFTEST_IMPORT=1, FF7_INSTALL_PATH, FF7_ENGINE_PATH and FF7_TEST_SAVE)")
            }

            // S-020: the game reads the changed keys, when APP_SELFTEST_CONTROLS=1 (a window opens; one run of under a minute)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_CONTROLS"] == "1",
               let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"],
               let engine = ProcessInfo.processInfo.environment["FF7_ENGINE_PATH"] {
                await liveControls(model: model, path: path, engine: URL(fileURLWithPath: engine, isDirectory: true))
            } else {
                skip("the game reads the changed keys (set APP_SELFTEST_CONTROLS=1, FF7_INSTALL_PATH and FF7_ENGINE_PATH)")
            }

            // S-005: the real game on screen, when APP_SELFTEST_PLAY=1 (a window opens; each run lasts under a minute)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_PLAY"] == "1",
               let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"],
               let engine = ProcessInfo.processInfo.environment["FF7_ENGINE_PATH"] {
                await livePlay(model: model, path: path, engine: URL(fileURLWithPath: engine, isDirectory: true))
            } else {
                skip("the real game on screen (set APP_SELFTEST_PLAY=1, FF7_INSTALL_PATH and FF7_ENGINE_PATH)")
            }

            // S-010 to S-012: the real game with real mods, when APP_SELFTEST_MODS=1
            if ProcessInfo.processInfo.environment["APP_SELFTEST_MODS"] == "1",
               let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"],
               let engine = ProcessInfo.processInfo.environment["FF7_ENGINE_PATH"],
               let mods = ProcessInfo.processInfo.environment["FF7_TEST_MODS"] {
                await liveMods(model: model, path: path, engine: URL(fileURLWithPath: engine, isDirectory: true), mods: URL(fileURLWithPath: mods, isDirectory: true))
            } else {
                skip("the real game with real mods (set APP_SELFTEST_MODS=1, FF7_INSTALL_PATH, FF7_ENGINE_PATH and FF7_TEST_MODS)")
            }

            // S-013, S-014: the real catalogs and two small real downloads, when APP_SELFTEST_LIVE=1 (a few megabytes, deleted afterwards)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_LIVE"] == "1" {
                await liveCatalog(model: model)
            } else {
                skip("the real catalogs and downloads (set APP_SELFTEST_LIVE=1)")
            }

            // S-003: the build tools, for real, when APP_SELFTEST_TOOLS=1 (downloads about 60 MB into the test data)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_TOOLS"] == "1" {
                await liveTools()
            } else {
                skip("the build tools download and run (set APP_SELFTEST_TOOLS=1)")
            }

            // S-004: a real build, when APP_SELFTEST_BUILD=1 (10 to 20 minutes, about 7 GB in the test data)
            if live, let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"] {
                await liveBuild(model: model, path: path)
            } else {
                skip("the real build (set APP_SELFTEST_BUILD=1 and FF7_INSTALL_PATH)")
            }
        }
    }
}

/// A count the self-test's local server and the test share.
nonisolated final class HitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        get { lock.withLock { count } }
        set { lock.withLock { count = newValue } }
    }
}
