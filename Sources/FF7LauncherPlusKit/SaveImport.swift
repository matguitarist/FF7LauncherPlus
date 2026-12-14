import ArchiveKit
import Foundation
import ProcessKit

/// Why a source gave no saves.
public enum SaveImportFailure: Error, Equatable, Sendable {
    case missing(String)
    case tooLarge(String)
    case unsafe(String)
    case archive(String)
    case write(String)
    case verify(String)
    case canceled
}

/// A save file found in a file, a folder or an archive. It holds the bytes: the staging folder an archive was unpacked in is
/// already gone, and the original is never touched.
public struct FoundSave: Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// The file's name.
    public var name: String
    /// Where it was, for a person: the path inside a folder or an archive.
    public var origin: String
    /// 0 to 9 from `saveNN.ff7`; nil for another name.
    public var number: Int?
    public var file: SaveFile
    public var data: Data
}

/// Bringing PC saves into a profile (S-022). Sources are only ever read. Files are gathered from any mix of files, folders
/// and archives; planned (which game number each goes into); then applied: the profile's save folder is copied whole in a
/// staging folder beside it, the imported files go in, they are read back, and the folders are swapped all or nothing.
/// Savestates and `game/data` are never touched.
public enum SaveImport {
    public static let maxFound = 100
    public static let maxArchiveBytes: Int64 = 200 << 20
    public static let maxDepth = 4
    public static let numbers = 0...9

    public struct Gathered: Sendable {
        public var found: [FoundSave] = []
        /// Sources that couldn't be read: their name and why.
        public var skipped: [(name: String, failure: SaveImportFailure)] = []
        /// Files named .ff7 that aren't save files (wrong size or header).
        public var ignored = 0
        /// More than `maxFound` were there; the rest were left out.
        public var truncated = false
    }

    /// `save00.ff7` to `save09.ff7`, in any case: its number.
    public static func number(of name: String) -> Int? {
        let lower = name.lowercased()
        guard lower.count == 10, lower.hasPrefix("save0"), lower.hasSuffix(".ff7"), let digit = lower.dropFirst(5).first?.wholeNumberValue,
              lower.dropFirst(5).first?.isASCII == true else { return nil }
        return digit
    }

    public static func fileName(_ number: Int) -> String { "save0\(number).ff7" }

    // MARK: Gather

    private struct Collector {
        var out = Gathered()
        var seen: Set<String> = []

        var full: Bool { out.found.count >= SaveImport.maxFound }

        mutating func add(file url: URL, origin: String, cancel: Shell.CancelFlag) {
            let name = url.lastPathComponent
            if name.hasPrefix("._") { return }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            guard values?.fileSize == SaveFile.fileSize else {
                if url.pathExtension.lowercased() == "ff7" { out.ignored += 1 }
                return
            }
            guard let data = try? Data(contentsOf: url), let file = SaveFile.parse(data) else {
                if url.pathExtension.lowercased() == "ff7" { out.ignored += 1 }
                return
            }
            if full { out.truncated = true; return }
            let key = url.standardizedFileURL.path
            guard !seen.contains(key) else { return }
            seen.insert(key)
            out.found.append(FoundSave(name: name, origin: origin, number: SaveImport.number(of: name), file: file, data: data))
        }

        /// Files in a folder and its subfolders down to `maxDepth`; links are never followed.
        mutating func walk(_ folder: URL, label: String, depth: Int, cancel: Shell.CancelFlag) {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for name in names where !cancel.isCancelled {
                if name.hasPrefix(".") || name == "__MACOSX" { continue }
                let url = folder.appending(path: name)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true else { continue }
                if values.isRegularFile == true {
                    add(file: url, origin: label + "/" + name, cancel: cancel)
                } else if values.isDirectory == true, depth < SaveImport.maxDepth {
                    walk(url, label: label + "/" + name, depth: depth + 1, cancel: cancel)
                }
            }
        }
    }

