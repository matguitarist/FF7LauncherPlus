import Darwin
import FileKit
import Foundation

/// Moves the data folder to another place without ever losing a file (S-024).
///
/// FileKit's `FolderMove` was read first: it copies links as links, can be stopped, and checks sizes and link targets, but
/// it deletes the old folder before the caller can switch its setting, it keeps the source's name, it checks no content,
/// and it counts no empty folders. So the order here is ours, on FileKit's `FileClone.copy` (links stay links, clones where
/// the disk can, a stop flag within big files):
/// refuse a folder that can't be used or where the data already is, check the room, copy into a hidden staging folder beside
/// the destination, check every entry (path, kind, size, link target) and the bytes of each file that isn't a clone, rename the
/// staging folder into place, switch the setting, and only then delete the old folder with `SafeRemove`. Any failure before
/// the switch leaves the old folder in use and whole, and removes the staging folder and anything put in place.
public enum DataMove {
    public static let stagingPrefix = ".\(DataLocation.folderName)-moving-"

    /// Why a folder can't hold the data.
    public enum Unusable: Equatable, Sendable {
        case notAFolder
        /// The data folder itself, or a folder inside it.
        case insideData
        /// The player's copy of FF7, or a folder inside it.
        case insideGame
        case readOnly
        case iCloud
        /// The data is already in a `FF7LauncherPlus` folder there.
        case sameAsNow
    }

    public enum Failure: Error, Equatable, Sendable {
        case unusable(Unusable)
        /// A `FF7LauncherPlus` folder is already in the chosen one: nothing is merged into it or written over it.
        case destinationExists(String)
        case notEnoughSpace(needed: Int64, available: Int64)
        /// A copy or a rename failed; the old folder is in use and whole.
        case copyFailed(String)
        /// A copied entry doesn't match the original (its path in the folder); the old folder is in use and whole.
        case verifyFailed(String)
        /// Something was written in the old folder during the copy, so the copy may be out of date; the old folder is in use.
        case changed(String)
        /// The setting couldn't be switched; the old folder is in use and whole.
        case switchFailed(String)
    }

    public struct Moved: Equatable, Sendable {
        public var destination: URL
        /// The folder the data came from: deleted already, or (with `deleteOld` false) for the caller to delete with
        /// `deleteOld(_:)` once it has reloaded from `destination`.
        public var old: URL
        /// The data is safe at `destination` but the old folder couldn't be deleted completely.
        public var oldFolderLeft: Bool
    }

    /// Deletes the old data folder with `SafeRemove` (links inside it are removed as links). True when it is all gone.
    @discardableResult
    public static func deleteOld(_ folder: URL) -> Bool {
        do { try SafeRemove.tree(folder) } catch { return !FileManager.default.fileExists(atPath: folder.path) }
        return true
    }

