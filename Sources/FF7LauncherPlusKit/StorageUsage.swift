import FileKit
import Foundation

/// What takes space in the data folder, and the part that can be cleared (S-024).
public struct StorageUsage: Equatable, Sendable {
    /// Bytes on the disk (what the Finder shows), each hard-linked file once, links never followed (a profile's `game/data`
    /// points into the player's FF7, which is not ours and is not counted).
    public var game: Int64 = 0
    public var mods: Int64 = 0
    /// Profiles with their saves, backups and savestates, and the Trash that holds deleted profiles.
    public var profiles: Int64 = 0
    /// Downloads, the catalog's cache and the build folder.
    public var downloads: Int64 = 0
    public var total: Int64 = 0

    public init() {}

    public init(game: Int64, mods: Int64, profiles: Int64, downloads: Int64, total: Int64) {
        self.game = game; self.mods = mods; self.profiles = profiles; self.downloads = downloads; self.total = total
    }

    /// Measures the data folder's parts. `buildTree` is the build's sources (`<Caches>/Build/engine`), which may be outside it.
    public static func measure(data: URL, buildTree: URL?) async throws -> StorageUsage {
        func size(_ url: URL) async throws -> Int64 {
            guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
            return try await FolderSize.measure(url).allocated
        }
        var usage = StorageUsage()
        usage.game = try await size(data.appending(path: "Engine"))
        usage.mods = try await size(data.appending(path: "Mods"))
        usage.profiles = try await size(data.appending(path: "Profiles")) + size(data.appending(path: "Trash"))
        var tree: Int64 = 0
        if let buildTree { tree = try await size(buildTree) }
        usage.downloads = try await size(data.appending(path: "Downloads")) + size(data.appending(path: "Catalog")) + tree
        let whole = try await size(data)
        let outside = buildTree.map { !DataMove.isInside(DataMove.realPath($0), DataMove.realPath(data)) } ?? false
        usage.total = whole + (outside ? tree : 0)
        return usage
    }

    /// The folders of downloads that are over: no `job.json` (a finished or canceled download leaves none). A download that
    /// is paused, waiting or failed keeps its folder, because the player can still resume it.
    public static func endedDownloads(in data: URL) -> [URL] {
        let root = data.appending(path: "Downloads", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            let item = root.appending(path: name)
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            guard isFolder else { return item }
            return (try? JSONFile<ModDownload>(item.appending(path: "job.json")).load()) != nil ? nil : item
        }
    }

    /// Clears the downloads that are over, the catalog's cache and the build folder. Mods, Profiles, Engine and every save
    /// stay. Returns the bytes freed. The caller refuses while a build or a download runs; the build folder is also
    /// locked here, so another copy of the app that builds is respected.
    @discardableResult
    public static func clear(data: URL, buildWork: URL?) throws -> Int64 {
        let before = clearableBytes(data, buildWork)
        for item in endedDownloads(in: data) { try SafeRemove.tree(item) }
        try SafeRemove.tree(data.appending(path: "Catalog"))
        if let buildWork { try GameBuilder.clearTree(work: buildWork) }
        let after = clearableBytes(data, buildWork)
        return max(before - after, 0)
    }

    private static func clearableBytes(_ data: URL, _ work: URL?) -> Int64 {
        let parts = endedDownloads(in: data) + [data.appending(path: "Catalog")] + (work.map { [$0.appending(path: "engine")] } ?? [])
        return parts.reduce(0) { total, part in
            total + (FileManager.default.fileExists(atPath: part.path) ? ((try? FolderSize.summary(of: part).allocated) ?? 0) : 0)
        }
    }
}
