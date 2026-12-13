import AppKit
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

    static func runIfRequested(model: AppModel) {
        let live = ProcessInfo.processInfo.environment["APP_SELFTEST_BUILD"] == "1"
        run(deadline: live ? .seconds(7200) : SelfTest.defaultDeadline) {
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
