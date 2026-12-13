import CryptoKit
import Foundation

/// Why a folder can't be used as the player's copy of FF7.
public enum GameProblem: Error, Sendable, Hashable {
    /// Nothing in it looks like FF7.
    case notFF7
    /// FF7, but not the 2026 Steam release (an older release, or another build of the exe).
    case wrongVersion
    /// The right release, with folders of the game's data missing (relative to `ff7/workingdir/data`).
    case missingData([String])
    /// A folder or file we can't open, or an exe cut short.
    case unreadable
}

/// A copy of FF7 that will work: the install folder (the one that holds `ff7`), the exe's SHA-1 and the languages present.
public struct GameCopy: Sendable, Hashable {
    public var folder: URL
    public var exeSHA1: String
    public var languages: [Profile.GameLanguage]

    public init(folder: URL, exeSHA1: String, languages: [Profile.GameLanguage]) {
        self.folder = folder
        self.exeSHA1 = exeSHA1
        self.languages = languages
    }
}

/// Checks a folder for Steam's 2026 release of FF7 (app 3837340). Everything here only reads: files are opened for
/// reading, nothing is created or changed. Blocking (it hashes the 6 MB exe): call it off the main thread.
public enum GameCheck {
    /// The exe, relative to the install folder.
    public static let exePath = "ff7/resources/ff7_1.02/ff7_en"
    /// The game's data, relative to the install folder.
    public static let dataPath = "ff7/workingdir/data"
    /// Folders that must be in the data folder, relative to it.
    public static let requiredData = ["battle", "field", "menu", "minigame", "movies", "music", "sound", "wm",
                                      "lang-en/kernel", "lang-en/battle"]
    static let languageFolders: [(Profile.GameLanguage, String)] = [(.en, "lang-en"), (.fr, "lang-fr"), (.de, "lang-de"), (.es, "lang-es")]

    /// What the 1.02 exe has to be.
    static let machine: UInt16 = 0x14C
    static let imageBase: UInt64 = 0x400000
    static let entryPoint: UInt64 = 0x40B6E0
    static let needle = Data("AF3DN.P".utf8)

    /// Checks `folder`, or the install it is in or above (see `locate`).
    public static func check(_ folder: URL) -> Result<GameCopy, GameProblem> {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue,
              (try? fm.contentsOfDirectory(atPath: folder.path)) != nil else { return .failure(.unreadable) }
        guard let root = locate(folder) else { return .failure(.notFF7) }

        let exe = root.appending(path: exePath)
        guard fm.fileExists(atPath: exe.path) else { return .failure(.wrongVersion) }
        let sha1: String
        switch inspect(exe) {
        case .success(let hash): sha1 = hash
        case .failure(let problem): return .failure(problem)
        }

        let data = root.appending(path: dataPath, directoryHint: .isDirectory)
        let missing = requiredData.filter { !isFolder(data.appending(path: $0, directoryHint: .isDirectory)) }
        if !missing.isEmpty { return .failure(.missingData(missing)) }
        let languages = languageFolders.filter { isFolder(data.appending(path: $0.1, directoryHint: .isDirectory)) }.map(\.0)
        return .success(GameCopy(folder: root, exeSHA1: sha1, languages: languages))
    }

    /// The install folder for what the player picked: the folder itself, a folder inside it (up to five levels up), or
    /// `steamapps`, `steamapps/common` or a library above it (a few levels down, at most 400 folders looked at).
    public static func locate(_ folder: URL) -> URL? {
        var up = folder.standardizedFileURL
        for _ in 0...5 {
            if looksLikeFF7(up) { return up }
            let parent = up.deletingLastPathComponent()
            if parent.path == up.path { break }
            up = parent
        }
        var level = [folder.standardizedFileURL]
        var looked = 0
        for _ in 0..<3 {
            var next: [URL] = []
            for dir in level {
                for child in subfolders(of: dir) {
                    looked += 1
                    if looked > 400 { return nil }
                    if looksLikeFF7(child) { return child }
                    next.append(child)
                }
            }
            level = next
        }
        return nil
    }

    // MARK: Pieces

