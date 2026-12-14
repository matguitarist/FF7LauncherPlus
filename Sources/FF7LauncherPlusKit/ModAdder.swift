import ArchiveKit
import FF7Mods
import CoreGraphics
import FileKit
import Foundation
import ImageIO
import ProcessKit
import UniformTypeIdentifiers

/// Adds a file or folder to the library (S-010): an .iro, a .7z, .zip or .rar (or any archive macOS's tar reads), or a folder.
/// The player's file is only read, never changed or moved. Everything is made in a staging folder on the data volume
/// and moved into place whole.
public enum ModAdder {
    public enum Stage: Equatable, Sendable {
        case checking
        case unpacking
        case copying
        case reading
        case finishing
    }

    public struct Added: Sendable, Equatable {
        public var record: ModRecord
        /// The mod was in the library already: its files were replaced, its place in every profile stays.
        public var updated: Bool
    }

    public struct Outcome: Sendable {
        public var added: [Added] = []
        /// Mods found but not added: their name and why.
        public var skipped: [(name: String, failure: ModAddFailure)] = []
    }

    /// Folder names a plain 7th Heaven mod holds at its root: such a folder is the mod's content, not a wrapper.
    static let gameFolders: Set<String> = ["data", "textures", "direct", "music", "sfx", "ambient", "lighting", "mesh", "override", "save",
                                           "shaders", "time", "voice", "widescreen", "hext", "mods", "movies", "menu", "field", "battle", "char", "world"]
    static let junk: Set<String> = [".ds_store", "__macosx", "thumbs.db", ".git"]
    static let scanDepth = 3

    // MARK: What is inside

    /// A mod found in a folder.
    struct Candidate: Equatable {
        enum Kind: Equatable { case iro, folder }
        var url: URL
        var kind: Kind
        var name: String
    }

