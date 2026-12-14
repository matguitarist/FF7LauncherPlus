import AppTestKit
import FileKit
import FF7LauncherPlusKit
import Foundation
import LogKit

/// Where the app keeps its data. A test run (APP_STORE in /tmp) never touches the real folder.
nonisolated enum Store {
    static var isOverridden: Bool { TestRun.isTestRun() }

    /// The store's marker file: APP_STORE in a test run, else a file in the app's folder.
    static var url: URL {
        if let test = TestRun.store() { return test }
        return folder.appending(path: "FF7LauncherPlus.store")
    }

    /// The default folder for profiles, mods and the game: `<APP_STORE>-data` in a test run, else Application Support.
    static var standardFolder: URL {
        isOverridden
            ? url.deletingLastPathComponent().appending(path: url.deletingPathExtension().lastPathComponent + "-data", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: DataLocation.folderName, directoryHint: .isDirectory)
    }

    /// The suite of a test run's settings: its own, named after its store, never the real app's preferences.
    static var testSuite: String { "com.mathieuares.ff7launcherplus.test." + url.deletingPathExtension().lastPathComponent }

    /// A test run starts from the standard folder (the setting of an earlier run is forgotten) unless
    /// `APP_SELFTEST_KEEP_LOCATION=1` asks for the one it left, as the run after a drive was ejected does.
    private static let freshTestLocation: Void = {
        let env = ProcessInfo.processInfo.environment
        let fresh = ProcessInfo.processInfo.arguments.contains("--selftest") || env["APP_SNAPSHOT"] != nil
        if TestRun.isTestRun(), fresh, env["APP_SELFTEST_KEEP_LOCATION"] != "1" {
            UserDefaults(suiteName: "com.mathieuares.ff7launcherplus.test." + (TestRun.store()?.deletingPathExtension().lastPathComponent ?? "none"))?
                .removePersistentDomain(forName: "com.mathieuares.ff7launcherplus.test." + (TestRun.store()?.deletingPathExtension().lastPathComponent ?? "none"))
        }
    }()

    /// Where the setting lives: the app's preferences, or in a test run the run's own suite.
    static var defaults: UserDefaults {
        guard isOverridden else { return .standard }
        _ = freshTestLocation
        return UserDefaults(suiteName: testSuite)!
    }

    static var location: DataLocation { DataLocation(defaults: defaults, standard: standardFolder) }

    /// Where the data is now, and whether the drive it is on is there.
    static var dataState: DataLocation.State { location.resolve() }

    /// A path that can't be written, for the time the chosen folder is missing: nothing is ever made in its place.
    static let missingPlaceholder = URL(fileURLWithPath: "/var/empty/FF7LauncherPlus-data-is-missing", isDirectory: true)

    /// The folder for profiles, mods and the game. The standard folder is made when it is needed; a chosen folder is
    /// never made, and while it is missing this is a place nothing can be written (the app shows the missing-drive page).
    static var folder: URL {
        switch dataState {
        case .standard(let dir):
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        case .chosen(let dir): return dir
        case .missing: return missingPlaceholder
        }
    }

    static var logURL: URL {
        isOverridden ? url.deletingPathExtension().appendingPathExtension("log") : LogStore.defaultFileURL(app: "FF7LauncherPlus")
    }

    /// The chosen copy of FF7, kept in a JSON file in the data folder.
    static var gameSourceFile: JSONFile<GameSource> { JSONFile(folder.appending(path: "game-source.json")) }

    /// The profiles, in one JSON file. Their folders are `Profiles/<id>/` (EngineLaunch).
    static var profilesFile: JSONFile<[Profile]> { JSONFile(folder.appending(path: "profiles.json")) }

    /// What the launcher remembers besides the profiles: the one Play uses.
    static var stateFile: JSONFile<LauncherState> { JSONFile(folder.appending(path: "state.json")) }

    /// Where the finder looks. A test run (APP_STORE in /tmp) looks in a fake home inside the test data, never the real one.
    static var finder: GameFinder {
        isOverridden ? GameFinder(home: fixtureHome) : GameFinder()
    }

    /// The fake home a test run searches (SeedData and the self-test fill it).
    static var fixtureHome: URL { folder.appending(path: "fixture-home", directoryHint: .isDirectory) }

    /// Where tools and the build go: `~/Library/Caches/FF7LauncherPlus`, a folder in the private temporary folder when that
    /// path has a space or a colon, and `Caches` in the test data in a test run.
    static var buildRoot: URL {
        if isOverridden { return folder.appending(path: "Caches", directoryHint: .isDirectory) }
        return BuildTools.root(caches: URL.cachesDirectory.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory),
                               temporary: FileManager.default.temporaryDirectory)
    }

    /// The catalogs to read. A test run reads none (no network) unless it is the live test.
    static var catalogFeeds: [CatalogFeed] {
        isOverridden && ProcessInfo.processInfo.environment["APP_SELFTEST_LIVE"] != "1" ? [] : CatalogFeed.standard
    }

    /// Google Drive's download address; a test run points it at its own server.
    static var driveBase: String { "https://drive.usercontent.google.com/download" }

    /// The game we build lives in `<data>/Engine/<recipe version>/`.
    static var engineFolder: URL { EngineInfo.folder(in: folder, version: BuildRecipe.current.version) }

    /// Our patches to the engine: in the app, or in the repository when run from `swift run`.
    static var patchesFolder: URL {
        if let bundled = Bundle.main.resourceURL?.appending(path: "engine-patches", directoryHint: .isDirectory),
           FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "engine/patches", directoryHint: .isDirectory)
    }

    /// The builder with the real tools, under the build root.
    static var builder: GameBuilder {
        GameBuilder.standard(root: buildRoot, patches: patchesFolder, data: folder)
    }

    @MainActor static let log = LogStore(fileURL: logURL)
}