    /// One entry of a folder, never followed through a link.
    public struct Entry: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case file, folder, link }
        public var path: String
        public var kind: Kind
        /// Bytes of a file; 0 otherwise.
        public var size: Int64
        /// Where a link points, as written.
        public var target: String?
    }

    public static func destination(in parent: URL) -> URL {
        parent.appending(path: DataLocation.folderName, directoryHint: .isDirectory)
    }

    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isInside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    /// The reason `parent` can't be chosen, nil when it can. `game` is the player's copy of FF7 (only read, never a place
    /// for our data); `iCloudRoots` are folders synced by iCloud.
    public static func check(parent: URL, data: URL, game: URL?,
                             iCloudRoots: [URL] = [URL.homeDirectory.appending(path: "Library/Mobile Documents")]) -> Unusable? {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isFolder), isFolder.boolValue else { return .notAFolder }
        let chosen = realPath(parent), current = realPath(data)
        if isInside(chosen, current) { return .insideData }
        if let game, isInside(chosen, realPath(game)) { return .insideGame }
        if realPath(destination(in: parent)) == current || chosen + "/" + DataLocation.folderName == current { return .sameAsNow }
        if iCloudRoots.contains(where: { isInside(chosen, realPath($0)) }) || isUbiquitous(parent) { return .iCloud }
        let readOnlyVolume = (try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        if readOnlyVolume || !fm.isWritableFile(atPath: parent.path) { return .readOnly }
        return nil
    }

    /// True for a folder in iCloud Drive, or in Desktop or Documents while those are synced.
    static func isUbiquitous(_ url: URL) -> Bool {
        var folder: URL? = url.standardizedFileURL
        while let current = folder, current.path != "/" {
            if (try? current.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true { return true }
            folder = current.deletingLastPathComponent()
        }
        return false
    }

    /// Every entry under `folder` (folders, files, links), sorted by path. Links are listed, never followed.
    public static func entries(in folder: URL, stop: () -> Bool = { false }) throws -> [Entry] {
        let base = URL(fileURLWithPath: realPath(folder), isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        var failure: Error?
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { url, error in failure = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var result: [Entry] = []
        var count = 0
        for case let url as URL in walker {
            count += 1
            if count % 256 == 0, stop() { throw CancellationError() }
            // Not standardized: that would turn /private/var into /var and lose the prefix.
            let path = url.path
            let relative = path.hasPrefix(base.path + "/") ? String(path.dropFirst(base.path.count + 1)) : url.lastPathComponent
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                result.append(Entry(path: relative, kind: .link, size: 0, target: target))
            } else if values.isDirectory == true {
                result.append(Entry(path: relative, kind: .folder, size: 0, target: nil))
            } else if values.isRegularFile == true {
                result.append(Entry(path: relative, kind: .file, size: Int64(values.fileSize ?? 0), target: nil))
            }
        }
        if let failure { throw failure }
        return result.sorted { $0.path < $1.path }
    }

    /// Bytes a copy needs: the files, with links counted as nothing.
    public static func size(of entries: [Entry]) -> Int64 { entries.reduce(0) { $0 + $1.size } }

    /// Free bytes on the volume of `url` (the nearest folder that exists), for important use, else the plain figure.
    public static func freeSpace(at url: URL) -> Int64? {
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder = folder.deletingLastPathComponent() }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }

    /// True when a copy to `parent` is made of clones: the same volume, and the volume can clone. Then no bytes are copied and
    /// no space is used, so the content isn't read again.
    public static func clones(from data: URL, to parent: URL) -> Bool {
        guard FileClone.sameVolume(data, parent) else { return false }
        return (try? parent.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning == true
    }

    /// What a move to `parent` would do: where, how many bytes, and whether the room is there. Throws what would refuse it.
    public struct Plan: Equatable, Sendable {
        public var destination: URL
        public var needed: Int64
        public var available: Int64?
        public var clones: Bool
    }

    public static func plan(data: URL, into parent: URL, game: URL?, iCloudRoots: [URL] = [URL.homeDirectory.appending(path: "Library/Mobile Documents")],
                            stop: () -> Bool = { false }, freeSpace: (URL) -> Int64? = DataMove.freeSpace(at:), forceCopy: Bool = false) throws -> Plan {
        if let reason = check(parent: parent, data: data, game: game, iCloudRoots: iCloudRoots) { throw Failure.unusable(reason) }
        let destination = destination(in: parent)
        if FileManager.default.fileExists(atPath: destination.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            throw Failure.destinationExists(destination.path)
        }
        let needed = size(of: try entries(in: data, stop: stop))
        let clones = !forceCopy && clones(from: data, to: parent)
        let available = freeSpace(parent)
        if !clones, let available, available < needed { throw Failure.notEnoughSpace(needed: needed, available: available) }
        return Plan(destination: destination, needed: needed, available: available, clones: clones)
    }

    /// Moves `data` into `parent`/FF7LauncherPlus. `stop` is asked on this thread, within big files too; a stop before the
    /// switch throws `CancellationError` with the old folder whole and nothing left. `staging` is told the hidden folder before it
    /// is made and `nil` once it is gone. `switchTo` saves the new place (and reloads); if it throws, the new folder is removed.
    /// Slow: call it off the main thread.
    public static func move(data: URL, into parent: URL, game: URL? = nil, stop: () -> Bool = { false },
                            progress: (@Sendable (Int64, Int64) -> Void)? = nil,
                            staging noteStaging: (URL?) -> Void = { _ in },
                            iCloudRoots: [URL] = [URL.homeDirectory.appending(path: "Library/Mobile Documents")],
                            freeSpace: (URL) -> Int64? = DataMove.freeSpace(at:), forceCopy: Bool = false, deleteOld: Bool = true,
                            switchTo: (URL) throws -> Void) throws -> Moved {
        let fm = FileManager.default
        let plan = try plan(data: data, into: parent, game: game, iCloudRoots: iCloudRoots, stop: stop, freeSpace: freeSpace, forceCopy: forceCopy)
        if stop() { throw CancellationError() }
        let source = URL(fileURLWithPath: realPath(data), isDirectory: true)
        let staging = parent.appending(path: stagingPrefix + UUID().uuidString, directoryHint: .isDirectory)
        noteStaging(staging)
        func discardStaging() {
            try? SafeRemove.tree(staging)
            noteStaging(nil)
        }
        progress?(0, plan.needed)
        do {
            let before = try stamps(in: source)
            var done: Int64 = 0
            try FileClone.copy(source, to: staging, stop: stop) { size in
                done += size
                progress?(done, plan.needed)
            }
            try verify(source: source, copy: staging, deep: !plan.clones, stop: stop)
            if stop() { throw CancellationError() }
            // The last look before the switch: a save written since the copy started would be lost with the old folder.
            let after = try stamps(in: source)
            if before != after {
                throw Failure.changed(Set(before.keys).union(after.keys).sorted().first { before[$0] != after[$0] } ?? "?")
            }
            try fm.moveItem(at: staging, to: plan.destination)
        } catch let error as Failure {
            discardStaging()
            throw error
        } catch is CancellationError {
            discardStaging()
            throw CancellationError()
        } catch let error as POSIXError where error.code == .ENOSPC {
            discardStaging()
            throw Failure.notEnoughSpace(needed: plan.needed, available: freeSpace(parent) ?? 0)
        } catch {
            discardStaging()
            throw Failure.copyFailed(error.localizedDescription)
        }
        noteStaging(nil)
        // The checked copy is in place. Until the setting is switched, the old folder is the one in use.
        do {
            try switchTo(plan.destination)
        } catch {
            try? SafeRemove.tree(plan.destination)
            throw Failure.switchFailed(error.localizedDescription)
        }
        progress?(plan.needed, plan.needed)
        guard deleteOld else { return Moved(destination: plan.destination, old: source, oldFolderLeft: false) }
        return Moved(destination: plan.destination, old: source, oldFolderLeft: !Self.deleteOld(source))
    }

    /// When each file was last written, by path. The Finder's own `.DS_Store` doesn't count.
    static func stamps(in folder: URL) throws -> [String: Date] {
        let base = URL(fileURLWithPath: realPath(folder), isDirectory: true)
        var result: [String: Date] = [:]
        for entry in try entries(in: folder) where entry.kind == .file && !entry.path.hasSuffix(".DS_Store") {
            result[entry.path] = try base.appending(path: entry.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return result
    }

    /// Every entry of the copy is the original's: path, kind, size and link target; and for a copy that is not made of
    /// clones, the bytes of every file.
    static func verify(source: URL, copy: URL, deep: Bool, stop: () -> Bool) throws {
        let original = try entries(in: source, stop: stop)
        let made = try entries(in: copy, stop: stop)
        if original != made {
            let a = Dictionary(original.map { ($0.path, $0) }) { first, _ in first }
            let b = Dictionary(made.map { ($0.path, $0) }) { first, _ in first }
            let bad = (Set(a.keys).union(b.keys)).sorted().first { a[$0] != b[$0] } ?? "?"
            throw Failure.verifyFailed(bad)
        }
        guard deep else { return }
        for entry in original where entry.kind == .file {
            if stop() { throw CancellationError() }
            if !(try sameBytes(source.appending(path: entry.path), copy.appending(path: entry.path), stop: stop)) {
                throw Failure.verifyFailed(entry.path)
            }
        }
    }

    static func sameBytes(_ a: URL, _ b: URL, stop: () -> Bool) throws -> Bool {
        let left = try FileHandle(forReadingFrom: a), right = try FileHandle(forReadingFrom: b)
        defer { try? left.close(); try? right.close() }
        let chunk = 1 << 20
        while true {
            if stop() { throw CancellationError() }
            let x = try left.read(upToCount: chunk) ?? Data()
            let y = try right.read(upToCount: chunk) ?? Data()
            if x != y { return false }
            if x.isEmpty { return true }
        }
    }
}
