import FF7Mods
import FileKit
import Foundation

/// What we found about Windows code in a mod before downloading it (S-015). Never "compatible": only what was found.
public struct ModCheckResult: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable { case needsWindowsCode, noneFound, couldNotCheck }

    public enum Why: Codable, Equatable, Sendable {
        /// .7z and .rar can't be read without downloading them whole.
        case unsupportedFormat(String)
        /// The server sends the whole file instead of the part asked for.
        case noRanges
        /// The directory or mod.xml is bigger than the 8 MB we allow ourselves.
        case tooBig
        case offline
        case http(Int)
        case unreadable
        case noLink
        /// A page came in place of the file (Google Drive's confirmation).
        case notAFile
        /// The zip holds archives inside it that we can't open from here.
        case nestedArchive
    }

    public var verdict: Verdict
    /// The DLLs and plugin lines that showed Windows code.
    public var evidence: [String] = []
    public var why: Why?
    /// Read from the downloaded files, not guessed from a distance.
    public var fromFiles = false
    /// Bytes asked for from the server.
    public var bytesRead = 0

    public init(verdict: Verdict, evidence: [String] = [], why: Why? = nil, fromFiles: Bool = false, bytesRead: Int = 0) {
        self.verdict = verdict
        self.evidence = evidence
        self.why = why
        self.fromFiles = fromFiles
        self.bytesRead = bytesRead
    }

    /// From the mod's real files in the library.
    public static func real(of mod: LibraryMod) -> ModCheckResult {
        let names = ModContent(mod.place).fileNames()
        let evidence = WindowsCode.evidence(info: mod.info, fileNames: names)
        return ModCheckResult(verdict: evidence.isEmpty ? .noneFound : .needsWindowsCode, evidence: evidence, fromFiles: true)
    }
}

/// Reads a mod's directory and mod.xml with HTTP range requests (an .iro or a .zip), never more than 8 MB in all, and says whether it shows Windows
/// code. Answers are cached by catalog ID and version. It checks the mod it is asked about, never the whole catalog.
public actor ModChecker {
    public static let budget = 8 << 20

    private let session: URLSession
    private let driveBase: String
    private let budget: Int
    private let file: JSONFile<[String: ModCheckResult]>?
    private var answers: [String: ModCheckResult]

    public init(file: URL?, session: URLSession = ModNetwork.session(timeout: 20), driveBase: String = "https://drive.usercontent.google.com/download", budget: Int = ModChecker.budget) {
        self.session = session
        self.driveBase = driveBase
        self.budget = budget
        self.file = file.map { JSONFile($0) }
        var loaded: [String: ModCheckResult] = [:]
        if let file, let value = try? JSONFile<[String: ModCheckResult]>(file).load() { loaded = value }
        answers = loaded
    }

    public static func key(_ mod: CatalogMod) -> String { "\(mod.id)@\(mod.version)" }

    public func cached(_ mod: CatalogMod) -> ModCheckResult? { answers[Self.key(mod)] }

    /// After a download: what the real files say replaces what we guessed.
    public func store(_ result: ModCheckResult, id: String, version: String) {
        answers["\(id)@\(version)"] = result
        try? file?.save(answers)
    }

    public func check(_ mod: CatalogMod) async -> ModCheckResult {
        if let known = answers[Self.key(mod)] { return known }
        let result = await probe(mod)
        // An answer about the mod is kept; one about the network is asked again next time.
        switch result.why {
        case .offline?, .http?, .unreadable?, .notAFile?: break
        default:
            answers[Self.key(mod)] = result
            try? file?.save(answers)
        }
        return result
    }

    private func probe(_ mod: CatalogMod) async -> ModCheckResult {
        guard let link = ModLink.plan(mod.links).downloads.first else { return ModCheckResult(verdict: .couldNotCheck, why: .noLink) }
        let url: URL
        switch link {
        case .direct(let direct):
            url = direct
            let ext = direct.pathExtension.lowercased()
            if ext == "7z" || ext == "rar" { return ModCheckResult(verdict: .couldNotCheck, why: .unsupportedFormat(ext)) }
        case .drive(let id):
            guard let made = ModLink.driveURL(id, base: driveBase) else { return ModCheckResult(verdict: .couldNotCheck, why: .noLink) }
            url = made
        default:
            return ModCheckResult(verdict: .couldNotCheck, why: .noLink)
        }
        let session = self.session, budget = self.budget
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: Self.run(url: url, session: session, budget: budget))
            }
        }
    }

    // MARK: On a thread of its own (the readers block)

    static func run(url: URL, session: URLSession, budget: Int) -> ModCheckResult {
        let source = RangeSource(url: url, session: session, budget: budget)
        func done(_ verdict: ModCheckResult.Verdict, _ evidence: [String] = [], _ why: ModCheckResult.Why? = nil) -> ModCheckResult {
            ModCheckResult(verdict: verdict, evidence: evidence, why: why, bytesRead: source.spent)
        }
        guard let first = source.probe() else { return done(.couldNotCheck, [], source.failure ?? .unreadable) }
        let magic = [UInt8](first.prefix(8))
        if magic.starts(with: Array("IROS".utf8)) {
            do {
                let archive = try IroArchive(size: source.size, read: { offset, count throws(IroError) in
                    do { return try source.read(offset, count) } catch { throw IroError.unreadable }
                })
                let names = archive.entries.map(\.name)
                var info: ModInfo?
                if archive.entry(named: "mod.xml") != nil {
                    guard let data = try? archive.data(named: "mod.xml", limit: 1 << 20) else { return done(.couldNotCheck, [], source.failure ?? .unreadable) }
                    info = ModInfo.parse(data)
                }
                let evidence = WindowsCode.evidence(info: info, fileNames: names)
                return done(evidence.isEmpty ? .noneFound : .needsWindowsCode, evidence)
            } catch {
                return done(.couldNotCheck, [], source.failure ?? .unreadable)
            }
        }
        if magic.starts(with: [0x50, 0x4B]) {
            do {
                let reader: ZipDirectory.Reader = { offset, count in try source.read(offset, count) }
                let zip = try ZipDirectory(size: source.size, read: reader)
                let names = zip.entries.map(\.name)
                var info: ModInfo?
                if let entry = zip.modXML {
                    let data = try zip.data(of: entry, limit: 1 << 20, read: reader)
                    info = ModInfo.parse(data)
                }
                let evidence = WindowsCode.evidence(info: info, fileNames: names)
                if !evidence.isEmpty { return done(.needsWindowsCode, evidence) }
                let nested = names.contains { ["iro", "7z", "rar", "zip"].contains(($0 as NSString).pathExtension.lowercased()) }
                if nested && info == nil { return done(.couldNotCheck, [], .nestedArchive) }
                return done(.noneFound)
            } catch ZipDirectory.Failure.tooLarge {
                return done(.couldNotCheck, [], .tooBig)
            } catch {
                return done(.couldNotCheck, [], source.failure ?? .unreadable)
            }
        }
        if magic.starts(with: [0x37, 0x7A, 0xBC, 0xAF]) { return done(.couldNotCheck, [], .unsupportedFormat("7z")) }
        if magic.starts(with: Array("Rar!".utf8)) { return done(.couldNotCheck, [], .unsupportedFormat("rar")) }
        if ModLink.looksLikeHTML(Data(first)) { return done(.couldNotCheck, [], .notAFile) }
        return done(.couldNotCheck, [], .unreadable)
    }
}

