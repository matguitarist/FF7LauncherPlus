import AppKit
import AppShellUpdates
import AppTestKit
import FF7LauncherPlusKit
import FF7Mods
import LauncherKitUI
import LogKit
import LogKitUI
import ProcessKit
import SwiftUI

// FF7LauncherPlus (FF7 Launcher Plus)
//   FF7LauncherPlus                      the app
//   APP_STORE=<file> FF7LauncherPlus     use the store <file> (in /tmp) instead of the real folder
//   APP_SNAPSHOT=<dir> FF7LauncherPlus   save PNGs of every page and Settings tab in light and dark mode, then quit
//   APP_SEED=1 FF7LauncherPlus           with APP_STORE: sample log lines for snapshots
//   FF7LauncherPlus --selftest           run the self-test on a /tmp store and quit with 0 or 1
//   APP_ACCENT=<id> FF7LauncherPlus      run with another accent from AccentOption.all (AppShellKit)
//   APP_GRID=1 FF7LauncherPlus           draw the 4 pt grid and layout probes over the window

@main
struct FF7LauncherPlusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        // Mako green, the glow of the reactors in FF7. Dark ink on the fill (9.8:1); the deep shade reads on light (5.9:1+), the light shade on dark.
        ThemeStore.configure(brand: AccentOption(id: "brand", name: "Mako", shades: .init(light: 0x6EEBB4, base: 0x2BD98F, deep: 0x0A6B4A), darkText: true))
    }

    var body: some Scene {
        Window("FF7 Launcher Plus", id: "main") {
            ContentView()
                .environment(model)
                .whatsNew(app: "FF7 Launcher Plus", repository: "matguitarist/FF7LauncherPlus")
                .themed()
                .showsActive()
                .overlay { if GridOverlay.enabled { GridOverlay() } }
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1000, height: 680)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            PageCommands(pages: SidebarItem.allCases, title: \.title) { model.sidebar = $0 }
            ProfileCommands(model: model)
            ModCommands(model: model)
            BrowseCommands(model: model)
            CommandMenu("Game") {
                Button("Play") { model.sidebar = .play; Task { await model.play() } }
                    .keyboardShortcut(model.sidebar == .browse ? nil : KeyboardShortcut("r", modifiers: .command))
                    .disabled(!model.canPlay)
                Button("Stop") { model.showStopConfirm = true; model.sidebar = .play }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isPlaying)
                Divider()
                Button("Show Game Log…") { model.sidebar = .play; model.showGameLog = true }
                    .disabled(model.currentProfile == nil)
            }
            StandardCommands(
                app: "FF7 Launcher Plus",
                repository: "matguitarist/FF7LauncherPlus",
                updates: AppUpdates(isAvailable: AppUpdater.shared.isAvailable) { AppUpdater.shared.checkForUpdates() },
                log: .page { model.sidebar = .log },
                logShortcut: KeyboardShortcut("l", modifiers: [.command, .option])
            )
        }

        Settings {
            SettingsView()
                .environment(model)
                .themed()
                .showsActive()
        }
        .windowResizability(.contentSize)
    }
}

