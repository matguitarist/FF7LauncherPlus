import DownloadKit
import FF7Mods
import FileKit
import Foundation

/// A mod being downloaded from the catalog, kept in `<data>/Downloads/<catalog ID>/job.json` beside its partial file, so a quit or a crash
/// leaves it to be picked up again, paused.
public struct ModDownload: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case add, update }

    public enum Failure: Codable, Equatable, Sendable {
        case offline
        case http(Int)
        /// A web page came in place of the file.
        case notAFile
        /// Google Drive won't send this file for a while.
        case driveQuota
        /// The catalog gives no link the app can fetch.
        case noLink
        case noSpace(needed: Int64, available: Int64)
        /// A redirect or link to something that isn't http or https.
        case refusedLink
        /// The file came but isn't a mod (or can't be unpacked): the words are the adder's.
        case add(String)
        case other(String)

        /// English, for the log.
        public var summary: String {
            switch self {
            case .offline: "no connection, or the connection dropped"
            case .http(let status): "the server answered \(status)"
            case .notAFile: "a web page came instead of the file"
            case .driveQuota: "Google Drive won't send this file for now (download quota)"
            case .noLink: "no link the app can fetch"
            case .noSpace(let needed, let available): "not enough space (needs \(needed) bytes, \(available) free)"
            case .refusedLink: "a link or redirect to something that isn't http or https"
            case .add(let why): "the file isn't a usable mod: \(why)"
            case .other(let text): text
            }
        }
    }

    public enum Phase: Codable, Equatable, Sendable {
        case waiting
        case downloading
        case paused
        /// Unpacking and joining the library.
        case adding
        /// An update downloaded; the swap waits until no game runs.
        case waitingForGame
        case failed(Failure)
    }

    /// The catalog ID.
    public var id: String
    public var name: String
    public var version: String
    public var links: [String]
    public var sizeBytes: Int64
    public var kind: Kind
    public var phase: Phase = .waiting
    public var received: Int64 = 0
    public var total: Int64?
    /// Which link is being tried, and the address it led to (Drive's confirmation), so a resume asks the same place.
    public var linkIndex = 0
    public var resolved: String?
    /// The finished download's file name in the job's folder.
    public var file: String?

    public init(id: String, name: String, version: String, links: [String], sizeBytes: Int64, kind: Kind) {
        self.id = id; self.name = name; self.version = version; self.links = links; self.sizeBytes = sizeBytes; self.kind = kind
    }

    public var fraction: Double? {
        let size = total ?? (sizeBytes > 0 ? sizeBytes : nil)
        guard let size, size > 0 else { return nil }
        return min(1, Double(received) / Double(size))
    }

    public var isActive: Bool {
        switch phase {
        case .waiting, .downloading, .adding: true
        default: false
        }
    }
}