    /// The mods in a folder: an .iro or a folder with mod.xml at any level up to 3; else the folder itself as a plain 7th Heaven mod.
    static func find(in root: URL, name: String) -> [Candidate] {
        let fm = FileManager.default
        func entries(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [])
                .filter { !junk.contains($0.lastPathComponent.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        func isFolder(_ url: URL) -> Bool {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
        func hasModXML(_ url: URL) -> Bool { ModContent.resolve("mod.xml", in: url) != nil }
        if hasModXML(root) { return [Candidate(url: root, kind: .folder, name: name)] }
        var found: [Candidate] = []
        func walk(_ url: URL, depth: Int) {
            for item in entries(url) {
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey])
                if values?.isRegularFile == true, item.pathExtension.lowercased() == "iro" {
                    found.append(Candidate(url: item, kind: .iro, name: item.deletingPathExtension().lastPathComponent))
                } else if isFolder(item) {
                    if hasModXML(item) {
                        found.append(Candidate(url: item, kind: .folder, name: item.lastPathComponent))
                    } else if depth < scanDepth {
                        walk(item, depth: depth + 1)
                    }
                }
            }
        }
        walk(root, depth: 1)
        if !found.isEmpty { return found }
        // Plain 7th Heaven folders: the content as it is, minus one wrapper folder around it.
        let top = entries(root)
        guard !top.isEmpty else { return [] }
        if top.count == 1, isFolder(top[0]), !gameFolders.contains(top[0].lastPathComponent.lowercased()) {
            return [Candidate(url: top[0], kind: .folder, name: top[0].lastPathComponent)]
        }
        guard top.contains(where: isFolder) else { return [] }
        return [Candidate(url: root, kind: .folder, name: name)]
    }

    // MARK: Add

    /// Adds `source` to the library in `data`. `progress` is told each stage (on any thread). A cancel leaves nothing behind.
    /// What the catalog says about a downloaded mod: its ID and version are kept in info.json, and an add finds the mod already in the library by that ID.
    public struct CatalogRef: Sendable, Equatable {
        public var id: String
        public var version: String
        public init(id: String, version: String) {
            self.id = id.lowercased()
            self.version = version
        }
    }

    public static func add(_ source: URL, to data: URL, catalog: CatalogRef? = nil, cancel: Shell.CancelFlag = Shell.CancelFlag(),
                           progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws(ModAddFailure) -> Outcome {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw .missing(source.path) }
        let library = ModLibrary.folder(in: data)
        let staging = library.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw .write(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: staging) }
        progress(.checking)
        var prepared: [(candidate: Candidate, staged: URL)] = []
        do {
            if isFolder.boolValue {
                let found = find(in: source, name: source.lastPathComponent)
                guard !found.isEmpty else { throw ModAddFailure.notAMod(.nothingInside) }
                try requireSpace(for: found.map { sizeOf($0.url) }.reduce(0, +), in: staging, cloneFrom: source)
                progress(.copying)
                for (index, item) in found.enumerated() {
                    let target = staging.appending(path: "copy-\(index)")
                    try copy(item.url, to: target, cancel: cancel)
                    prepared.append((item, target))
                }
            } else if isIro(source) {
                try requireSpace(for: sizeOf(source), in: staging, cloneFrom: source)
                progress(.copying)
                let target = staging.appending(path: "copy-0")
                try copy(source, to: target, cancel: cancel)
                prepared.append((Candidate(url: source, kind: .iro, name: source.deletingPathExtension().lastPathComponent), target))
            } else if AnyArchive.isArchive(source) {
                try requireSpace(for: sizeOf(source) * 3, in: staging, cloneFrom: nil)
                progress(.unpacking)
                let unpacked = staging.appending(path: "unpacked", directoryHint: .isDirectory)
                do {
                    // A zip goes through ArchiveKit's Zip (ditto): a zip made on a Mac holds AppleDouble ("._") entries, and tar fails on a
                    // damaged one. Everything else (7z, rar...) is read by tar.
                    if Zip.isZip(source) {
                        try await Zip.unpack(source, into: unpacked, maxEntries: 500_000, cancel: cancel)
                    } else {
                        try await AnyArchive.unpack(source, into: unpacked, cancel: cancel)
                    }
                } catch let error as ArchiveError {
                    if case .unsafeEntry(let name) = error { throw ModAddFailure.unsafe(name) }
                    throw ModAddFailure.archive(error.message(language: "en"))
                } catch is CancellationError {
                    throw ModAddFailure.canceled
                } catch {
                    throw ModAddFailure.archive(error.localizedDescription)
                }
                if cancel.isCancelled { throw ModAddFailure.canceled }
                let found = find(in: unpacked, name: source.deletingPathExtension().lastPathComponent)
                guard !found.isEmpty else { throw ModAddFailure.notAMod(.nothingInside) }
                for (index, item) in found.enumerated() {
                    let target = staging.appending(path: "copy-\(index)")
                    try fm.moveItem(at: item.url, to: target)
                    prepared.append((item, target))
                }
            } else {
                throw ModAddFailure.notAMod(.unknownFile)
            }
            if cancel.isCancelled { throw ModAddFailure.canceled }
        } catch let failure as ModAddFailure {
            throw failure
        } catch is CancellationError {
            throw .canceled
        } catch {
            throw .write(error.localizedDescription)
        }
        progress(.reading)
        var outcome = Outcome()
        let existing = ModLibrary.load(in: data).map(\.record)
        for item in prepared {
            if cancel.isCancelled { throw .canceled }
            do {
                outcome.added.append(try install(item.candidate, staged: item.staged, sourceName: source.lastPathComponent, in: data, staging: staging,
                                                 existing: existing, catalog: catalog, progress: progress))
            } catch let failure as ModAddFailure {
                if case .canceled = failure { throw failure }
                outcome.skipped.append((item.candidate.name, failure))
            } catch {
                outcome.skipped.append((item.candidate.name, .write(error.localizedDescription)))
            }
        }
        if outcome.added.isEmpty, let first = outcome.skipped.first { throw first.failure }
        return outcome
    }

    // MARK: One mod

