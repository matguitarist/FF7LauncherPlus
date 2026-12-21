import FF7Mods
import FileKit
import Foundation
import PictureKit
import ImageIO
import UniformTypeIdentifiers

/// What `info.json` keeps about a mod of the library.
public struct ModRecord: Codable, Sendable, Equatable {
    /// Our id, and the folder's name. The mod.xml ID in lower case when it is a GUID, else one we made.
    public var id: String
    public var name: String
    public var author: String
    public var version: String
    /// The mod.xml ID (the 7th Heaven catalog's), when there is one.
    public var catalogID: String?
    /// The catalog's version of this mod when it came from the catalog (the mod.xml's own can differ).
    public var catalogVersion: String?
    public var added: Date
    /// The file or folder the mod came from, by name.
    public var originalName: String
    /// `mod.iro` or `content`, inside the mod's folder.
    public var content: String
    public var hasModXML: Bool
    /// Whether `id` came from the mod.xml (so adding it again finds it), or was made up.
    public var guidBased: Bool

    public static let iroName = "mod.iro"
    public static let folderName = "content"
}

/// A mod of the library with what its mod.xml says. The library is shared by every profile.
public struct LibraryMod: Sendable, Identifiable, Equatable {
    public var record: ModRecord
    public var folder: URL
    public var info: ModInfo?

    public var id: String { record.id }

    public var name: String {
        let named = info?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return named.isEmpty ? record.name : named
    }

    /// The .iro file or the folder with mod.xml at its root: what profile.xml points at, by absolute path.
    public var contentURL: URL {
        folder.appending(path: record.content, directoryHint: record.content == ModRecord.iroName ? .notDirectory : .isDirectory)
    }

    public var place: ModContent.Place {
        record.content == ModRecord.iroName ? .iro(contentURL) : .folder(contentURL)
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: contentURL.path) }
    public var needsWindowsCode: Bool { info?.needsWindowsCode ?? false }
    public var previewURL: URL {
        let base = folder.appending(path: "preview")
        return PictureFile.find(base: base) ?? base.appendingPathExtension("heic")
    }
}

/// The library: `<data>/Mods/<id>/` with `info.json`, the content (`mod.iro`, or `content/` with mod.xml at its root) and a small
/// `preview.png`. It is ours: the player's own files are only ever read, and never moved.
public enum ModLibrary {
    public static func folder(in data: URL) -> URL { data.appending(path: "Mods", directoryHint: .isDirectory) }

    static func record(in folder: URL) -> JSONFile<ModRecord> { JSONFile(folder.appending(path: "info.json")) }

    /// Every mod in the library, by name. A folder with no readable info.json is not one.
    public static func load(in data: URL) -> [LibraryMod] {
        let root = folder(in: data)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var mods: [LibraryMod] = []
        for name in names where !name.hasPrefix(".") {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard let record = try? record(in: folder).load(), record.id == name else { continue }
            var mod = LibraryMod(record: record, folder: folder, info: nil)
            mod.info = ModContent(mod.place).modInfo()
            mods.append(mod)
        }
        return mods.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Staging folders of an add that was cut short (the app was quit): nothing is adding at launch, so all go.
    public static func removeStaging(in data: URL) {
        let root = folder(in: data)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(".staging-") {
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }

    /// Moves the mod's folder to the Trash. The mod stays in every profile's list as a mod that isn't there, until the profile forgets it.
    public static func remove(_ mod: LibraryMod, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try trash(mod.folder)
    }
}

/// Why a file couldn't join the library. English words are for the log; the app says it in its own language.
public enum ModAddFailure: Error, Equatable, Sendable {
    public enum Why: Equatable, Sendable {
        /// Not an .iro, an archive or a folder.
        case unknownFile
        /// An archive or folder with no mod in it.
        case nothingInside
        /// An .iro the game can't read: `IroError` in words.
        case unreadableIro(String)
    }

    case missing(String)
    case notAMod(Why)
    case notEnoughSpace(needed: Int64, available: Int64)
    /// A name or a link that would land outside the folder.
    case unsafe(String)
    /// The archive tool's own words.
    case archive(String)
    case canceled
    case write(String)

    public var summary: String {
        switch self {
        case .missing(let path): "\(path) isn't there"
        case .notAMod(.unknownFile): "this isn't an .iro, an archive or a folder"
        case .notAMod(.nothingInside): "there is no mod in it"
        case .notAMod(.unreadableIro(let why)): "the .iro can't be read: \(why)"
        case .notEnoughSpace(let needed, let available): "not enough space (needs \(needed) bytes, \(available) free)"
        case .unsafe(let name): "it would write outside its folder: \(name)"
        case .archive(let text): "the archive can't be unpacked: \(text)"
        case .canceled: "canceled"
        case .write(let text): "can't write: \(text)"
        }
    }
}
