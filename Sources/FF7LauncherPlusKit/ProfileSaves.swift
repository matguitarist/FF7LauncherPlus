import ArchiveKit
import Foundation
import LauncherKit

/// A profile's saves, backed up and put back, and copying and trashing a whole profile. The saves are `game/save` and
/// `savestates` in the profile's folder. `game/data` is a link into your copy of FF7: nothing here ever opens, copies,
/// removes or follows it.
public enum ProfileSaves {
    /// How many backups are kept.
    public static let keep = 20

    /// A backup is a zip with `save/` and `savestates/` at its root.
    public static let archiveLayout = SaveLayout(
        folder: "", files: .wholeFolder,
        isBackup: { names in names.contains("save") || names.contains("savestates") })

    /// For copying a profile: everything but what belongs to one run or to the old profile's own history.
    public static let copyLayout = SaveLayout(
        folder: "save", notCopied: ["running.json", "Backups", "ff7.log", "ff7.prev.log"])

    public static func saveFolder(home: URL) -> URL { home.appending(path: "game/save", directoryHint: .isDirectory) }
    public static func savestates(home: URL) -> URL { home.appending(path: "savestates", directoryHint: .isDirectory) }
    /// Where this profile's backups are: inside its folder, so they go to the Trash with it.
    public static func backups(home: URL) -> URL { home.appending(path: "Backups", directoryHint: .isDirectory) }

    static func entries(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// True when there is a save or a savestate.
    public static func hasSaves(home: URL) -> Bool {
        !entries(saveFolder(home: home)).isEmpty || !entries(savestates(home: home)).isEmpty
    }

    /// True when a save or savestate was written after the newest backup (or there is none and there are saves).
    public static func changedSinceLastBackup(home: URL) -> Bool {
        guard hasSaves(home: home) else { return false }
        guard let newest = SaveBackup(archiveLayout).list(in: backups(home: home)).first?.date else { return true }
        let fm = FileManager.default
        for folder in [saveFolder(home: home), savestates(home: home)] {
            let items = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                      options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
            for item in items {
                if let modified = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified > newest { return true }
            }
        }
        return false
    }

    /// Zips the saves and savestates into `Backups/`, then keeps the newest `keep`. Throws `.noSaves` when there are none.
    @discardableResult
    public static func backUp(home: URL, profileName: String, label: String? = nil, date: Date = .now,
                              keep: Int = ProfileSaves.keep) async throws(SaveBackup.Failure) -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appending(path: "ProfileSaves-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: stage) }
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            for (name, source) in [("save", saveFolder(home: home)), ("savestates", savestates(home: home))] where !entries(source).isEmpty {
                try fm.copyItem(at: source, to: stage.appending(path: name))
            }
        } catch {
            throw .failed("\(error)")
        }
        let zip = try await SaveBackup(archiveLayout).backup(saves: stage, into: backups(home: home), profileName: profileName,
                                                             label: label, date: date)
        _ = try? BackupFolder(root: backups(home: home), disposal: .delete).prune(keep: keep)
        return zip
    }

