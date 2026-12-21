import DownloadKit
import FF7Mods
import Foundation
import PictureKit

/// Preview pictures of catalog mods: fetched one at a time when a row is shown, https only, never more than a few megabytes,
/// downsized as HEIC, and kept on disk under a cap (the oldest go first).
public actor CatalogPictures {
    public static let fetchLimit = 6 << 20
    public static let side = 480
    public static let capBytes: Int64 = 48 << 20
    public static let style = PictureStyle(format: .heic, longSide: side, quality: 0.8, onlyWhenSmaller: false)

    private let folder: URL
    private let session: URLSession
    private let allowsPlainHTTP: Bool
    private var loading: [String: Task<URL?, Never>] = [:]

    /// `allowsPlainHTTP` is for the tests' local server only.
    public init(folder: URL, session: URLSession = ModNetwork.session(), allowsPlainHTTP: Bool = false) {
        self.folder = folder
        self.session = session
        self.allowsPlainHTTP = allowsPlainHTTP
    }

    func base(for address: String) -> URL { folder.appending(path: String(SHA256Hex.of(Data(address.utf8)).prefix(32))) }

    /// The file of the picture, from disk or after fetching it; nil when there is none, it isn't https, or it isn't a picture.
    public func picture(for mod: CatalogMod) async -> URL? {
        let address = mod.previewURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" || (allowsPlainHTTP && ModNetwork.isWeb(url)) else { return nil }
        let base = base(for: address)
        if let existing = PictureFile.find(base: base) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: existing.path)
            return existing
        }
        if let task = loading[address] { return await task.value }
        let task = Task<URL?, Never> { await self.fetch(url, to: base) }
        loading[address] = task
        let result = await task.value
        loading[address] = nil
        return result
    }

    /// Puts a picture in the cache as if it had been fetched (snapshots and the self-test, which use no network).
    public func seed(_ data: Data, for address: String) {
        _ = store(data, to: base(for: address))
    }

    private func fetch(_ url: URL, to base: URL) async -> URL? {
        guard let (data, http) = try? await ModNetwork.body(ModNetwork.request(url), session: session, limit: Self.fetchLimit),
              http.statusCode == 200 else { return nil }
        return store(data, to: base)
    }

    private func store(_ data: Data, to base: URL) -> URL? {
        guard data.count <= ModPreview.fileLimit, let info = Pictures.info(data),
              info.width <= ModPreview.pixelLimit / info.height else { return nil }
        guard let stored = try? PictureFile.store(data, at: base, style: Self.style, replaced: .delete) else { return nil }
        prune()
        return stored
    }

    /// Deletes the least recently used pictures until the folder fits the cap.
    func prune() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [])
            .filter { PictureFile.imageExtensions.contains($0.pathExtension.lowercased()) }
        var entries = files.map { url -> (URL, Int64, Date) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > Self.capBytes {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }
}
