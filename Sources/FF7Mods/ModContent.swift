import Foundation

/// The files of one mod, wherever they are: inside an .iro or in a folder. Names are looked up in any case with either slash,
/// and a name that climbs out of the mod ("..") finds nothing.
public final class ModContent: @unchecked Sendable {
    public enum Place: Sendable, Equatable {
        case iro(URL)
        case folder(URL)
    }

    public let place: Place
    private let archive: IroArchive?
    public let openError: IroError?

    public init(_ place: Place) {
        self.place = place
        switch place {
        case .iro(let url):
            do { archive = try IroArchive(url: url); openError = nil } catch { archive = nil; openError = error }
        case .folder:
            archive = nil
            openError = nil
        }
    }

    public var iro: IroArchive? { archive }

    /// A file's bytes, or nil when it isn't there, is too big, or can't be read.
    public func read(_ name: String, limit: Int) -> Data? {
        if let archive { return try? archive.data(named: name, limit: limit) }
        guard case .folder(let root) = place, let url = Self.resolve(name, in: root) else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    public func contains(_ name: String) -> Bool {
        if let archive { return archive.entry(named: name) != nil }
        guard case .folder(let root) = place else { return false }
        return Self.resolve(name, in: root) != nil
    }

    /// Every file name (relative, "/" separators), at most `limit` of them.
    public func fileNames(limit: Int = 200_000) -> [String] {
        if let archive { return archive.entries.prefix(limit).map { $0.name.replacingOccurrences(of: "\\", with: "/") } }
        guard case .folder(let root) = place,
              let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var names: [String] = []
        let prefix = root.standardizedFileURL.path + "/"
        for case let url as URL in walker {
            if names.count >= limit { break }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            if path.hasPrefix(prefix) { names.append(String(path.dropFirst(prefix.count))) }
        }
        return names
    }

    /// The mod.xml, read and parsed; nil when there is none or it isn't a mod description.
    public func modInfo() -> ModInfo? {
        read("mod.xml", limit: XMLTree.byteLimit).flatMap(ModInfo.parse)
    }

    /// A path inside a folder, matched in any case, never leaving it.
    public static func resolve(_ name: String, in root: URL) -> URL? {
        var url = root
        let fm = FileManager.default
        for part in name.replacingOccurrences(of: "\\", with: "/").split(separator: "/") where part != "." {
            guard part != "..", !part.isEmpty else { return nil }
            let exact = url.appending(path: String(part))
            if fm.fileExists(atPath: exact.path) { url = exact; continue }
            guard let names = try? fm.contentsOfDirectory(atPath: url.path),
                  let hit = names.first(where: { $0.caseInsensitiveCompare(String(part)) == .orderedSame }) else { return nil }
            url = url.appending(path: hit)
        }
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
        // A link that leaves the mod is not followed.
        let resolved = url.resolvingSymlinksInPath().path, base = root.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(base.hasSuffix("/") ? base : base + "/") else { return nil }
        return url
    }
}
