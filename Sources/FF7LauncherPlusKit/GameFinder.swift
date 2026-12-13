import Foundation
import SteamKit

/// Finds FF7 (Steam app 3837340) in the Mac's Steam and in every CrossOver bottle. Read only: it lists folders and reads
/// Steam's small manifest files. The roots are injected, so tests and self-tests never look at the real home.
/// Blocking: call it off the main thread.
public struct GameFinder: Sendable {
    public static let appID = "3837340"

    /// A copy found, not yet checked: run `GameCheck.check(folder)` on it.
    public struct Candidate: Sendable, Hashable, Identifiable {
        public var folder: URL
        public var found: GameSource.Found
        public var id: String { folder.standardizedFileURL.path }

        public init(folder: URL, found: GameSource.Found) {
            self.folder = folder
            self.found = found
        }
    }

    /// Steam's folder on the Mac.
    public var macSteam: URL
    /// CrossOver's folder of bottles.
    public var bottles: URL

    public init(macSteam: URL, bottles: URL) {
        self.macSteam = macSteam
        self.bottles = bottles
    }

    /// The roots under a home folder.
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(macSteam: Steam.defaultRoot(home: home),
                  bottles: home.appending(path: "Library/Application Support/CrossOver/Bottles", directoryHint: .isDirectory))
    }

    /// Where Steam keeps itself inside a bottle (Windows paths `C:\Program Files (x86)\Steam` and `C:\Program Files\Steam`).
    static let bottleSteamFolders = ["drive_c/Program Files (x86)/Steam", "drive_c/Program Files/Steam"]

    public func find() -> [Candidate] {
        var result: [Candidate] = []
        var seen = Set<String>()
        func add(_ steam: Steam, _ found: GameSource.Found) {
            guard let app = steam.app(id: Self.appID), app.isFullyInstalled,
                  GameCheck.isFolder(app.folder) else { return }
            let key = app.folder.resolvingSymlinksInPath().path
            guard seen.insert(key).inserted else { return }
            result.append(Candidate(folder: app.folder, found: found))
        }
        add(Steam(root: macSteam), .steam)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: bottles.path)) ?? []).sorted().filter { !$0.hasPrefix(".") }
        for name in names {
            let bottle = bottles.appending(path: name, directoryHint: .isDirectory)
            guard GameCheck.isFolder(bottle) else { continue }
            for relative in Self.bottleSteamFolders {
                let steam = Steam(root: bottle.appending(path: relative, directoryHint: .isDirectory)) { Self.windowsPath($0, bottle: bottle) }
                if steam.isInstalled { add(steam, .crossover(bottle: name)) }
            }
        }
        return result
    }

    /// A Windows path from a bottle's Steam as a folder on this Mac: C: is the bottle's `drive_c`, any other letter is
    /// the link of that name in the bottle's `dosdevices`. Nil for a letter with no link, or a path with no letter.
    public static func windowsPath(_ path: String, bottle: URL) -> URL? {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        let chars = Array(path)
        guard chars.count >= 2, chars[0].isASCII, chars[0].isLetter, chars[1] == ":" else { return nil }
        let letter = String(chars[0]).lowercased()
        let rest = String(path.dropFirst(2)).replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
        var base: URL
        if letter == "c" {
            base = bottle.appending(path: "drive_c", directoryHint: .isDirectory)
        } else {
            let devices = bottle.appending(path: "dosdevices", directoryHint: .isDirectory)
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: devices.appending(path: letter + ":").path) else { return nil }
            base = target.hasPrefix("/") ? URL(fileURLWithPath: target, isDirectory: true)
                : devices.appending(path: target, directoryHint: .isDirectory).standardizedFileURL
        }
        for part in rest { base = base.appending(path: part, directoryHint: .isDirectory) }
        return base
    }
}
