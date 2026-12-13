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

    /// The folder for profiles, mods and the log: `<APP_STORE>-data` in a test run, else Application Support.
    static var folder: URL {
        let dir = isOverridden
            ? url.deletingLastPathComponent().appending(path: url.deletingPathExtension().lastPathComponent + "-data", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var logURL: URL {
        isOverridden ? url.deletingPathExtension().appendingPathExtension("log") : LogStore.defaultFileURL(app: "FF7LauncherPlus")
    }

    /// The chosen copy of FF7, kept in a JSON file in the data folder.
    static var gameSourceFile: JSONFile<GameSource> { JSONFile(folder.appending(path: "game-source.json")) }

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

    @MainActor static let log = LogStore(fileURL: logURL)
}
