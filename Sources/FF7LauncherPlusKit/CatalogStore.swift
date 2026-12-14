import FF7Mods
import FileKit
import Foundation

/// One of 7th Heaven's catalogs.
public struct CatalogFeed: Sendable, Equatable {
    public var name: String
    public var url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }

    /// The two catalogs, as 7th Heaven's own app reads them.
    public static let standard: [CatalogFeed] = ["qhimm", "sega"].map {
        CatalogFeed(name: $0, url: URL(string: "https://github.com/tsunamods-codes/7th-Heaven-Catalogs/releases/download/canary/\($0).xml")!)
    }
}

/// What one catalog's last good copy says and how the last try went.
public struct CatalogFeedStatus: Sendable, Equatable {
    public enum Failure: Sendable, Equatable {
        case offline
        case http(Int)
        /// The reply wasn't a catalog (cut short, damaged, empty, or too big): the old copy stays.
        case badReply
    }

    public var name: String
    /// The last good copy.
    public var mods: [CatalogMod]
    /// When that copy was last confirmed up to date (or fetched).
    public var checked: Date?
    public var failure: Failure?
    public var hasCopy: Bool { checked != nil }
}

public struct CatalogSnapshot: Sendable, Equatable {
    public var feeds: [CatalogFeedStatus]
    public var mods: [CatalogMod] { ModCatalog.merge(feeds.map(\.mods)) }
    public var hasCopy: Bool { feeds.contains(where: \.hasCopy) }
    public var failed: Bool { feeds.contains { $0.failure != nil } }
    /// The oldest copy in use: "Showing the catalog from …".
    public var copyDate: Date? { feeds.compactMap(\.checked).min() }
}

/// The catalogs and their cache on disk: the last copy that parsed, its ETag and when it was confirmed. A bad reply, a cut one, an
/// error or no network never replaces a copy, and one catalog failing doesn't hide the other.
public actor CatalogStore {
    struct Meta: Codable { var etag: String?; var checked: Date }

    public static let maxAge: TimeInterval = 6 * 3600
    static let replyLimit = 16 << 20

    private let folder: URL
    private let feeds: [CatalogFeed]
    private let session: URLSession
    private var inFlight: Task<CatalogSnapshot, Never>?

    public init(folder: URL, feeds: [CatalogFeed] = CatalogFeed.standard, session: URLSession = ModNetwork.session()) {
        self.folder = folder
        self.feeds = feeds
        self.session = session
    }

    private func dataURL(_ feed: CatalogFeed) -> URL { folder.appending(path: "\(feed.name).xml") }
    private func metaFile(_ feed: CatalogFeed) -> JSONFile<Meta> { JSONFile(folder.appending(path: "\(feed.name).json")) }

    /// The copies on disk, with no network.
    public func cached() -> CatalogSnapshot {
        CatalogSnapshot(feeds: feeds.map(cachedStatus))
    }

    private func cachedStatus(_ feed: CatalogFeed) -> CatalogFeedStatus {
        guard let data = try? Data(contentsOf: dataURL(feed)), let parsed = ModCatalog.parse(data, source: feed.name),
              let meta = try? metaFile(feed).load() else { return CatalogFeedStatus(name: feed.name, mods: [], checked: nil, failure: nil) }
        return CatalogFeedStatus(name: feed.name, mods: parsed.mods, checked: meta.checked, failure: nil)
    }

    /// Fetches the catalogs that are older than six hours, or all of them with `force` (Refresh, Try Again). The last copy that parsed is kept.
    public func refresh(force: Bool, now: Date = Date()) async -> CatalogSnapshot {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.run(force: force, now: now) }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private func run(force: Bool, now: Date) async -> CatalogSnapshot {
        var statuses: [CatalogFeedStatus] = []
        for feed in feeds {
            var status = cachedStatus(feed)
            if !force, let checked = status.checked, now.timeIntervalSince(checked) < Self.maxAge, checked <= now.addingTimeInterval(60) {
                statuses.append(status)
                continue
            }
            status.failure = await fetch(feed, status: &status, now: now)
            statuses.append(status)
        }
        return CatalogSnapshot(feeds: statuses)
    }

    private func fetch(_ feed: CatalogFeed, status: inout CatalogFeedStatus, now: Date) async -> CatalogFeedStatus.Failure? {
        var headers: [String: String] = [:]
        // The ETag goes with a copy that parses, never alone.
        if status.hasCopy, let etag = (try? metaFile(feed).load())?.etag { headers["If-None-Match"] = etag }
        do {
            let (data, http) = try await ModNetwork.body(ModNetwork.request(feed.url, headers: headers), session: session, limit: Self.replyLimit)
            switch http.statusCode {
            case 304 where status.hasCopy:
                let meta = Meta(etag: http.value(forHTTPHeaderField: "ETag") ?? headers["If-None-Match"], checked: now)
                try? metaFile(feed).save(meta)
                status.checked = now
                return nil
            case 200:
                guard let parsed = ModCatalog.parse(data, source: feed.name) else { return .badReply }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: dataURL(feed), options: .atomic)
                try metaFile(feed).save(Meta(etag: http.value(forHTTPHeaderField: "ETag"), checked: now))
                status.mods = parsed.mods
                status.checked = now
                return nil
            default:
                return .http(http.statusCode)
            }
        } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
            return .badReply
        } catch {
            return .offline
        }
    }
}
