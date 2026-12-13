import AppKit
import AppTestKit
import FF7LauncherPlusKit
import ProcessKit
import SwiftUI

enum Snapshot {
    static func runIfRequested(model: AppModel, openSettings: OpenSettingsAction) {
        guard let run = SnapshotRun.requested(layoutData: { GridProbes.shared.layoutData(window: $0) }) else { return }
        Task {
            await run.start()
            await run.shootPages(SidebarItem.allCases.map(\.rawValue)) {
                model.sidebar = SidebarItem(rawValue: $0)!
            }
            // S-002: the Play page's states, on the fake home in /tmp
            let name = "FINAL FANTASY VII Steam Edition"
            await run.shoot("play-found", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
            })
            await run.shoot("play-looking", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                model.copies = []
                model.isLooking = true
                model.showsLooking = true
            }, hide: {
                model.isLooking = false
                model.showsLooking = false
            })
            await run.shoot("play-none", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                model.copies = []
            })
            await run.shoot("play-wrong-version", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
                await model.choose(FixtureHome.chosen.appending(path: "old", directoryHint: .isDirectory))
            })
            await run.shoot("play-missing-data", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
                await model.choose(FixtureHome.chosen.appending(path: "gap", directoryHint: .isDirectory))
            })
            await run.shoot("play-chosen", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.choose(FixtureHome.chosen.appending(path: "valid/" + name, directoryHint: .isDirectory))
            })
            // S-004: the build's states, on the chosen copy
            let valid = FixtureHome.chosen.appending(path: "valid/" + name, directoryHint: .isDirectory)
            let started = Date(timeIntervalSince1970: 1_800_000_000)
            @MainActor func show(_ state: BuildState, engine: EngineInfo? = nil, page: SidebarItem = .play, step: BuildStep = .shaders) async {
                model.sidebar = page
                model.forgetCopy()
                await model.choose(valid)
                model.engine = engine
                model.build = state
                model.buildStep = step
                model.buildStepStarted = started
                model.frozenNow = started.addingTimeInterval(50)
            }
            @MainActor func reset() async {
                model.build = .idle
                model.engine = nil
                model.frozenNow = nil
                model.showBuildLog = false
                model.buildLogSeed = nil
            }
            let sha = FF7Fixture.sha1(of: FF7Fixture.exe())
            let built = EngineInfo(recipeVersion: BuildRecipe.current.version, exeSHA1: sha, built: started)
            await run.shoot("build-start", in: "states", show: { await show(.idle) }, hide: { await reset() })
            await run.shoot("build-building", in: "states", show: { await show(.building) }, hide: { await reset() })
            await run.shoot("build-building-tools", in: "states", show: { await show(.building, step: .tools) }, hide: { await reset() })
            await run.shoot("build-building-sidebar", in: "states", show: { await show(.building, page: .mods) }, hide: { await reset() })
            await run.shoot("build-canceled", in: "states", show: { await show(.canceled) }, hide: { await reset() })
            await run.shoot("build-failed", in: "states", show: { await show(.failed(BuildFailure(kind: .step(.compiling), detail: ""))) }, hide: { await reset() })
            await run.shoot("build-failed-download", in: "states", show: { await show(.failed(BuildFailure(kind: .toolsDownload, detail: ""))) }, hide: { await reset() })
            await run.shoot("build-failed-keeps-game", in: "states", show: { await show(.failed(BuildFailure(kind: .patch("03-fullscreen"), detail: "")), engine: built) }, hide: { await reset() })
            await run.shoot("build-tools-missing", in: "states", show: { await show(.toolsMissing) }, hide: { await reset() })
            await run.shoot("build-no-space", in: "states", show: { await show(.notEnoughSpace(needed: 15_000_000_000, available: 6_400_000_000)) }, hide: { await reset() })
            await run.shoot("build-done", in: "states", show: { await show(.idle, engine: built) }, hide: { await reset() })
            await run.shoot("build-another-copy", in: "states", show: {
                await show(.idle, engine: EngineInfo(recipeVersion: BuildRecipe.current.version, exeSHA1: String(repeating: "0", count: 40), built: started))
            }, hide: { await reset() })
            // S-005: Play, with a game ready
            let played = Profile(name: String(localized: "My Game"), lastPlayed: started, playTime: 5 * 3600 + 20 * 60)
            @MainActor func ready(state: PlayState = .idle, notice: PlayNotice? = nil, profile: Profile? = played) async {
                await show(.idle, engine: built)
                model.profiles = profile.map { [$0] } ?? []
                model.playState = state
                model.playNotice = notice            }
            @MainActor func unready() async {
                model.profiles = []
                model.playState = .idle
                model.playNotice = nil
                await reset()
            }
            await run.shoot("play-ready", in: "states", show: { await ready() }, hide: { await unready() })
            await run.shoot("play-first", in: "states", show: { await ready(profile: nil) }, hide: { await unready() })
            await run.shoot("play-playing", in: "states", show: { await ready(state: .playing(since: started)) }, hide: { await unready() })
            await run.shoot("play-stopped-unexpectedly", in: "states", show: { await ready(notice: .stoppedUnexpectedly(.signal(11))) }, hide: { await unready() })
            await run.shoot("play-drive-missing", in: "states", show: { await ready(notice: .copyMissing(valid.path)) }, hide: { await unready() })
            await run.shoot("build-log", in: "states", window: { WindowShot.mainWindow()?.attachedSheet }, show: {
                await show(.failed(BuildFailure(kind: .step(.compiling), detail: "")))
                model.buildLogSeed = "[app] Recipe \(BuildRecipe.current.version)\n== 7/8 compiling the app (the first time takes a while)\nFAILED: macos/CMakeFiles/ff7.dir/main.mm.o\nmain.mm:42:9: error: use of undeclared identifier 'frobnicate'\n[app] failed: The build stopped in compiling"
                model.showBuildLog = true
            }, hide: { await reset() })
            model.forgetCopy()
            await model.findCopies()

            if run.wants("settings") {
                await run.shootSettings(
                    tabs: SettingsTab.allCases.map(\.rawValue),
                    open: { openSettings() },
                    select: { model.settingsTab = SettingsTab(rawValue: $0)! }
                )
            }
            run.finish()
        }
    }
}
