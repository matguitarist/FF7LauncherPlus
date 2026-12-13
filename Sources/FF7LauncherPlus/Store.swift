import AppTestKit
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

    @MainActor static let log = LogStore(fileURL: logURL)
}
