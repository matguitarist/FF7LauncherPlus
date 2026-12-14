import Darwin
import Foundation

/// Rebuilding when there is a better recipe (S-021): who gets the offer, and which old games can go afterwards.
public enum EngineUpgrade {
    /// The offer is for a game built from an older recipe than `recipe`. A newer game (the app was downgraded) and
    /// the same version get none; with no game there is nothing to rebuild, only to build.
    public static func isOffered(engine: EngineInfo?, recipe: BuildRecipe = .current) -> Bool {
        guard let engine else { return false }
        return BuildRecipe.isOlder(engine.recipeVersion, than: recipe.version)
    }

    /// The names of the folders in `Engine/` that are older than `version`, hold a valid `engine.json` that we wrote
    /// (the folder is its recipe version), and that no running game starts from. Hidden folders (`.staging-*`), folders
    /// that don't read as a game and newer games are never named. Empty unless `version` itself is a valid game.
    public static func obsolete(in data: URL, keeping version: String) -> (remove: [String], running: [String]) {
        guard EngineInfo.load(in: data, version: version) != nil else { return ([], []) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Engine").path)) ?? []
        let games = EngineLaunch.runningGames(in: data).map(\.record.identity.executable)
        var remove: [String] = [], running: [String] = []
        for name in names.sorted() where !name.hasPrefix(".") && BuildRecipe.isOlder(name, than: version) {
            guard EngineInfo.load(in: data, version: name) != nil else { continue }
            let folder = Self.realPath(EngineInfo.folder(in: data, version: name)) + "/"
            if games.contains(where: { $0.hasPrefix(folder) }) { running.append(name) } else { remove.append(name) }
        }
        return (remove, running)
    }

    /// The path with every link resolved, as the system names a running program's file (/var is /private/var).
    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Deletes those folders with `SafeRemove`, each first renamed to a hidden name so a half-deleted game never reads
    /// as a game. Returns what went and what waits for a game that runs from it.
    @discardableResult
    public static func removeObsolete(in data: URL, keeping version: String) -> (removed: [String], waiting: [String]) {
        let found = obsolete(in: data, keeping: version)
        let fm = FileManager.default
        var removed: [String] = []
        for name in found.remove {
            let folder = EngineInfo.folder(in: data, version: name)
            let hidden = data.appending(path: "Engine/.removing-\(UUID().uuidString)", directoryHint: .isDirectory)
            do { try fm.moveItem(at: folder, to: hidden) } catch { continue }
            try? SafeRemove.tree(hidden)
            removed.append(name)
        }
        // Folders left by a quit in the middle of a removal.
        for name in (try? fm.contentsOfDirectory(atPath: data.appending(path: "Engine").path)) ?? [] where name.hasPrefix(".removing-") {
            try? SafeRemove.tree(data.appending(path: "Engine/\(name)"))
        }
        return (removed, found.running)
    }
}