    /// Puts a backup's saves and savestates in place of the profile's. The zip is unpacked and checked first; the
    /// folders are swapped in together, and put back when one swap fails. The caller backs the current saves up first.
    public static func restore(_ zip: URL, home: URL) async throws(SaveBackup.Failure) {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appending(path: "ProfileRestore-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: stage) }
        let content = stage.appending(path: "content", directoryHint: .isDirectory)
        do { try fm.createDirectory(at: content, withIntermediateDirectories: true) } catch { throw .failed("\(error)") }
        try await SaveBackup(archiveLayout).restore(zip, into: content)
        let pairs = [("save", saveFolder(home: home)), ("savestates", savestates(home: home))].map { name, target -> (URL?, URL) in
            let new = content.appending(path: name, directoryHint: .isDirectory)
            return (fm.fileExists(atPath: new.path) ? new : nil, target)
        }
        do { try swap(pairs) } catch { throw .failed("\(error)") }
    }

    /// Each target becomes its new folder (an empty one when there is none), all or nothing.
    static func swap(_ pairs: [(new: URL?, target: URL)]) throws {
        let fm = FileManager.default
        let tag = UUID().uuidString
        var done: [(target: URL, aside: URL?)] = []
        do {
            for (new, target) in pairs {
                var aside: URL?
                if (try? fm.attributesOfItem(atPath: target.path)) != nil {
                    let moved = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).replaced-\(tag)")
                    try fm.moveItem(at: target, to: moved)
                    aside = moved
                }
                done.append((target, aside))
                if let new { try fm.moveItem(at: new, to: target) } else { try fm.createDirectory(at: target, withIntermediateDirectories: true) }
            }
        } catch {
            for (target, aside) in done.reversed() {
                try? fm.removeItem(at: target)
                if let aside { try? fm.moveItem(at: aside, to: target) }
            }
            throw error
        }
        for case (_, let aside?) in done { try? fm.removeItem(at: aside) }
    }
}

/// Making, copying and trashing profiles on disk.
public enum ProfileLibrary {
    /// A copy of `profile` with its folder: saves, savestates, settings and mods list. `game/data` is copied as the link it
    /// is, never as the files it points at. A profile that was never played has no folder to copy.
    public static func duplicate(_ profile: Profile, existing: [Profile], suffix: String, in data: URL) throws -> Profile {
        var copy = profile
        copy.id = UUID()
        copy.name = ProfileName.copy(of: profile.name, existing: existing.map(\.name), suffix: suffix)
        copy.lastPlayed = nil
        copy.playTime = 0
        let from = EngineLaunch.home(for: profile, in: data), to = EngineLaunch.home(for: copy, in: data)
        if FileManager.default.fileExists(atPath: from.path) {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProfileFiles(ProfileSaves.copyLayout).duplicate(from, to: to)
        }
        return copy
    }

    /// Moves the profile's whole folder to the Trash (a move, never a copy or a delete, so Put Back works). A link inside
    /// it moves with it and is never followed.
    public static func moveToTrash(_ profile: Profile, in data: URL,
                                   trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let home = EngineLaunch.home(for: profile, in: data)
        guard (try? FileManager.default.attributesOfItem(atPath: home.path)) != nil else { return }
        try trash(home)
    }
}

/// A game that ended while the launcher was closed.
public enum RunRecovery {
    /// Records in `<data>/Profiles/*/running.json` whose process is gone (or is another program now).
    public static func endedGames(in data: URL) -> [(home: URL, record: RunRecord)] {
        let fm = FileManager.default
        let profiles = data.appending(path: "Profiles", directoryHint: .isDirectory)
        var found: [(URL, RunRecord)] = []
        for name in (try? fm.contentsOfDirectory(atPath: profiles.path)) ?? [] {
            let home = profiles.appending(path: name, directoryHint: .isDirectory)
            guard let record = RunRecord.load(in: home), !record.identity.isRunning else { continue }
            found.append((home, record))
        }
        return found
    }

    /// The play time of a game that ended while the launcher was closed: from its start to the last write of its log
    /// (`ff7.log` or `game/FFNx.log`, whichever is later), never more than the time since the start. Without a log, 0.
    public static func playTime(of record: RunRecord, home: URL, now: Date = .now) -> (seconds: Double, endedAt: Date) {
        let fm = FileManager.default
        let last = ["ff7.log", "game/FFNx.log"].compactMap {
            (try? fm.attributesOfItem(atPath: home.appending(path: $0).path))?[.modificationDate] as? Date
        }.max()
        guard let last else { return (0, record.launched) }
        let seconds = min(max(last.timeIntervalSince(record.launched), 0), max(now.timeIntervalSince(record.launched), 0))
        return (seconds, record.launched.addingTimeInterval(seconds))
    }
}
