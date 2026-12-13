import AppKit
import CoreGraphics
import AppTestKit
import FF7LauncherPlusKit
import Foundation
import LogKit
import ProcessKit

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
    static func fakeEngine(sha: String) throws -> EngineInfo {
        let info = EngineInfo(recipeVersion: BuildRecipe.current.version, exeSHA1: sha, built: Date(timeIntervalSince1970: 1_800_000_000))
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
        model.profiles = [Profile(name: String(localized: "My Game"), gameLanguage: .en)]
        try? Store.profilesFile.save(model.profiles)

        func capture(_ name: String, pid: Int32) async -> Bool {
            guard let number = windowNumber(of: pid) else { return false }
            let output = try? await Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(number)", shots.appending(path: "\(name).png").path],
                                              options: Shell.Options(timeout: .seconds(20)))
            return output?.succeeded == true
        }
        func logLines() -> String {
            let home = EngineLaunch.home(for: model.shownProfile, in: Store.folder)
            return RunEnding.logTail(EngineLaunch.log(in: home))
        }

        // 1. In a window, then a quit by the player (not our Stop)
        await model.play()
        let first = model.runRecord
        check("the real game starts in a window", first != nil && model.playNotice == nil, "\(String(describing: model.playNotice))")
        guard let first else { return }
        var captured = 0
        for second in stride(from: 6, through: 54, by: 4) {
            try? await Task.sleep(for: .seconds(4))
            guard first.identity.isRunning else { break }
            if await capture("window-\(String(format: "%02d", second))", pid: first.identity.pid) { captured += 1 }
        }
        check("the game was still running and its window was captured", first.identity.isRunning && captured > 0, "\(captured) pictures in \(shots.path)")
        print("LIVE log after the window run:\n" + logLines().split(separator: "\n").suffix(14).joined(separator: "\n"))
        NSRunningApplication(processIdentifier: first.identity.pid)?.terminate()
        let quit = await wait(20) { model.playState == .idle }
        check("a quit by the player ends the run", quit)
        print("LIVE normal quit: notice \(String(describing: model.playNotice))\n" + logLines().split(separator: "\n").suffix(5).joined(separator: "\n"))
        check("a normal quit is not reported as a crash", model.playNotice == nil, "\(String(describing: model.playNotice))")
        check("play time is counted", (model.profiles.first?.playTime ?? 0) > 20, "\(model.profiles.first?.playTime ?? 0) s")

        // 2. Full screen, in French, ended with Stop
        model.profiles[0].fullScreen = true
        model.profiles[0].gameLanguage = .fr
        await model.play()
        let second = model.runRecord
        check("the real game starts in full screen", second != nil && model.playNotice == nil, "\(String(describing: model.playNotice))")
        if let second {
            for step in 1...4 {
                try? await Task.sleep(for: .seconds(5))
                if await capture("fullscreen-\(step)", pid: second.identity.pid) { captured += 1 }
            }
            await model.stopGame()
            let stopped = await wait(25) { model.playState == .idle }
            check("Stop ends the full screen game", stopped && !second.identity.isRunning)
            check("a game we stopped is not reported as a crash", model.playNotice == nil, "\(String(describing: model.playNotice))")
        }
        model.profiles[0].fullScreen = false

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

    static func runIfRequested(model: AppModel) {
        let live = ProcessInfo.processInfo.environment["APP_SELFTEST_BUILD"] == "1"
        run(deadline: live ? .seconds(7200) : ProcessInfo.processInfo.environment["APP_SELFTEST_PLAY"] == "1" ? .seconds(600) : SelfTest.defaultDeadline) {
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

            // S-005: the real game on screen, when APP_SELFTEST_PLAY=1 (a window opens; each run lasts under a minute)
            if ProcessInfo.processInfo.environment["APP_SELFTEST_PLAY"] == "1",
               let path = ProcessInfo.processInfo.environment["FF7_INSTALL_PATH"],
               let engine = ProcessInfo.processInfo.environment["FF7_ENGINE_PATH"] {
                await livePlay(model: model, path: path, engine: URL(fileURLWithPath: engine, isDirectory: true))
            } else {
                skip("the real game on screen (set APP_SELFTEST_PLAY=1, FF7_INSTALL_PATH and FF7_ENGINE_PATH)")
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