/// Downloads from the catalog (S-014, and the downloads of S-016's updates): two at a time, the rest wait. Pause keeps the partial file, Cancel
/// deletes it. A finished file goes through `ModAdder`, then the download is deleted. Only http and https are ever fetched.
public actor ModDownloads {
    enum Intent { case pause, cancel }

    public let data: URL
    private let root: URL
    private let session: URLSession
    private let retry: RetryPolicy
    private let maxActive: Int
    private let driveBase: String
    private let spaceMargin: Int64
    private let freeSpace: @Sendable (URL) -> Int64?
    private let swapAllowed: @Sendable () -> Bool
    private let onChange: @Sendable ([ModDownload]) -> Void
    private let onAdded: @Sendable (ModDownload, ModAdder.Outcome) -> Void

    private var jobs: [String: ModDownload] = [:]
    private var order: [String] = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private var intents: [String: Intent] = [:]

    public init(data: URL, session: URLSession = ModNetwork.session(timeout: 60), retry: RetryPolicy = .patient, maxActive: Int = 2,
                driveBase: String = "https://drive.usercontent.google.com/download", spaceMargin: Int64 = 200 << 20,
                freeSpace: @escaping @Sendable (URL) -> Int64? = ModDownloads.volumeFree,
                swapAllowed: @escaping @Sendable () -> Bool = { true },
                onChange: @escaping @Sendable ([ModDownload]) -> Void = { _ in },
                onAdded: @escaping @Sendable (ModDownload, ModAdder.Outcome) -> Void = { _, _ in }) {
        self.data = data
        root = data.appending(path: "Downloads", directoryHint: .isDirectory)
        self.session = session
        self.retry = retry
        self.maxActive = maxActive
        self.driveBase = driveBase
        self.spaceMargin = spaceMargin
        self.freeSpace = freeSpace
        self.swapAllowed = swapAllowed
        self.onChange = onChange
        self.onAdded = onAdded
    }

    public static func volumeFree(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Reading

    public var downloads: [ModDownload] { order.compactMap { jobs[$0] } }
    public func download(_ id: String) -> ModDownload? { jobs[id] }

    private func folder(_ id: String) -> URL {
        root.appending(path: id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }, directoryHint: .isDirectory)
    }

    private func jobFile(_ id: String) -> JSONFile<ModDownload> { JSONFile(folder(id).appending(path: "job.json")) }

    private func save(_ id: String) {
        guard let job = jobs[id] else { return }
        try? FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        try? jobFile(id).save(job)
    }

    private func changed() { onChange(downloads) }

    private func bytesOnDisk(_ id: String) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.lastPathComponent != "job.json" }.map { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }.max() ?? 0
    }

    /// At launch: what a quit or a crash left, all paused (a failed one stays failed).
    public func restore() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !name.hasPrefix(".") {
            let id = name
            guard jobs[id] == nil, var job = try? JSONFile<ModDownload>(root.appending(path: name).appending(path: "job.json")).load() else { continue }
            if case .failed = job.phase {} else { job.phase = .paused }
            job.received = bytesOnDisk(id)
            jobs[job.id] = job
            order.append(job.id)
        }
        changed()
    }

    // MARK: Commands

    /// Get, or Update: starts the download, or goes on with the one that is paused or failed.
    public func start(_ mod: CatalogMod, kind: ModDownload.Kind = .add) {
        let id = mod.id
        if let job = jobs[id] {
            switch job.phase {
            case .paused, .failed: resume(id, catalog: mod)
            default: break
            }
            return
        }
        var job = ModDownload(id: id, name: mod.name, version: mod.version, links: mod.links, sizeBytes: mod.sizeBytes, kind: kind)
        if ModLink.plan(mod.links).downloads.isEmpty { job.phase = .failed(.noLink) }
        jobs[id] = job
        order.append(id)
        save(id)
        changed()
        pump()
    }

    public func pause(_ id: String) {
        guard let job = jobs[id] else { return }
        if let task = tasks[id] {
            intents[id] = .pause
            task.cancel()
        } else if job.phase == .waiting {
            jobs[id]?.phase = .paused
            save(id)
            changed()
        }
    }

    /// Goes on with a paused or failed download. When `catalog` now has another version or other links, the old partial file is
    /// thrown away and the download starts again from what the catalog says today.
    public func resume(_ id: String, catalog: CatalogMod? = nil) {
        guard var job = jobs[id], tasks[id] == nil else { return }
        if let catalog, catalog.id == id, job.phase != .waitingForGame, !job.isActive, catalog.version != job.version || catalog.links != job.links {
            try? FileManager.default.removeItem(at: folder(id))
            job = ModDownload(id: id, name: catalog.name, version: catalog.version, links: catalog.links, sizeBytes: catalog.sizeBytes, kind: job.kind)
            job.phase = ModLink.plan(catalog.links).downloads.isEmpty ? .failed(.noLink) : .paused
            if job.phase == .failed(.noLink) {
                jobs[id] = job
                save(id)
                changed()
                return
            }
        }
        switch job.phase {
        case .paused, .waitingForGame:
            break
        case .failed:
            job.linkIndex = 0
            job.resolved = nil
        default:
            return
        }
        job.phase = .waiting
        jobs[id] = job
        save(id)
        changed()
        pump()
    }

    public func cancel(_ id: String) {
        guard jobs[id] != nil else { return }
        if let task = tasks[id] {
            intents[id] = .cancel
            task.cancel()
        } else {
            remove(id)
        }
    }

    /// A game ended: updates that were waiting for it join the library now.
    public func gameEnded() {
        for id in order where jobs[id]?.phase == .waitingForGame && tasks[id] == nil && swapAllowed() { jobs[id]?.phase = .waiting }
        pump()
    }

    private func remove(_ id: String) {
        jobs[id] = nil
        order.removeAll { $0 == id }
        intents[id] = nil
        try? FileManager.default.removeItem(at: folder(id))
        changed()
    }

    private func pump() {
        var running = jobs.values.filter { $0.phase == .downloading }.count
        for id in order where running < maxActive && jobs[id]?.phase == .waiting && tasks[id] == nil {
            jobs[id]?.phase = .downloading
            running += 1
            save(id)
            tasks[id] = Task { await self.execute(id) }
        }
        changed()
    }

    // MARK: One download

    private func fail(_ id: String, _ failure: ModDownload.Failure) {
        jobs[id]?.phase = .failed(failure)
        save(id)
    }

    private func execute(_ id: String) async {
        defer {
            tasks[id] = nil
            pump()
        }
        do {
            if jobs[id]?.file == nil {
                try checkSpace(id)
                let file = try await fetchAny(id)
                jobs[id]?.file = file.lastPathComponent
                jobs[id]?.total = nil
                save(id)
            }
            try await finish(id)
        } catch is CancellationError {
            if intents[id] == .cancel {
                remove(id)
            } else {
                jobs[id]?.phase = .paused
                jobs[id]?.received = bytesOnDisk(id)
                save(id)
            }
            intents[id] = nil
        } catch let failure as ModDownload.Failure {
            fail(id, failure)
        } catch {
            fail(id, .other(error.localizedDescription))
        }
    }

    private func checkSpace(_ id: String) throws {
        guard let job = jobs[id], job.sizeBytes > 0 else { return }
        let multiplier: Int64 = job.links.contains { $0.lowercased().contains(".iro") } ? 2 : 3
        let needed = max(0, job.sizeBytes - bytesOnDisk(id)) + job.sizeBytes * (multiplier - 1) + spaceMargin
        if let free = freeSpace(folder(id)), free < needed { throw ModDownload.Failure.noSpace(needed: needed, available: free) }
    }

    /// Tries the links in order, https first, until a file comes. A page in place of a file or a failed link goes on to the next one.
    private func fetchAny(_ id: String) async throws -> URL {
        guard let start = jobs[id] else { throw CancellationError() }
        let plan = ModLink.plan(start.links).downloads
        var last: ModDownload.Failure = .noLink
        var index = min(start.linkIndex, plan.count)
        while index < plan.count {
            jobs[id]?.linkIndex = index
            save(id)
            do {
                return try await fetch(id, plan[index])
            } catch let failure as ModDownload.Failure {
                if case .noSpace = failure { throw failure }
                last = failure
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as DownloadError {
                last = Self.failure(of: error)
            } catch let error as URLError {
                last = Self.failure(of: error)
            } catch {
                last = .other(error.localizedDescription)
            }
            index += 1
            jobs[id]?.resolved = nil
            jobs[id]?.received = 0
            changed()
        }
        throw last
    }

    static func failure(of error: DownloadError) -> ModDownload.Failure {
        switch error {
        case .http(let status, _), .rateLimited(_, let status): .http(status)
        default: .other(error.errorDescription ?? "download failed")
        }
    }

    static func failure(of error: URLError) -> ModDownload.Failure {
        switch error.code {
        case .unsupportedURL, .badURL, .redirectToNonExistentLocation, .httpTooManyRedirects: .refusedLink
        default: .offline
        }
    }

    private func fetch(_ id: String, _ link: ModLink) async throws -> URL {
        let isDrive: Bool
        var url: URL
        switch link {
        case .direct(let direct): url = direct; isDrive = false
        case .drive(let driveID):
            guard let made = ModLink.driveURL(driveID, base: driveBase) else { throw ModDownload.Failure.noLink }
            url = made; isDrive = true
        default: throw ModDownload.Failure.noLink
        }
        if let text = jobs[id]?.resolved, let again = URL(string: text), ModNetwork.isWeb(again) { url = again }
        let options = DownloadOptions(session: session, userAgent: ModNetwork.userAgent(version: ModNetwork.appVersion), retry: retry, keepsPartialFile: true,
                                      prefersSuggestedFilename: true)
        let target = folder(id)
        // Drive can send a page, then the file from the address on it: up to three hops.
        for _ in 0..<3 {
            jobs[id]?.resolved = url.absoluteString
            save(id)
            let file = try await Download.file(url, into: target, options: options) { progress in
                Task { await self.progress(id, progress) }
            }
            if let head = Self.head(of: file), ModLink.looksLikeHTML(head) {
                let page = Self.page(of: file)
                try? FileManager.default.removeItem(at: file)
                if isDrive, let next = ModLink.driveConfirm(html: page, page: url), next != url {
                    url = next
                    continue
                }
                throw isDrive && ModLink.driveQuota(html: page) ? ModDownload.Failure.driveQuota : ModDownload.Failure.notAFile
            }
            return try Self.named(file)
        }
        throw ModDownload.Failure.notAFile
    }

    private func progress(_ id: String, _ progress: DownloadProgress) {
        guard jobs[id]?.phase == .downloading else { return }
        jobs[id]?.received = progress.received
        jobs[id]?.total = progress.total
        changed()
    }

    static func head(of file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 2048)
    }

    static func page(of file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        return String(decoding: (try? handle.read(upToCount: 512 << 10)) ?? Data(), as: UTF8.self)
    }

    /// Gives a file the extension its first bytes say when its name has none we know.
    static func named(_ file: URL) throws -> URL {
        let known: Set<String> = ["iro", "zip", "7z", "rar"]
        if known.contains(file.pathExtension.lowercased()) { return file }
        let head = Self.head(of: file) ?? Data()
        let bytes = [UInt8](head.prefix(8))
        let ext: String?
        if bytes.starts(with: Array("IROS".utf8)) { ext = "iro" }
        else if bytes.starts(with: [0x50, 0x4B]) { ext = "zip" }
        else if bytes.starts(with: [0x37, 0x7A, 0xBC, 0xAF]) { ext = "7z" }
        else if bytes.starts(with: Array("Rar!".utf8)) { ext = "rar" }
        else { ext = nil }
        guard let ext else { return file }
        let target = file.deletingLastPathComponent().appending(path: file.deletingPathExtension().lastPathComponent + "." + ext)
        if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    // MARK: Joining the library

    private func finish(_ id: String) async throws {
        guard let job = jobs[id], let name = job.file else { return }
        if job.kind == .update, !swapAllowed() {
            jobs[id]?.phase = .waitingForGame
            save(id)
            return
        }
        jobs[id]?.phase = .adding
        save(id)
        changed()
        let file = folder(id).appending(path: name)
        let data = self.data
        let ref = ModAdder.CatalogRef(id: job.id, version: job.version)
        do {
            let outcome = try await ModAdder.add(file, to: data, catalog: ref)
            let done = jobs[id] ?? job
            remove(id)
            onAdded(done, outcome)
        } catch let failure {
            // A file that isn't a mod never joins the library, and isn't kept.
            try? FileManager.default.removeItem(at: file)
            jobs[id]?.file = nil
            if case .canceled = failure { throw CancellationError() }
            if case .notEnoughSpace(let needed, let available) = failure { throw ModDownload.Failure.noSpace(needed: needed, available: available) }
            throw ModDownload.Failure.add(failure.summary)
        }
    }
}

extension ModDownload.Failure: Error {}