    private static func install(_ candidate: Candidate, staged: URL, sourceName: String, in data: URL, staging: URL, existing: [ModRecord], catalog: CatalogRef?,
                                progress: @Sendable (Stage) -> Void) throws -> Added {
        let fm = FileManager.default
        let isIro = candidate.kind == .iro
        let content: ModContent.Place = isIro ? .iro(staged) : .folder(staged)
        if isIro {
            do { _ = try IroArchive(url: staged) } catch {
                throw ModAddFailure.notAMod(.unreadableIro(describe(error)))
            }
        } else {
            try removeLinks(in: staged)
        }
        let reader = ModContent(content)
        let info = reader.modInfo()
        let guid = info?.guid
        let name = info?.name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyValue ?? candidate.name
        // Adding a mod again updates it. From the catalog: by the catalog ID kept at the earlier download (the mod.xml's ID can differ from it),
        // else by the mod's GUID. Without a GUID, only by the name of the file it came from, never by its name or anything else.
        let old: ModRecord?
        if let catalog, let found = existing.first(where: { $0.catalogID?.lowercased() == catalog.id }) {
            old = found
        } else if let guid {
            old = existing.first { $0.id == guid }
        } else {
            old = existing.first { !$0.guidBased && $0.originalName == sourceName + "/" + candidate.name }
        }
        let id = old?.id ?? guid ?? UUID().uuidString.lowercased()
        var record = ModRecord(id: id, name: name, author: info?.author ?? "", version: info?.version ?? "", catalogID: catalog?.id ?? info?.id.nonEmptyValue ?? old?.catalogID,
                               added: old?.added ?? Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), originalName: sourceName + "/" + candidate.name,
                               content: isIro ? ModRecord.iroName : ModRecord.folderName, hasModXML: info != nil, guidBased: guid != nil && id == guid)
        record.catalogVersion = catalog?.version
        let made = staging.appending(path: "mod-\(id)", directoryHint: .isDirectory)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        try fm.moveItem(at: staged, to: made.appending(path: record.content))
        try ModLibrary.record(in: made).save(record)
        let placed = made.appending(path: record.content)
        if let info { ModPreview.writePreview(info: info, content: ModContent(isIro ? .iro(placed) : .folder(placed)), to: made.appending(path: "preview.png")) }
        progress(.finishing)
        let destination = ModLibrary.folder(in: data).appending(path: id, directoryHint: .isDirectory)
        if fm.fileExists(atPath: destination.path) {
            let aside = staging.appending(path: "old-\(id)", directoryHint: .isDirectory)
            try fm.moveItem(at: destination, to: aside)
            do { try fm.moveItem(at: made, to: destination) } catch {
                try? fm.moveItem(at: aside, to: destination)
                throw ModAddFailure.write(error.localizedDescription)
            }
        } else {
            do { try fm.moveItem(at: made, to: destination) } catch { throw ModAddFailure.write(error.localizedDescription) }
        }
        return Added(record: record, updated: old != nil)
    }

    static func describe(_ error: IroError) -> String {
        switch error {
        case .notAnIro: "not an .iro"
        case .unsupportedVersion(let v): "version \(String(v, radix: 16)) isn't supported"
        case .unsupported(let name): "\(name) is protected, and the game can't read it"
        case .damaged(let why): "damaged (\(why))"
        case .unreadable: "unreadable"
        case .tooLarge: "too large"
        case .missing(let name): "\(name) is missing"
        }
    }

    // MARK: Files

    static func isIro(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)).map { Array($0) == Array("IROS".utf8) } ?? false
    }

    static func sizeOf(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder) else { return 0 }
        if !isFolder.boolValue { return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0) }
        var total: Int64 = 0
        let walker = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let item = walker?.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    /// Room for `bytes` plus a margin on the data volume. A clone from the same volume costs almost nothing.
    static func requireSpace(for bytes: Int64, in staging: URL, cloneFrom: URL?) throws {
        let margin: Int64 = 200 << 20
        let cheap = cloneFrom.map { FileClone.sameVolume($0, staging) } ?? false
        let needed = (cheap ? 0 : bytes) + margin
        guard let available = (try? staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage else { return }
        if available < needed { throw ModAddFailure.notEnoughSpace(needed: needed, available: available) }
    }

    /// A clone where the disk can (no space used), else a copy that can be canceled. The source is only read.
    static func copy(_ source: URL, to target: URL, cancel: Shell.CancelFlag) throws {
        do {
            try FileClone.clone(source, to: target, fallback: .none)
        } catch FileClone.Failure.cannotClone {
            do { try FileClone.copy(source, to: target, stop: { cancel.isCancelled }) } catch is CancellationError { throw ModAddFailure.canceled }
        }
    }

    /// Symbolic links inside a mod folder are removed: nothing in a mod may point outside it.
    static func removeLinks(in folder: URL) throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            try fm.removeItem(at: url)
        }
    }
}

extension String {
    var nonEmptyValue: String? { isEmpty ? nil : self }
}

/// A mod's picture: decoded off the main thread, never bigger than a limit, and a small copy kept beside info.json.
public enum ModPreview {
    /// The biggest picture file we read, the most pixels we decode and the size of the cached copy.
    public static let fileLimit = 16 << 20
    public static let pixelLimit = 120_000_000
    public static let cachedSize = 640

    /// The picture, shrunk to `maxPixel` on its longer side; nil when it isn't a picture we can read safely.
    public static func image(_ data: Data, maxPixel: Int) -> CGImage? {
        guard data.count <= fileLimit, let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width * height <= pixelLimit else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCache: false]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A file of the mod as a picture.
    public static func image(named name: String, in content: ModContent, maxPixel: Int) -> CGImage? {
        content.read(name, limit: fileLimit).flatMap { image($0, maxPixel: maxPixel) }
    }

    static func writePreview(info: ModInfo, content: ModContent, to url: URL) {
        guard !info.previewFile.isEmpty, let picture = image(named: info.previewFile, in: content, maxPixel: cachedSize),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, picture, nil)
        CGImageDestinationFinalize(destination)
    }
}