extension View {
    /// Snapshots show the window as the active one, so the Play button isn't grey. The window itself is activated too
    /// (AppTestKit), but a window the system hasn't made key yet still reports itself inactive to SwiftUI.
    @ViewBuilder
    func showsActive() -> some View {
        if ProcessInfo.processInfo.environment["APP_SNAPSHOT"] != nil {
            environment(\.controlActiveState, .key)
        } else {
            self
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        _ = AppUpdater.shared
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting during a build asks first, then cancels it and waits until nothing it started is left running.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let model = AppModel.current, model.isMoving {
            let alert = NSAlert()
            alert.messageText = String(localized: "Quit and cancel the move?")
            alert.informativeText = String(localized: "The data is only partly copied. If you quit now, the move stops and your data stays where it is.")
            alert.addButton(withTitle: String(localized: "Keep Moving"))
            alert.addButton(withTitle: String(localized: "Cancel Move and Quit"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            model.cancelMove()
            Task {
                await model.moveTask?.value
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        guard let model = AppModel.current, model.isBuilding, model.buildTask != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit and cancel the build?")
        alert.informativeText = String(localized: "The game is still being built. If you quit now, the build stops and picks up where it left off the next time.")
        alert.addButton(withTitle: String(localized: "Keep Building"))
        alert.addButton(withTitle: String(localized: "Cancel Build and Quit"))
        if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        model.cancelBuild()
        Task {
            await model.waitForBuild()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@Observable
final class AppModel {
    var sidebar: SidebarItem? = .play
    var settingsTab: SettingsTab = .general {
        // Waiting for a key ends when the tab does.
        didSet { if settingsTab != .controls { keyCapture.stop() } }
    }
    /// Which button is waiting for a key, and what the last key press did (ControlsSettings.swift).
    var keyCapture = KeyCapture()
    var language = AppLanguage.current {
        didSet { language.apply() }
    }
    var checksForUpdates = AppUpdater.shared.automaticallyChecks {
        didSet { AppUpdater.shared.automaticallyChecks = checksForUpdates }
    }

    /// The copy of FF7 the player chose, and how the Play page looks for it (GameModel.swift).
    var gameSource: GameSource?
    var savedCopyState = SavedCopyState.usable
    var copies: [FoundCopy] = []
    var selectedCopy: String?
    var isLooking = false
    var showsLooking = false
    var isChecking = false
    var isChanging = false
    var chosenProblem: ChosenProblem?
    var showChooser = false

    /// Playing (PlayModel.swift).
    var profiles: [Profile] = []
    var playState = PlayState.idle {
        didSet { if playState == .idle, oldValue != .idle { downloadsGameEnded(); gameEndedForBuild() } }
    }
    var playNotice: PlayNotice?
    var showStopConfirm = false
    var showGameLog = false
    var runRecord: RunRecord?
    /// A game from before this launcher was opened: nothing to wait on, so it is watched by its record.
    @ObservationIgnored var watcher: Task<Void, Never>?
    /// Test runs only: variables EngineLaunch passes on (FF7_QUICKBOOT, FF7_PERF), and a quicker Stop.
    @ObservationIgnored var testEnvironment: [String: String] = [:]
    @ObservationIgnored var stopTiming = GameStop.Timing()

    /// Profiles and their saves (ProfilesModel.swift).
    var selectedProfileID: UUID?
    var profileMessage: ProfileMessage?
    var renameTarget: ProfileRow?
    var deleteTarget: Profile?
    var showNewProfile = false
    var newProfileName = ""
    var backupsFor: UUID?
    var isBackingUp = false
    var isDuplicating = false
    var backupMessage: String?
    var backupError: String?
    /// Import Saves (ImportSavesSheet.swift, ProfilesModel.swift): the profile it is for, and the sheet's state.
    var importFor: UUID?
    var saveImport = SaveImportState.choosing
    var importError: String?
    @ObservationIgnored var importCancel: Shell.CancelFlag?
    /// The profile Play is starting, until the game's record exists.
    @ObservationIgnored var startingProfileID: UUID?

    /// The mod library (ModsModel.swift).
    var library: [LibraryMod] = []
    var modSelection: String?
    var modAdding: ModAddState?
    var modMessage: ModMessage?
    var removeTarget: LibraryMod?
    @ObservationIgnored var modUndo: UndoManager?
    @ObservationIgnored let modUndoTarget = ModUndoTarget()
    @ObservationIgnored var modQueue: [URL] = []
    @ObservationIgnored var modWorker: Task<Void, Never>?
    @ObservationIgnored var modCancel: Shell.CancelFlag?

    /// The catalog (BrowseModel.swift).
    var catalog: [CatalogMod] = []
    var catalogDate: Date?
    var catalogFailed = false
    var catalogLoaded = false
    var browseQuery = ""
    var browseCategory: String?
    var browseSort = BrowseSort.name
    var browseSelection: String?
    @ObservationIgnored var catalogStore: CatalogStore?
    @ObservationIgnored var pictures: CatalogPictures?
    @ObservationIgnored var checker: ModChecker?
    /// What we found about Windows code, by "<catalog ID>@<version>" (BrowseModel.swift).
    var checks: [String: ModCheckResult] = [:]
    var checking: Set<String> = []
    /// Snapshots and the self-test set the catalog themselves.
    @ObservationIgnored var catalogFrozen = false
    /// Downloads from the catalog by catalog ID (DownloadsModel.swift).
    var downloads: [String: ModDownload] = [:]
    @ObservationIgnored var downloader: ModDownloads?
    @ObservationIgnored var catalogTask: Task<Void, Never>?

    /// The build (BuildModel.swift).
    var build = BuildState.idle
    var engine: EngineInfo?
    /// A rebuild that finished while a game ran from the older one: used once that game has ended (S-021).
    var pendingEngine: EngineInfo?
    var buildStep = BuildStep.tools
    var buildStepStarted = Date()
    var buildStartedAt = Date()
    /// Snapshots draw at this moment so the bar doesn't move between runs.
    var frozenNow: Date?
    var showCancelBuild = false
    var showBuildLog = false
    /// Text for the log sheet in snapshots, instead of the file.
    var buildLogSeed: String?
    @ObservationIgnored var buildTask: Task<Void, Never>?
    /// The self-test's builder, with fake tools; nil in the app.
    @ObservationIgnored var builderOverride: GameBuilder?
    @ObservationIgnored var buildCancel: Shell.CancelFlag?
    @ObservationIgnored var activity: (any NSObjectProtocol)?
    /// Where the data is, space used, and moving it (DataModel.swift).
    var dataState = Store.dataState
    var storage: StorageUsage?
    var storageCounting = false
    var moveState = MoveState.idle
    var pendingMove: PendingMove?
    var showClear = false
    var clearNote: String?
    var showNewFolder = false
    var stillMissing = false
    @ObservationIgnored var moveTask: Task<Void, Never>?
    @ObservationIgnored var moveCancel: Shell.CancelFlag?
    @ObservationIgnored var storageFrozen = false
    /// The running app's model, for the quit question.
    @ObservationIgnored nonisolated(unsafe) static weak var current: AppModel?

    let log = Store.log
    let logViewer: LogViewerModel

    init() {
        logViewer = LogViewerModel(store: Store.log)
        Self.current = self
    }

    func load() {
        dataState = Store.dataState
        // The chosen folder isn't there (a drive that isn't connected): nothing is read, made or started in its place.
        guard !dataState.isMissing else {
            log.post(.warning, "The data folder isn't there: \(Store.location.chosenPath ?? "")", source: "App")
            return
        }
        if !isMoving { Store.location.removeLeftoverStaging() }
        loadEngine()
        startMods()
        restoreDownloads()
        loadCachedCatalog()
        log.post(.info, "Opened the data folder", source: "App")
    }
}
