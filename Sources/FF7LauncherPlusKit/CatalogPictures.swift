import FF7Mods
import DownloadKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Preview pictures of catalog mods: fetched one at a time when a row is shown, https only, never more than a few megabytes,
/// downsized, and kept on disk under a cap (the oldest go first).
public actor CatalogPictures {
    public static let fetchLimit = 6 << 20
    public static let side = 480
    public static let capBytes: Int64 = 48 << 20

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

    func file(for address: String) -> URL { folder.appending(path: SHA256Hex.of(Data(address.utf8)).prefix(32) + ".jpg") }

    /// The file of the picture, from disk or after fetching it; nil when there is none, it isn't https, or it isn't a picture.
    public func picture(for mod: CatalogMod) async -> URL? {
        let address = mod.previewURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" || (allowsPlainHTTP && ModNetwork.isWeb(url)) else { return nil }
        let target = file(for: address)
        if FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target
        }
        if let task = loading[address] { return await task.value }
        let task = Task<URL?, Never> { await self.fetch(url, to: target) }
        loading[address] = task
        let result = await task.value
        loading[address] = nil
        return result
    }

    /// Puts a picture in the cache as if it had been fetched (snapshots and the self-test, which use no network).
    public func seed(_ data: Data, for address: String) {
        guard let image = ModPreview.image(data, maxPixel: Self.side) else { return }
        _ = store(image, to: file(for: address))
    }

    private func fetch(_ url: URL, to target: URL) async -> URL? {
        guard let (data, http) = try? await ModNetwork.body(ModNetwork.request(url), session: session, limit: Self.fetchLimit), http.statusCode == 200,
              let image = ModPreview.image(data, maxPixel: Self.side) else { return nil }
        return store(image, to: target)
    }

    private func store(_ image: CGImage, to target: URL) -> URL? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try (out as Data).write(to: target, options: .atomic)
        } catch { return nil }
        prune()
        return target
    }

    /// Deletes the least recently used pictures until the folder fits the cap.
    func prune() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []).filter { $0.pathExtension == "jpg" }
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
