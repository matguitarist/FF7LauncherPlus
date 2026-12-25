import AppKit
import Darwin
import Foundation

/// Who a process is: its id, its program and when it started. A process id alone can be recycled by another program
/// after the game has ended; the three together can't.
public struct ProcessIdentity: Codable, Equatable, Sendable {
    public var pid: Int32
    public var executable: String
    /// When it started, in seconds since 1970 (to the microsecond).
    public var started: Double

    public init(pid: Int32, executable: String, started: Double) {
        self.pid = pid
        self.executable = executable
        self.started = started
    }

    /// What the system says about this process now, or nil when there is none (or it is a zombie).
    public static func read(pid: Int32) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let started = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return ProcessIdentity(pid: pid, executable: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), started: started)
    }

    /// True while the process with this id is still the one we recorded.
    public var isRunning: Bool {
        guard let now = Self.read(pid: pid) else { return false }
        return now.executable == executable && abs(now.started - started) < 0.01
    }
}

/// A game we started, kept in `<profile>/running.json` so a launcher that was quit and opened again still knows it.
public struct RunRecord: Codable, Equatable, Sendable {
    public var identity: ProcessIdentity
    public var profileID: UUID
    public var launched: Date
    /// The clock that stops while the Mac sleeps, in nanoseconds, so play time leaves sleep out.
    public var uptimeStart: UInt64
    /// Stop was pressed: the end is not a crash.
    public var stopRequested: Bool

    public init(identity: ProcessIdentity, profileID: UUID, launched: Date = Date(), uptimeStart: UInt64 = GameClock.uptime(),
                stopRequested: Bool = false) {
        self.identity = identity
        self.profileID = profileID
        self.launched = launched
        self.uptimeStart = uptimeStart
        self.stopRequested = stopRequested
    }

    public static func url(in home: URL) -> URL { home.appending(path: "running.json") }

    public static func load(in home: URL) -> RunRecord? {
        guard let data = try? Data(contentsOf: url(in: home)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RunRecord.self, from: data)
    }

    public func save(in home: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(in: home), options: .atomic)
    }

    public static func remove(in home: URL) {
        try? FileManager.default.removeItem(at: url(in: home))
    }

    /// Seconds the game has run, not counting time asleep. 0 when the Mac restarted since.
    public func playSeconds(now: UInt64 = GameClock.uptime()) -> Double {
        now >= uptimeStart ? Double(now - uptimeStart) / 1_000_000_000 : 0
    }
}

public enum GameClock {
    /// Nanoseconds since the Mac started, not counting sleep.
    public static func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

/// How a run ended, for the Play page.
public enum RunEnding: Equatable, Sendable {
    /// The player quit the game.
    case normal
    /// We stopped it.
    case stopped
    /// It died: "FF7 stopped unexpectedly".
    case unexpected(Reason)

    public enum Reason: Equatable, Sendable {
        case signal(Int32)
        case status(Int32)
        /// It ended in the first seconds without saying it finished.
        case tooQuick
        /// Its log doesn't say it finished.
        case noCleanExit
    }

    /// A run that ends before this has to say it finished.
    public static let quickSeconds = 10.0

    /// What the game prints when it quits by itself.
    public static func isCleanExit(log: String) -> Bool {
        log.contains("game exited (0)") || log.contains("game finished with 0")
    }

    /// `status` and `signal` are nil for a game we found again after a restart (we couldn't wait for it).
    public static func classify(status: Int32?, signal: Int32?, stopRequested: Bool, seconds: Double, log: String) -> RunEnding {
        if stopRequested { return .stopped }
        if let signal { return .unexpected(.signal(signal)) }
        if let status, status != 0 { return .unexpected(.status(status)) }
        let clean = isCleanExit(log: log)
        if !clean {
            if status == nil { return .unexpected(.noCleanExit) }
            if seconds < quickSeconds { return .unexpected(.tooQuick) }
        }
        return .normal
    }

    /// The last 64 KB of a log file, as text.
    public static func logTail(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }
}

/// Stops the game we started, and only it.
public enum GameStop {
    public struct Timing: Sendable {
        /// After `terminate` the game gets this long to quit before SIGTERM, and this long in all before SIGKILL.
        public var termAfter: Duration
        public var killAfter: Duration
        public var poll: Duration

        public init(termAfter: Duration = .seconds(3), killAfter: Duration = .seconds(10), poll: Duration = .milliseconds(100)) {
            self.termAfter = termAfter
            self.killAfter = killAfter
            self.poll = poll
        }
    }

    /// The polite quit, as AppKit does for Cmd-Q.
    public static let terminateApp: @Sendable (Int32) -> Void = { pid in
        _ = NSRunningApplication(processIdentifier: pid)?.terminate()
    }

    /// Asks the game to quit, then sends SIGTERM, then SIGKILL, each only while the process is still the one in the
    /// record. Returns true when it has ended.
    @discardableResult
    public static func stop(_ record: RunRecord, home: URL, timing: Timing = Timing(),
                            terminate: @Sendable (Int32) -> Void = terminateApp,
                            signal send: @Sendable (Int32, Int32) -> Void = { pid, signal in _ = kill(pid, signal) }) async -> Bool {
        let identity = record.identity
        // A game that already ended on its own wasn't stopped by us: its end is judged as it is.
        guard identity.isRunning else { return true }
        var marked = record
        marked.stopRequested = true
        try? marked.save(in: home)
        terminate(identity.pid)
        let start = ContinuousClock.now
        // Each step counts from the one before it, not from the start: when the Mac stalls past both delays, the
        // game still gets its SIGTERM and the time to act on it.
        var termSent: ContinuousClock.Instant?, killSent: ContinuousClock.Instant?
        while identity.isRunning {
            let now = ContinuousClock.now
            if let termSent {
                if now - termSent >= timing.killAfter - timing.termAfter {
                    send(identity.pid, SIGKILL)
                    if killSent == nil { killSent = now }
                }
            } else if now - start >= timing.termAfter {
                termSent = now
                send(identity.pid, SIGTERM)
            }
            if let killSent, now - killSent >= .seconds(5) { return false }
            try? await Task.sleep(for: timing.poll)
        }
        return true
    }
}