    /// Reads every source (a file, a folder, a .zip, .7z or .rar) and returns the save files in them. Archives are unpacked in
    /// a temporary folder that is always deleted. They are untrusted: only regular files count, links are skipped, and one over
    /// 200 MB is refused.
    public static func gather(_ sources: [URL], cancel: Shell.CancelFlag = Shell.CancelFlag()) async throws(SaveImportFailure) -> Gathered {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "SaveImport-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        var collector = Collector()
        for (index, source) in sources.enumerated() {
            if cancel.isCancelled { throw .canceled }
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isFolder) else {
                collector.out.skipped.append((source.lastPathComponent, .missing(source.path)))
                continue
            }
            if isFolder.boolValue {
                collector.walk(source, label: source.lastPathComponent, depth: 0, cancel: cancel)
            } else if AnyArchive.isArchive(source) {
                let size = Int64((try? fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0)
                if size > maxArchiveBytes {
                    collector.out.skipped.append((source.lastPathComponent, .tooLarge(source.lastPathComponent)))
                    continue
                }
                let unpacked = staging.appending(path: "unpacked-\(index)", directoryHint: .isDirectory)
                do {
                    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                    // As ModAdder does: zips through ArchiveKit's Zip (tar fails on the AppleDouble entries of a zip made on a Mac),
                    // the rest through tar.
                    if Zip.isZip(source) {
                        try await Zip.unpack(source, into: unpacked, maxBytes: 1 << 30, maxEntries: 100_000, cancel: cancel)
                    } else {
                        try await AnyArchive.unpack(source, into: unpacked, cancel: cancel)
                    }
                } catch let error as ArchiveError {
                    if case .unsafeEntry(let name) = error {
                        collector.out.skipped.append((source.lastPathComponent, .unsafe(name)))
                    } else {
                        collector.out.skipped.append((source.lastPathComponent, .archive(error.message(language: "en"))))
                    }
                    continue
                } catch is CancellationError {
                    throw .canceled
                } catch {
                    collector.out.skipped.append((source.lastPathComponent, .archive(error.localizedDescription)))
                    continue
                }
                collector.walk(unpacked, label: source.lastPathComponent, depth: 0, cancel: cancel)
            } else {
                collector.add(file: source, origin: source.lastPathComponent, cancel: cancel)
            }
        }
        if cancel.isCancelled { throw .canceled }
        var result = collector.out
        // Numbered files first, in order; the others after, in the order found.
        result.found = result.found.enumerated().sorted { a, b in
            switch (a.element.number, b.element.number) {
            case let (x?, y?): x != y ? x < y : a.offset < b.offset
            case (.some, nil): true
            case (nil, .some): false
            default: a.offset < b.offset
            }
        }.map(\.element)
        return result
    }

    // MARK: Plan

    /// What a profile has now at one game number.
    public struct Current: Equatable, Sendable {
        public var saves: Int
        /// False when the file there isn't a save file.
        public var readable: Bool
        public init(saves: Int, readable: Bool) {
            self.saves = saves
            self.readable = readable
        }
        /// A number counts as taken when its file has saves, or isn't a save file.
        public var isTaken: Bool { saves > 0 || !readable }
    }