    /// A folder with `ff7` (holding resources or workingdir) in it, or an older release's exe beside a data folder.
    static func looksLikeFF7(_ folder: URL) -> Bool {
        let fm = FileManager.default
        let ff7 = folder.appending(path: "ff7", directoryHint: .isDirectory)
        if isFolder(ff7), isFolder(ff7.appending(path: "resources")) || isFolder(ff7.appending(path: "workingdir")) { return true }
        for name in ["FF7.exe", "ff7.exe", "ff7_en.exe"] where fm.fileExists(atPath: folder.appending(path: name).path) { return true }
        return false
    }

    static func isFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func subfolders(of dir: URL) -> [URL] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        return names.filter { !$0.hasPrefix(".") }.map { dir.appending(path: $0, directoryHint: .isDirectory) }.filter(isFolder)
    }

    /// Reads the exe once: its header, its SHA-1 and a search for "AF3DN.P". Returns the SHA-1 when it is the 1.02 exe.
    static func inspect(_ exe: URL) -> Result<String, GameProblem> {
        guard let handle = try? FileHandle(forReadingFrom: exe) else { return .failure(.unreadable) }
        defer { try? handle.close() }
        do {
            guard let head = try handle.read(upToCount: 65_536) else { return .failure(.notFF7) }
            switch PEHeader.parse(head) {
            case .notPE: return .failure(.notFF7)
            case .truncated: return .failure(.unreadable)
            case .ok(let header):
                guard header.machine == machine, header.is32Bit, header.imageBase == imageBase,
                      header.imageBase + UInt64(header.entryRVA) == entryPoint else { return .failure(.wrongVersion) }
            }
            var hasher = Insecure.SHA1()
            hasher.update(data: head)
            var found = head.range(of: needle) != nil
            var tail = head.suffix(needle.count - 1)
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
                if !found { found = (tail + chunk).range(of: needle) != nil }
                tail = chunk.suffix(needle.count - 1)
            }
            guard found else { return .failure(.wrongVersion) }
            return .success(hasher.finalize().map { String(format: "%02x", $0) }.joined())
        } catch {
            return .failure(.unreadable)
        }
    }
}

/// The few fields of a Windows exe's header we check, read with bounds checks: a short or garbage file gives a verdict, never a crash.
struct PEHeader: Equatable {
    enum Parse: Equatable {
        /// Not a Windows exe (no "MZ", or no "PE" where the DOS header points).
        case notPE
        /// Starts like one and stops before the fields we need.
        case truncated
        case ok(PEHeader)
    }

    var machine: UInt16
    var is32Bit: Bool
    var entryRVA: UInt32
    var imageBase: UInt64

    static func parse(_ data: Data) -> Parse {
        func u16(_ at: Int) -> UInt16? {
            guard at >= 0, at <= data.count - 2 else { return nil }
            return UInt16(data[data.startIndex + at]) | UInt16(data[data.startIndex + at + 1]) << 8
        }
        func u32(_ at: Int) -> UInt32? {
            guard let low = u16(at), let high = u16(at + 2) else { return nil }
            return UInt32(low) | UInt32(high) << 16
        }
        guard data.count >= 2, data[data.startIndex] == 0x4D, data[data.startIndex + 1] == 0x5A else { return .notPE }
        guard let lfanew32 = u32(0x3C) else { return .truncated }
        guard lfanew32 >= 0x40, lfanew32 <= 0x10000 else { return .notPE }
        let pe = Int(lfanew32)
        guard let signature = u32(pe) else { return .truncated }
        guard signature == 0x0000_4550 else { return .notPE }
        guard let machine = u16(pe + 4), let magic = u16(pe + 24) else { return .truncated }
        let optional = pe + 24
        guard let entry = u32(optional + 16) else { return .truncated }
        switch magic {
        case 0x10B:
            guard let base = u32(optional + 28) else { return .truncated }
            return .ok(PEHeader(machine: machine, is32Bit: true, entryRVA: entry, imageBase: UInt64(base)))
        case 0x20B:
            guard let low = u32(optional + 24), let high = u32(optional + 28) else { return .truncated }
            return .ok(PEHeader(machine: machine, is32Bit: false, entryRVA: entry, imageBase: UInt64(low) | UInt64(high) << 32))
        default:
            return .notPE
        }
    }
}
