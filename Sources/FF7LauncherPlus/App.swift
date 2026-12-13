import AppKit
import AppShellUpdates
import AppTestKit
import FF7LauncherPlusKit
import LogKit
import LogKitUI
import SwiftUI

// FF7LauncherPlus (FF7 Launcher Plus)
//   FF7LauncherPlus                      the app
//   APP_STORE=<file> FF7LauncherPlus     use the store <file> (in /tmp) instead of the real folder
//   APP_SNAPSHOT=<dir> FF7LauncherPlus   save PNGs of every page and Settings tab in light and dark mode, then quit
//   APP_SEED=1 FF7LauncherPlus           with APP_STORE: sample log lines for snapshots
//   FF7LauncherPlus --selftest           run the self-test on a /tmp store and quit with 0 or 1
//   APP_ACCENT=<id> FF7LauncherPlus      run with another accent from Theme.all (UI/Theme.swift)
//   APP_GRID=1 FF7LauncherPlus           draw the 4 pt grid and layout probes over the window

@main
struct FF7LauncherPlusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("FF7 Launcher Plus", id: "main") {
            ContentView()
                .environment(model)
                .whatsNew(app: "FF7 Launcher Plus", repository: "matguitarist/FF7LauncherPlus")
                .themed()
                .overlay { if GridOverlay.enabled { GridOverlay() } }
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1000, height: 680)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            PageCommands(pages: SidebarItem.allCases, title: \.title) { model.sidebar = $0 }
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
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        _ = AppUpdater.shared
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@Observable
final class AppModel {
    var sidebar: SidebarItem? = .play
    var settingsTab: SettingsTab = .general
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

    let log = Store.log
    let logViewer: LogViewerModel

    init() {
        logViewer = LogViewerModel(store: Store.log)
    }

    func load() {
        log.post(.info, "Opened the data folder", source: "App")
    }
}
