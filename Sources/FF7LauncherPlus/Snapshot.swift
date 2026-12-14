import AppKit
import AppTestKit
import FF7LauncherPlusKit
import FF7Mods
import LauncherKitUI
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
            // S-021: rebuild when there's a better recipe. The older game is in use, so Play shows with the card.
            let older = EngineInfo(recipeVersion: "2026.12.9.1", exeSHA1: sha, built: started)
            @MainActor func rebuild(_ state: BuildState, engine: EngineInfo? = older, playState: PlayState = .idle) async {
                await show(state, engine: engine)
                model.profiles = [played]
                model.playState = playState
            }
            await run.shoot("upgrade-available", in: "states", show: { await rebuild(.idle) }, hide: { await unready() })
            await run.shoot("upgrade-rebuilding", in: "states", show: { await rebuild(.building) }, hide: { await unready() })
            await run.shoot("upgrade-rebuilding-tools", in: "states", show: { await rebuild(.building) ; model.buildStep = .tools }, hide: { await unready() })
            await run.shoot("upgrade-failed", in: "states", show: { await rebuild(.failed(BuildFailure(kind: .step(.compiling), detail: ""))) }, hide: { await unready() })
            await run.shoot("upgrade-canceled", in: "states", show: { await rebuild(.canceled) }, hide: { await unready() })
            await run.shoot("upgrade-ready", in: "states", show: { await rebuild(.ready(waiting: false), engine: built) }, hide: { await unready() })
            await run.shoot("upgrade-ready-waiting", in: "states", show: {
                await rebuild(.ready(waiting: true), playState: .playing(since: started))
            }, hide: { await unready() })
            await run.shoot("build-log", in: "states", window: { WindowShot.mainWindow()?.attachedSheet }, show: {
                await show(.failed(BuildFailure(kind: .step(.compiling), detail: "")))
                model.buildLogSeed = "[app] Recipe \(BuildRecipe.current.version)\n== 7/8 compiling the app (the first time takes a while)\nFAILED: macos/CMakeFiles/ff7.dir/main.mm.o\nmain.mm:42:9: error: use of undeclared identifier 'frobnicate'\n[app] failed: The build stopped in compiling"
                model.showBuildLog = true
            }, hide: { await reset() })
            // S-006: profiles and save backups
            // The table says "3 days ago", so these dates are relative to now, in whole days.
            var tablePlayed = played
            tablePlayed.lastPlayed = Date().addingTimeInterval(-86400)
            let chibi = Profile(name: "Chibi run", gameLanguage: .fr, mods: [.init(modID: "chibi"), .init(modID: "battle"), .init(modID: "ui", isOn: false)],
                                lastPlayed: Date().addingTimeInterval(-3 * 86400), playTime: 12 * 3600 + 5 * 60, shape: .sixteenTen)
            let wide = Profile(name: "Widescreen test", mods: [.init(modID: "ui")], shape: .twentyOneNine)
            let several = [tablePlayed, chibi, wide]
            @MainActor func profilesPage(selected: Int = 0, message: ProfileMessage? = nil) async {
                await ready(profile: nil)
                model.profiles = several
                model.selectedProfileID = several[selected].id
                model.sidebar = .profiles
                model.profileMessage = message
            }
            @MainActor func profilesDone() async {
                model.profileMessage = nil
                model.selectedProfileID = nil
                model.backupsFor = nil
                await unready()
            }
            await run.shoot("profiles-several", in: "states", show: { await profilesPage(selected: 1) }, hide: { await profilesDone() })
            await run.shoot("profiles-refused", in: "states", show: {
                await profilesPage(message: .failed(String(localized: "“\(played.name)” can’t be deleted while its game is running. Stop the game first.")))
            }, hide: { await profilesDone() })
            await run.shoot("play-several", in: "states", show: {
                await ready(profile: nil)
                model.profiles = several
                model.selectedProfileID = chibi.id
            }, hide: { await profilesDone() })
            await run.shoot("play-backup-failed", in: "states", show: {
                await ready(notice: .backupFailed(String(localized: "The backup could not be finished: the disk is full.")))
            }, hide: { await unready() })
            let savesHome = EngineLaunch.home(for: played, in: Store.folder)
            @MainActor func savesSheet(withBackups: Bool) async {
                await ready(profile: tablePlayed)
                model.sidebar = .profiles
                try? FileManager.default.removeItem(at: savesHome)
                if withBackups {
                    let fm = FileManager.default
                    try? fm.createDirectory(at: ProfileSaves.saveFolder(home: savesHome), withIntermediateDirectories: true)
                    try? fm.createDirectory(at: ProfileSaves.savestates(home: savesHome), withIntermediateDirectories: true)
                    try? Data(count: 2_000).write(to: ProfileSaves.saveFolder(home: savesHome).appending(path: "save00.ff7"))
                    try? Data(count: 3_000).write(to: ProfileSaves.savestates(home: savesHome).appending(path: "one.state"))
                    _ = try? await ProfileSaves.backUp(home: savesHome, profileName: played.name, date: started.addingTimeInterval(-7200))
                    _ = try? await ProfileSaves.backUp(home: savesHome, profileName: played.name, label: String(localized: "before play"), date: started.addingTimeInterval(-3600))
                    _ = try? await ProfileSaves.backUp(home: savesHome, profileName: played.name, label: String(localized: "before restore"), date: started)
                }
                model.showBackups(played)
            }
            await run.shoot("saves-sheet-empty", in: "states", window: { WindowShot.mainWindow()?.attachedSheet }, show: { await savesSheet(withBackups: false) },
                            hide: { model.backupsFor = nil; try? FileManager.default.removeItem(at: savesHome); await unready() })
            await run.shoot("saves-sheet", in: "states", window: { WindowShot.mainWindow()?.attachedSheet }, show: { await savesSheet(withBackups: true) },
                            hide: { model.backupsFor = nil; try? FileManager.default.removeItem(at: savesHome); await unready() })
            // S-022: Import Saves, with made-up save files in /tmp (never a real save)
            let packFolder = Store.folder.appending(path: "fixture-saves", directoryHint: .isDirectory)
            @MainActor func importSheet(read: Bool, current: Bool = true, replaceFirst: Bool = false, choose: [URL]? = nil) async {
                await ready(profile: tablePlayed)
                model.sidebar = .profiles
                try? FileManager.default.removeItem(at: savesHome)
                try? FileManager.default.removeItem(at: packFolder)
                if current {
                    _ = try? SaveImport.apply([(0, SaveFixture.Spec(number: 0, saves: 3, level: 20, seconds: 4000, place: "Kalm").data),
                                               (5, SaveFixture.Spec(number: 5, saves: 2, level: 9, seconds: 900, place: "Midgar").data)], home: savesHome)
                }
                _ = try? SaveFixture.write(in: packFolder)
                model.beginImport(played)
                if read {
                    await model.readImport(choose ?? [packFolder])
                    if replaceFirst, case .found(var list) = model.saveImport {
                        list.plan.choose(0, for: list.plan.rows[0].id)
                        model.saveImport = .found(list)
                    }
                }
            }
            @MainActor func importDone() async {
                model.closeImport()
                model.importError = nil
                model.playState = .idle
                model.startingProfileID = nil
                try? FileManager.default.removeItem(at: savesHome)
                try? FileManager.default.removeItem(at: packFolder)
                await unready()
            }
            let sheet: @MainActor () -> NSWindow? = { WindowShot.mainWindow()?.attachedSheet }
            await run.shoot("import-saves", in: "states", window: sheet, show: { await importSheet(read: true, replaceFirst: true) }, hide: { await importDone() })
            await run.shoot("import-saves-choose", in: "states", window: sheet, show: { await importSheet(read: false) }, hide: { await importDone() })
            await run.shoot("import-saves-nothing-found", in: "states", window: sheet, show: {
                let empty = Store.folder.appending(path: "fixture-saves-empty", directoryHint: .isDirectory)
                try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
                await importSheet(read: true, choose: [empty])
            }, hide: { try? FileManager.default.removeItem(at: Store.folder.appending(path: "fixture-saves-empty")); await importDone() })
            await run.shoot("import-saves-failed", in: "states", window: sheet, show: {
                await importSheet(read: true, replaceFirst: true)
                model.importError = String(localized: "The saves could not be imported. Nothing was changed.") + " " + AppModel.message(for: .write("the disk is full"), file: "")
            }, hide: { await importDone() })
            await run.shoot("import-saves-running", in: "states", window: sheet, show: {
                await importSheet(read: true)
                model.startingProfileID = played.id
                model.playState = .starting
            }, hide: { await importDone() })
            await run.shoot("import-saves-done", in: "states", window: sheet, show: {
                await importSheet(read: true, replaceFirst: true)
                await model.importSaves(played)
            }, hide: { await importDone() })
            // S-010: the Mods page, with made-up mods added through the library
            let modsRoot = Store.folder.appending(path: "fixture-mods", directoryHint: .isDirectory)
            @MainActor func resetMods() {
                try? FileManager.default.removeItem(at: ModLibrary.folder(in: Store.folder))
                try? FileManager.default.removeItem(at: modsRoot)
                model.library = []
                model.modSelection = nil
                model.modMessage = nil
                model.modAdding = nil
                model.profiles = []
            }
            @MainActor func fillMods(_ specs: [ModFixture.Spec], on: Int, selected: Int?) async {
                resetMods()
                var ids: [String] = []
                for spec in specs {
                    guard let url = try? ModFixture.write(spec, in: modsRoot), let added = try? await ModAdder.add(url, to: Store.folder) else { continue }
                    ids += added.added.map(\.record.id)
                }
                model.library = ModLibrary.load(in: Store.folder)
                var profile = tablePlayed
                profile.mods = ids.prefix(on).map { Profile.ModEntry(modID: $0) }
                model.profiles = [profile]
                model.selectedProfileID = profile.id
                model.sidebar = .mods
                model.modSelection = selected.flatMap { ids.indices.contains($0) ? ids[$0] : nil }
            }
            let madeUp: [ModFixture.Spec] = {
                var a = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-000000000001", name: "Aurora Textures")
                a.version = "1.2"; a.description = "Sharper pictures for the field and the menus.\nMade up for snapshots."; a.color = (0.2, 0.55, 0.45)
                var b = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-000000000002", name: "Pocket Models")
                b.version = "2.0"; b.author = "Another Author"; b.category = "Models"; b.color = (0.55, 0.4, 0.2)
                var c = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-000000000003", name: "Soft Fonts")
                c.version = "0.9"; c.category = "User Interface"; c.color = (0.35, 0.35, 0.6)
                var d = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-000000000004", name: "Jobs Demo")
                d.category = "Gameplay"; d.extra = "<LoadLibrary>Jobs.dll</LoadLibrary>"; d.color = (0.6, 0.3, 0.3)
                d.description = "Loads a Windows library."
                var e = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-000000000005", name: "Quiet Music")
                e.category = "Music"; e.color = (0.3, 0.5, 0.6)
                return [a, b, c, d, e]
            }()
            var withRules = madeUp
            withRules[1].extra = "<OrderConstraints><Before>aaaaaaaa-0000-0000-0000-000000000001</Before></OrderConstraints>"
            withRules[2].extra = "<Compatibility><Require ModID='aaaaaaaa-0000-0000-0000-0000000000ff'>Base Textures</Require></Compatibility>"
            withRules[4].extra = "<Compatibility><Forbid ModID='aaaaaaaa-0000-0000-0000-000000000001'>Aurora Textures</Forbid></Compatibility>"
            var withOptions = madeUp
            withOptions[0].images = ["style-original.png", "style-painted.png"]
            withOptions[0].extra = """
            <ConfigOption><Name>=== Pictures</Name><ID>head</ID><Type>Bool</Type><Default>0</Default></ConfigOption>
            <ConfigOption><Name>Style</Name><ID>Style</ID><Type>List</Type><Default>1</Default><Description>How the pictures look.</Description>
              <Option Value="1" Name="Original" PreviewFile="style-original.png"/><Option Value="2" Name="Painted" PreviewFile="style-painted.png"/></ConfigOption>
            <ConfigOption><Name>Fine detail</Name><ID>Detail</ID><Type>Bool</Type><Default>1</Default><Description>Adds detail to painted pictures.</Description></ConfigOption>
            <ConfigOption><Name>Soft edges</Name><ID>Soft</ID><Type>Bool</Type><Default>0</Default><Description>Rounds the corners of menu windows.</Description></ConfigOption>
            <ModFolder Folder="painted"><ActiveWhen><And><Option>style = 2</Option><Option>detail = 1</Option></And></ActiveWhen></ModFolder>
            """
            await run.shoot("mod-options", in: "states", show: { await fillMods(withOptions, on: 3, selected: 0) }, hide: { resetMods() })
            await run.shoot("mod-options-playing", in: "states", show: {
                await fillMods(withOptions, on: 3, selected: 0)
                model.startingProfileID = model.currentProfile?.id
                model.playState = .starting
            }, hide: { model.playState = .idle; model.startingProfileID = nil; resetMods() })
            await run.shoot("mods-problems", in: "states", show: { await fillMods(withRules, on: 5, selected: 1) }, hide: { resetMods() })
            await run.shoot("mods-empty", in: "states", show: { resetMods(); model.profiles = [tablePlayed]; model.selectedProfileID = tablePlayed.id; model.sidebar = .mods }, hide: { resetMods() })
            await run.shoot("mods-adding", in: "states", show: {
                resetMods(); model.profiles = [tablePlayed]; model.selectedProfileID = tablePlayed.id; model.sidebar = .mods
                model.modAdding = ModAddState(name: "Aurora Textures.7z", stage: .unpacking, waiting: 1)
            }, hide: { resetMods() })
            await run.shoot("mods-not-a-mod", in: "states", show: {
                resetMods(); model.profiles = [tablePlayed]; model.selectedProfileID = tablePlayed.id; model.sidebar = .mods
                model.modMessage = AppModel.message(for: .notAMod(.nothingInside), file: "Notes.zip")
            }, hide: { resetMods() })
            await run.shoot("mods-several", in: "states", show: { await fillMods(madeUp, on: 3, selected: 0) }, hide: { resetMods() })
            await run.shoot("mods-windows-code", in: "states", show: { await fillMods(madeUp, on: 3, selected: 3) }, hide: { resetMods() })
            // S-013: the catalog, made up, with no network
            let catalogDate = Date(timeIntervalSince1970: 1_800_000_000)
            model.ensureCatalogStore()
            for picture in CatalogFixture.pictures() { await model.pictures?.seed(picture.data, for: picture.address) }
            @MainActor func browse(mods: [CatalogMod] = CatalogFixture.mods(), selected: Int? = nil, query: String = "", failed: Bool = false, loaded: Bool = true) {
                model.catalogFrozen = true
                model.sidebar = .browse
                model.catalog = mods
                model.catalogDate = mods.isEmpty ? nil : catalogDate
                model.catalogFailed = failed
                model.catalogLoaded = loaded
                model.browseQuery = query
                model.browseSelection = selected.flatMap { mods.indices.contains($0) ? mods[$0].id : nil }
            }
            @MainActor func browseDone() {
                model.catalog = []; model.catalogDate = nil; model.catalogFailed = false; model.catalogLoaded = false
                model.browseQuery = ""; model.browseCategory = nil; model.browseSelection = nil; model.catalogFrozen = false
            }
            await run.shoot("browse-list", in: "states", show: { browse() }, hide: { browseDone() })
            await run.shoot("browse-details", in: "states", show: { browse(selected: 0) }, hide: { browseDone() })
            await run.shoot("browse-search", in: "states", show: { browse(selected: 1, query: "models") }, hide: { browseDone() })
            await run.shoot("browse-nothing-found", in: "states", show: { browse(query: "zzzz") }, hide: { browseDone() })
            await run.shoot("browse-offline", in: "states", show: { browse(selected: 0, failed: true) }, hide: { browseDone() })
            await run.shoot("browse-loading", in: "states", show: { browse(mods: [], loaded: false) }, hide: { browseDone() })
            await run.shoot("browse-no-copy", in: "states", show: { browse(mods: [], failed: true) }, hide: { browseDone() })
            // S-015: what we found about Windows code, with no network
            let found = CatalogFixture.mods()
            @MainActor func checked(_ index: Int, _ result: ModCheckResult?, checking: Bool = false) {
                browse(selected: index)
                model.checks = [:]
                model.checking = []
                // Rows show a mark once known: the other mods' answers are known too.
                model.checks[ModChecker.key(found[3])] = ModCheckResult(verdict: .needsWindowsCode, evidence: ["LoadLibrary: Jobs.dll"])
                model.checks[ModChecker.key(found[2])] = ModCheckResult(verdict: .couldNotCheck, why: .unsupportedFormat("7z"))
                if let result { model.checks[ModChecker.key(found[index])] = result }
                if checking { model.checks[ModChecker.key(found[index])] = nil; model.checking = [ModChecker.key(found[index])] }
            }
            @MainActor func checkedDone() { model.checks = [:]; model.checking = []; browseDone() }
            await run.shoot("browse-check-checking", in: "states", show: { checked(0, nil, checking: true) }, hide: { checkedDone() })
            await run.shoot("browse-check-needs", in: "states", show: { checked(3, nil) }, hide: { checkedDone() })
            await run.shoot("browse-check-none", in: "states", show: { checked(0, ModCheckResult(verdict: .noneFound)) }, hide: { checkedDone() })
            await run.shoot("browse-check-couldnt", in: "states", show: { checked(2, nil) }, hide: { checkedDone() })
            await run.shoot("browse-check-couldnt-ranges", in: "states", show: { checked(1, ModCheckResult(verdict: .couldNotCheck, why: .noRanges)) }, hide: { checkedDone() })
            // S-016: updates in the Mods list and inspector, with no network
            @MainActor func offerUpdates(selected: Int, _ phase: ModDownload.Phase? = nil, received: Int64 = 0) async {
                await fillMods(madeUp, on: 3, selected: selected)
                var entries: [CatalogMod] = []
                for (index, mod) in model.library.enumerated() {
                    var entry = CatalogMod(id: mod.info?.id.lowercased() ?? mod.id, name: mod.name, version: mod.record.version, links: ["iros://Url/https$example.invalid/x.iro"], sizeKB: 24_000)
                    if mod.name == "Aurora Textures" { entry.version = "1.3"; entry.releaseNotes = "1.3: sharper menus.\n1.2: first release." }
                    if mod.name == "Pocket Models" { entry.version = "2.1"; entry.releaseNotes = "2.1: fixes a hole in the floor." }
                    _ = index
                    entries.append(entry)
                }
                model.catalog = entries
                model.downloads = [:]
                if let phase, let entry = entries.first(where: { $0.name == "Aurora Textures" }) {
                    var job = ModDownload(id: entry.id, name: entry.name, version: entry.version, links: entry.links, sizeBytes: 24_000 * 1024, kind: .update)
                    job.phase = phase
                    job.received = received
                    model.downloads = [entry.id: job]
                }
                if let aurora = model.library.first(where: { $0.name == "Aurora Textures" }) { model.modSelection = aurora.id }
            }
            @MainActor func updatesDone() { model.catalog = []; model.downloads = [:]; resetMods() }
            await run.shoot("mods-update-available", in: "states", show: { await offerUpdates(selected: 0) }, hide: { updatesDone() })
            await run.shoot("mods-update-downloading", in: "states", show: { await offerUpdates(selected: 0, .downloading, received: 9_000_000) }, hide: { updatesDone() })
            await run.shoot("mods-update-waiting-for-game", in: "states", show: { await offerUpdates(selected: 0, .waitingForGame) }, hide: { updatesDone() })
            await run.shoot("mods-update-failed", in: "states", show: { await offerUpdates(selected: 0, .failed(.offline)) }, hide: { updatesDone() })
            // S-014: a download in each state
            func job(_ index: Int, _ phase: ModDownload.Phase, received: Int64 = 0, kind: ModDownload.Kind = .add) -> [String: ModDownload] {
                let mod = CatalogFixture.mods()[index]
                var job = ModDownload(id: mod.id, name: mod.name, version: mod.version, links: mod.links, sizeBytes: mod.sizeBytes, kind: kind)
                job.phase = phase
                job.received = received
                return [mod.id: job]
            }
            @MainActor func downloading(_ index: Int, _ phase: ModDownload.Phase, received: Int64 = 0, kind: ModDownload.Kind = .add) {
                browse(selected: index)
                model.downloads = job(index, phase, received: received, kind: kind)
            }
            @MainActor func downloadsDone() { model.downloads = [:]; browseDone() }
            await run.shoot("browse-get-waiting", in: "states", show: { downloading(0, .waiting) }, hide: { downloadsDone() })
            await run.shoot("browse-get-downloading", in: "states", show: {
                downloading(0, .downloading, received: 9_800_000)
                var second = job(1, .downloading, received: 40_000_000)
                second.merge(model.downloads) { a, _ in a }
                model.downloads = second
            }, hide: { downloadsDone() })
            await run.shoot("browse-get-paused", in: "states", show: { downloading(0, .paused, received: 9_800_000) }, hide: { downloadsDone() })
            await run.shoot("browse-get-adding", in: "states", show: { downloading(0, .adding, received: 25_000_000) }, hide: { downloadsDone() })
            await run.shoot("browse-get-failed", in: "states", show: { downloading(1, .failed(.driveQuota)) }, hide: { downloadsDone() })
            await run.shoot("browse-get-failed-page", in: "states", show: { downloading(0, .failed(.notAFile)) }, hide: { downloadsDone() })
            await run.shoot("browse-get-browser", in: "states", show: { browse(selected: 4) }, hide: { downloadsDone() })
            await run.shoot("browse-in-library", in: "states", show: {
                await fillMods([ModFixture.Spec(id: CatalogFixture.mods()[0].id, name: "Aurora Textures")], on: 0, selected: nil)
                browse(selected: 0)
            }, hide: { downloadsDone(); resetMods() })
            resetMods()
            model.forgetCopy()
            await model.findCopies()

            // Settings change the profile Play uses
            model.profiles = several
            model.selectedProfileID = chibi.id
            if run.wants("settings") {
                await run.shootSettings(
                    tabs: SettingsTab.allCases.map(\.rawValue),
                    open: { openSettings() },
                    select: { model.settingsTab = SettingsTab(rawValue: $0)! }
                )
            }
            // S-020: the Controls tab's states, shot in the Settings window
            if run.wants("settings-controls", in: "states") {
                let main = WindowShot.mainWindow()
                let settings: @MainActor () -> NSWindow? = { WindowShot.otherWindow(excluding: [main]) }
                @MainActor func controls(_ prepare: @MainActor () -> Void) async {
                    openSettings()
                    model.settingsTab = .controls
                    prepare()
                }
                @MainActor func standard() {
                    model.keyCapture.stop()
                    model.keyCapture.note = nil
                    model.setting(\.keyMap, fallback: .standard).wrappedValue = .standard
                    model.setting(\.rumble, fallback: .off).wrappedValue = .off
                }
                await run.shoot("settings-controls-waiting", in: "states", window: settings, show: {
                    await controls { standard(); model.waitForKey(.ok, adding: false) }
                }, hide: { model.keyCapture.stop() })
                await run.shoot("settings-controls-changed", in: "states", window: settings, show: {
                    await controls {
                        standard()
                        var map = KeyMap()
                        map.assign(40, to: .cancel, adding: true)
                        model.setting(\.keyMap, fallback: .standard).wrappedValue = map
                        model.keyCapture.note = .moved(key: 40, from: .ok)
                        model.keyCapture.noteButton = .cancel
                        model.setting(\.rumble, fallback: .off).wrappedValue = .strong
                    }
                }, hide: { standard() })
                await run.shoot("settings-controls-nokey", in: "states", window: settings, show: {
                    await controls {
                        standard()
                        var map = KeyMap()
                        map.assign(36, to: .menu)
                        map.assign(76, to: .menu, adding: true)
                        map.assign(40, to: .menu, adding: true)
                        model.setting(\.keyMap, fallback: .standard).wrappedValue = map
                        model.keyCapture.note = .moved(key: 40, from: .ok)
                        model.keyCapture.noteButton = .menu
                    }
                }, hide: { standard() })
            }
            // S-024: Storage in Settings > General, and the page for a drive that isn't connected
            if run.wants("storage", in: "states") {
                let main = WindowShot.mainWindow()
                let settings: @MainActor () -> NSWindow? = { WindowShot.otherWindow(excluding: [main]) }
                let usage = StorageUsage(game: 6_400_000_000, mods: 1_800_000_000, profiles: 320_000_000, downloads: 212_000_000, total: 8_732_000_000)
                @MainActor func storage(_ move: MoveState, usage: StorageUsage? = usage, counting: Bool = false) async {
                    model.storageFrozen = true
                    model.storage = usage
                    model.storageCounting = counting
                    model.moveState = move
                    model.clearNote = nil
                    openSettings()
                    model.settingsTab = .general
                }
                @MainActor func plain() { model.storageFrozen = false; model.storage = nil; model.storageCounting = false; model.moveState = .idle }
                await run.shoot("storage-sizes", in: "states", window: settings, show: { await storage(.idle) }, hide: { plain() })
                await run.shoot("storage-counting", in: "states", window: settings, show: { await storage(.idle, usage: nil, counting: true) }, hide: { plain() })
                await run.shoot("storage-moving", in: "states", window: settings, show: { await storage(.moving(done: 3_100_000_000, total: 8_732_000_000)) }, hide: { plain() })
                await run.shoot("storage-canceled", in: "states", window: settings, show: { await storage(.canceled) }, hide: { plain() })
                await run.shoot("storage-failed", in: "states", window: settings, show: { await storage(.failed("The file “save00.ff7” couldn’t be read.")) }, hide: { plain() })
                await run.shoot("storage-no-room", in: "states", window: settings, show: { await storage(.notEnoughRoom(needed: 8_732_000_000, available: 1_200_000_000, folder: "Games")) }, hide: { plain() })
                await run.shoot("storage-exists", in: "states", window: settings, show: { await storage(.exists(folder: "Games")) }, hide: { plain() })
                await run.shoot("storage-moved", in: "states", window: settings, show: { await storage(.moved("/Volumes/Games/FF7LauncherPlus")) }, hide: { plain() })
                await run.shoot("storage-busy", in: "states", window: settings, show: {
                    model.playState = .playing(since: Date())
                    await storage(.idle)
                }, hide: { plain(); model.playState = .idle })
                await run.shoot("drive-missing", in: "states", show: {
                    model.dataState = .missing(path: "/Volumes/Games/FF7LauncherPlus", drive: "Games")
                    model.sidebar = .play
                }, hide: { model.dataState = Store.dataState; model.stillMissing = false })
                await run.shoot("drive-missing-again", in: "states", show: {
                    model.dataState = .missing(path: "/Volumes/Games/FF7LauncherPlus", drive: "Games")
                    model.stillMissing = true
                    model.sidebar = .play
                }, hide: { model.dataState = Store.dataState; model.stillMissing = false })
            }
            model.profiles = []
            model.selectedProfileID = nil
            run.finish()
        }
    }
}