    /// The profile's own save files by game number (0 to 9), read where they are; nothing is followed or changed.
    public static func current(home: URL) -> [Int: Current] {
        let folder = ProfileSaves.saveFolder(home: home)
        var result: [Int: Current] = [:]
        for name in ProfileSaves.entries(folder) {
            guard let number = number(of: name) else { continue }
            let url = folder.appending(path: name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]), values.isRegularFile == true, values.isSymbolicLink != true else {
                result[number] = Current(saves: 0, readable: false)
                continue
            }
            if let data = try? Data(contentsOf: url), let file = SaveFile.parse(data) {
                result[number] = Current(saves: file.saves, readable: true)
            } else {
                result[number] = Current(saves: 0, readable: false)
            }
        }
        return result
    }

    public struct Plan: Equatable, Sendable {
        public struct Row: Identifiable, Equatable, Sendable {
            public var found: FoundSave
            public var include: Bool
            /// 0 to 9.
            public var into: Int?
            public var id: UUID { found.id }
            /// A file with no usable save is off and can't be turned on.
            public var isUsable: Bool { found.file.isUsable }
        }

        public var rows: [Row]
        public var current: [Int: Current]

        /// The defaults: a file goes into its own number when that is free, else into the first free one, else it is off.
        /// Numbered files claim their own numbers first. Two rows never go into the same number.
        public init(found: [FoundSave], current: [Int: Current]) {
            self.current = current
            var claimed = Set<Int>()
            func taken(_ n: Int) -> Bool { current[n]?.isTaken == true || claimed.contains(n) }
            var into: [UUID: Int] = [:]
            for item in found where item.file.isUsable {
                if let n = item.number, !taken(n) { into[item.id] = n; claimed.insert(n) }
            }
            for item in found where item.file.isUsable && into[item.id] == nil {
                if let n = SaveImport.numbers.first(where: { !taken($0) }) { into[item.id] = n; claimed.insert(n) }
            }
            rows = found.map { Row(found: $0, include: into[$0.id] != nil, into: into[$0.id]) }
        }

        func claimed(except id: UUID) -> Set<Int> {
            Set(rows.filter { $0.include && $0.id != id }.compactMap(\.into))
        }

        /// What choosing `number` for a row replaces, if anything.
        public func replaces(_ number: Int) -> Current? {
            guard let now = current[number], now.isTaken else { return nil }
            return now
        }

        /// Whether the row can go into `number`: another row that is on doesn't have it.
        public func canChoose(_ number: Int, for id: UUID) -> Bool { !claimed(except: id).contains(number) }

        /// Chooses where a row goes. Turns the row on. False when another row has that number, or the file has nothing usable.
        @discardableResult
        public mutating func choose(_ number: Int, for id: UUID) -> Bool {
            guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].isUsable, SaveImport.numbers.contains(number),
                  canChoose(number, for: id) else { return false }
            rows[index].into = number
            rows[index].include = true
            return true
        }

        /// Turns a row on or off. On needs a number nobody else has: the row's own, else the first free one, else the first not
        /// held by another row. False when it can't be turned on.
        @discardableResult
        public mutating func set(_ on: Bool, for id: UUID) -> Bool {
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            guard on else { rows[index].include = false; return true }
            guard rows[index].isUsable else { return false }
            let others = claimed(except: id)
            if let n = rows[index].into, !others.contains(n) { rows[index].include = true; return true }
            let pick = SaveImport.numbers.first { !others.contains($0) && current[$0]?.isTaken != true } ?? SaveImport.numbers.first { !others.contains($0) }
            guard let pick else { return false }
            rows[index].into = pick
            rows[index].include = true
            return true
        }

        public var chosen: [(number: Int, found: FoundSave)] {
            rows.compactMap { row in row.include ? row.into.map { ($0, row.found) } : nil }.sorted { $0.number < $1.number }
        }
        public var canImport: Bool { !chosen.isEmpty }
        public var fileCount: Int { chosen.count }
        public var saveCount: Int { chosen.map(\.found.file.saves).reduce(0, +) }
        /// Saves in the files that would be replaced.
        public var replacedSaves: Int { chosen.map { current[$0.number]?.isTaken == true ? current[$0.number]!.saves : 0 }.reduce(0, +) }
        public var replacesAnything: Bool { chosen.contains { current[$0.number]?.isTaken == true } }
    }

    // MARK: Apply

    public struct Applied: Equatable, Sendable {
        public var files: Int
        public var saves: Int
    }

    /// Puts the files in the profile's save folder as `saveNN.ff7`. The folder is copied whole in a staging folder beside it
    /// (other files stay), the new files are written and read back, then the folders are swapped all or nothing. On any failure
    /// the profile's saves are as they were.
    public static func apply(_ items: [(number: Int, data: Data)], home: URL) throws(SaveImportFailure) -> Applied {
        let fm = FileManager.default
        guard !items.isEmpty else { return Applied(files: 0, saves: 0) }
        var seen = Set<Int>()
        for item in items {
            guard numbers.contains(item.number), seen.insert(item.number).inserted, SaveFile.parse(item.data) != nil else {
                throw .verify(fileName(item.number))
            }
        }
        let target = ProfileSaves.saveFolder(home: home)
        let game = target.deletingLastPathComponent()
        // A profile never played has no folder yet. Only game/save is made here; EngineLaunch.prepare adds the rest later.
        var made: [URL] = []
        func undo() { for url in made.reversed() { if ProfileSaves.entries(url).isEmpty { try? fm.removeItem(at: url) } } }
        do {
            for folder in [home, game] where (try? fm.attributesOfItem(atPath: folder.path)) == nil {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                made.append(folder)
            }
            if let type = try? fm.attributesOfItem(atPath: game.path)[.type] as? FileAttributeType, type == .typeSymbolicLink { throw SaveImportFailure.write("game") }
            var targetExists = false
            if let type = try? fm.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType {
                guard type == .typeDirectory else { throw SaveImportFailure.write("save") }
                targetExists = true
            }
            let staged = game.appending(path: ".save.importing-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                if targetExists { try fm.copyItem(at: target, to: staged) } else { try fm.createDirectory(at: staged, withIntermediateDirectories: false) }
                let names = (try? fm.contentsOfDirectory(atPath: staged.path)) ?? []
                for item in items {
                    for name in names where number(of: name) == item.number { try fm.removeItem(at: staged.appending(path: name)) }
                    try item.data.write(to: staged.appending(path: fileName(item.number)))
                }
                for item in items {
                    let again = try Data(contentsOf: staged.appending(path: fileName(item.number)))
                    guard again == item.data, SaveFile.parse(again) != nil else { throw SaveImportFailure.verify(fileName(item.number)) }
                }
                try ProfileSaves.swap([(staged, target)])
            } catch {
                try? fm.removeItem(at: staged)
                throw error
            }
        } catch let failure as SaveImportFailure {
            undo()
            throw failure
        } catch {
            undo()
            throw .write(error.localizedDescription)
        }
        return Applied(files: items.count, saves: items.compactMap { SaveFile.parse($0.data)?.saves }.reduce(0, +))
    }
}