/// Reads parts of a remote file with Range requests, one at a time, within a budget. A server that doesn't answer 206 is "no ranges", and a body
/// is never read past the part asked for.
final class RangeSource: @unchecked Sendable {
    let url: URL
    let session: URLSession
    let budget: Int
    private let lock = NSLock()
    private var spentBytes = 0
    private var failed: ModCheckResult.Why?
    private(set) var size: UInt64 = 0

    init(url: URL, session: URLSession, budget: Int) {
        self.url = url
        self.session = session
        self.budget = budget
    }

    var spent: Int { lock.withLock { spentBytes } }
    var failure: ModCheckResult.Why? { lock.withLock { failed } }

    private func fail(_ why: ModCheckResult.Why) { lock.withLock { if failed == nil { failed = why } } }

    /// The first bytes, and the file's size.
    func probe() -> [UInt8]? {
        guard let (bytes, total) = fetch(offset: 0, count: 16, first: true) else { return nil }
        size = total
        return bytes
    }

    func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
        guard count >= 0 else { throw ZipDirectory.Failure.unreadable }
        if count == 0 { return [] }
        guard let (bytes, _) = fetch(offset: offset, count: count, first: false) else { throw ZipDirectory.Failure.unreadable }
        return bytes
    }

    /// Negative offsets are not used: the size comes from the first answer.
    private func fetch(offset: UInt64, count: Int, first: Bool) -> ([UInt8], UInt64)? {
        let would = lock.withLock { spentBytes + count }
        if would > budget { fail(.tooBig); return nil }
        lock.withLock { spentBytes = would }
        var request = ModNetwork.request(url, headers: ["Range": "bytes=\(offset)-\(offset + UInt64(count) - 1)", "Accept-Encoding": "identity"])
        request.timeoutInterval = 20
        let collector = RangeCollector(limit: count)
        let task = session.dataTask(with: request)
        task.delegate = collector
        task.resume()
        if collector.semaphore.wait(timeout: .now() + 30) == .timedOut { task.cancel(); fail(.offline); return nil }
        if let why = collector.why { fail(why); return nil }
        guard collector.body.count == count || (first && collector.body.count > 0 && collector.body.count < count) else { fail(.unreadable); return nil }
        return (collector.body, collector.total)
    }
}

/// One range response: 206 and its Content-Range, or a failure; stops at `limit` bytes.
final class RangeCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    let limit: Int
    var body: [UInt8] = []
    var total: UInt64 = 0
    var why: ModCheckResult.Why?
    private var finished = false

    init(limit: Int) { self.limit = limit }

    private func finish() { if !finished { finished = true; semaphore.signal() } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, ModNetwork.isWeb(url) else { completionHandler(nil); return }
        var next = request
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") { next.setValue(range, forHTTPHeaderField: "Range") }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { why = .unreadable; completionHandler(.cancel); return }
        if http.statusCode == 206 {
            if let header = http.value(forHTTPHeaderField: "Content-Range"), let slash = header.lastIndex(of: "/"), let all = UInt64(header[header.index(after: slash)...]) { total = all }
            completionHandler(.allow)
        } else if http.statusCode == 200 {
            // The whole file is coming: that is no ranges. Stop at once.
            why = .noRanges
            completionHandler(.cancel)
        } else {
            why = .http(http.statusCode)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.append(contentsOf: data.prefix(max(0, limit - body.count)))
        if body.count >= limit { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if why == nil, let error, body.count < limit {
            why = (error as? URLError)?.code == .cancelled ? .unreadable : .offline
        }
        if why == nil, total == 0 { why = .unreadable }
        finish()
    }
}
