import Foundation
import Synchronization

/// Removes a folder tree and never follows a link: a link inside it (the build's `game/data` points into the
/// player's FF7) is removed itself, and what it points at is left alone.
public enum SafeRemove {
    public static func tree(_ url: URL) throws {
        let fm = FileManager.default
        guard let type = try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType else { return }
        if type == .typeDirectory {
            // A read-only folder can't lose its files.
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            for name in try fm.contentsOfDirectory(atPath: url.path) {
                try tree(url.appending(path: name))
            }
        }
        // For a link this removes the link, for a file the file, for an emptied folder the folder.
        try fm.removeItem(at: url)
    }
}

/// The full output of a build, in `<data>/Logs/build.log`. The last build's log is kept as `build.previous.log`.
public final class BuildLog: Sendable {
    public let url: URL
    private let handle = Mutex<FileHandle?>(nil)

    public static func url(in data: URL) -> URL { data.appending(path: "Logs/build.log") }
    public static func previousURL(in data: URL) -> URL { data.appending(path: "Logs/build.previous.log") }

    /// Starts a log, keeping the one before it.
    public init(data: URL) {
        url = Self.url(in: data)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: Self.previousURL(in: data))
            try? fm.moveItem(at: url, to: Self.previousURL(in: data))
        }
        fm.createFile(atPath: url.path, contents: nil)
        handle.withLock { $0 = try? FileHandle(forWritingTo: url) }
    }

    public func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        handle.withLock { try? $0?.write(contentsOf: data) }
    }

    public func close() {
        handle.withLock {
            try? $0?.close()
            $0 = nil
        }
    }

    /// The last `count` lines of a log file, for the sheet.
    public static func tail(of file: URL, count: Int = 400) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let from = size > 262_144 ? size - 262_144 : 0
        try? handle.seek(toOffset: from)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if from > 0 { lines.removeFirst() }
        return lines.suffix(count).joined(separator: "\n")
    }
}

/// The game built from this recipe, kept in `<data>/Engine/<recipe version>/`.
public struct EngineInfo: Codable, Equatable, Sendable {
    public var recipeVersion: String
    /// SHA-1 of the exe of the copy of FF7 it was built from.
    public var exeSHA1: String
    public var built: Date

    public init(recipeVersion: String, exeSHA1: String, built: Date) {
        self.recipeVersion = recipeVersion
        self.exeSHA1 = exeSHA1
        self.built = built
    }

    public static let appName = "GJ Materia.app"

    public static func folder(in data: URL, version: String) -> URL {
        data.appending(path: "Engine/\(version)", directoryHint: .isDirectory)
    }

    public static func app(in data: URL, version: String) -> URL {
        folder(in: data, version: version).appending(path: appName, directoryHint: .isDirectory)
    }

    /// The built game for exactly this recipe version, when it is there.
    public static func load(in data: URL, version: String) -> EngineInfo? {
        let folder = folder(in: data, version: version)
        guard FileManager.default.fileExists(atPath: app(in: data, version: version).path),
              let bytes = try? Data(contentsOf: folder.appending(path: "engine.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let info = try? decoder.decode(EngineInfo.self, from: bytes) else { return nil }
        // The folder is the version: a file that says otherwise is not trusted.
        return info.recipeVersion == version ? info : nil
    }

    /// The game for this recipe version, else the newest game from an older recipe that was built from the chosen copy
    /// (`exeSHA1`), so a recipe bump doesn't hide a working game. Folders being written (`.staging-*`) are ignored.
    public static func load(in data: URL, version: String, exeSHA1: String?) -> EngineInfo? {
        if let current = load(in: data, version: version) { return current }
        guard let exeSHA1 else { return nil }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Engine").path)) ?? []
        return names
            .filter { !$0.hasPrefix(".") && $0 != version }
            .compactMap { load(in: data, version: $0) }
            .filter { $0.exeSHA1 == exeSHA1 }
            .max { $0.built < $1.built }
    }

    func write(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appending(path: "engine.json"))
    }
}
