import AppKit
import FF7LauncherPlusKit
import Foundation
import LauncherKitUI
import SwiftUI

/// A profile as the shared Profiles table reads it.
final class ProfileRow: LauncherProfile {
    let profile: Profile

    init(_ profile: Profile) {
        self.profile = profile
    }

    var id: UUID { profile.id }
    var uuid: UUID { profile.id }
    var name: String { profile.name }
    /// The table's "Mods On" column.
    var gameVersion: String { String(profile.mods.filter(\.isOn).count) }
    var lastPlayedAt: Date? { profile.lastPlayed }
    var playTime: Double { profile.playTime }
}

extension Profile.GameLanguage {
    /// The language's own name in the app's language: "French", « français ».
    var displayName: String {
        (Locale.current.localizedString(forLanguageCode: rawValue) ?? rawValue).localizedCapitalized
    }
}

extension SaveBackup.Failure {
    var message: String {
        switch self {
        case .noSaves: String(localized: "This profile has no saves yet. Play and save once, then back up.")
        case .notABackup: String(localized: "This zip has no FF7 saves in it.")
        case .failed(let reason): String(localized: "The backup could not be finished: \(reason)")
        }
    }
}

/// Profiles (S-006): the one Play uses, and making, renaming, copying and deleting them. Their saves are in
/// `Profiles/<id>/game/save` and `savestates`, never shared (EngineLaunch, ProfileSaves).
extension AppModel {
    /// The profile Play and Settings use.
    var currentProfile: Profile? { profiles.first { $0.id == selectedProfileID } ?? profiles.first }

    /// The profile whose game is running or starting, if any.
    var runningProfileID: UUID? {
        guard playState != .idle else { return nil }
        return runRecord?.profileID ?? startingProfileID
    }

    func isRunning(_ profile: Profile) -> Bool { runningProfileID == profile.id }

    func loadState() {
        selectedProfileID = (try? Store.stateFile.load(setAsideDamaged: true))?.selectedProfile
    }

    func saveState() {
        do { try Store.stateFile.save(LauncherState(selectedProfile: selectedProfileID)) } catch {
            log.post(.error, "Could not save which profile Play uses: \(error.localizedDescription)", source: "Profiles")
        }
    }

    /// Play uses this profile from now on, and it stays so after a restart.
    func select(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }), selectedProfileID != id else { return }
        selectedProfileID = id
        saveState()
    }

    /// The reason a profile can't be changed now, or nil.
    func refusal(_ profile: Profile, _ action: ProfileAction) -> String? {
        if isRunning(profile) {
            switch action {
            case .rename: return String(localized: "“\(profile.name)” can’t be renamed while its game is running. Stop the game first.")
            case .duplicate: return String(localized: "“\(profile.name)” can’t be duplicated while its game is running. Stop the game first.")
            case .delete: return String(localized: "“\(profile.name)” can’t be deleted while its game is running. Stop the game first.")
            }
        }
        if action == .delete, profiles.count <= 1 { return String(localized: "There is always one profile. Make another before deleting “\(profile.name)”.") }
        if action == .duplicate, isDuplicating { return String(localized: "Another profile is being copied. Try again in a moment.") }
        return nil
    }

    enum ProfileAction { case rename, duplicate, delete }

    // MARK: New, rename, duplicate, delete

    /// New Profile (⌘N) asks for a name.
    func beginNewProfile() {
        newProfileName = ""
        sidebar = .profiles
        showNewProfile = true
    }

    func createProfile(named text: String) {
        let name = ProfileName.clean(text, fallback: String(localized: "New Profile"))
        let profile = Profile(name: name, gameLanguage: Self.defaultLanguage(for: gameSource))
        profiles.append(profile)
        selectedProfileID = profile.id
        saveProfiles()
        saveState()
        profileMessage = nil
        log.post(.info, "Made the profile “\(name)”", source: "Profiles")
    }

    /// Return on the Profiles page.
    func renameCurrent() {
        guard let profile = currentProfile else { return }
        if let reason = refusal(profile, .rename) { profileMessage = .failed(reason); return }
        profileMessage = nil
        renameTarget = ProfileRow(profile)
    }

    func rename(_ row: ProfileRow, to name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == row.id }) else { return }
        if let reason = refusal(profiles[index], .rename) { profileMessage = .failed(reason); return }
        guard name != profiles[index].name else { return }
        log.post(.info, "Renamed “\(profiles[index].name)” to “\(name)”", source: "Profiles")
        profiles[index].name = name
        saveProfiles()
    }

    func duplicateCurrent() {
        guard let profile = currentProfile else { return }
        Task { await duplicate(profile) }
    }

    /// Copies the profile with its saves, savestates, settings and mods. The link to your copy of FF7 is copied as a link.
    @discardableResult
    func duplicate(_ profile: Profile) async -> Profile? {
        if let reason = refusal(profile, .duplicate) { profileMessage = .failed(reason); return nil }
        isDuplicating = true
        defer { isDuplicating = false }
        profileMessage = nil
        let existing = profiles, data = Store.folder, suffix = String(localized: "Copy")
        let result: Result<Profile, any Error> = await Task.detached(priority: .userInitiated) {
            do { return .success(try ProfileLibrary.duplicate(profile, existing: existing, suffix: suffix, in: data)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let copy):
            profiles.append(copy)
            selectedProfileID = copy.id
            saveProfiles()
            saveState()
            log.post(.info, "Duplicated “\(profile.name)” as “\(copy.name)”", source: "Profiles")
            return copy
        case .failure(let error):
            log.post(.error, "Could not duplicate “\(profile.name)”: \(error.localizedDescription)", source: "Profiles")
            profileMessage = .failed(String(localized: "“\(profile.name)” could not be duplicated. \(error.localizedDescription)"))
            return nil
        }
    }

    /// Delete (⌘⌫) asks first.
    func deleteCurrent() {
        guard let profile = currentProfile else { return }
        if let reason = refusal(profile, .delete) { profileMessage = .failed(reason); return }
        profileMessage = nil
        deleteTarget = profile
    }

    /// Moves the profile's whole folder to the Trash, so it can be put back.
    func delete(_ profile: Profile) async {
        if let reason = refusal(profile, .delete) { profileMessage = .failed(reason); return }
        let data = Store.folder
        let failure: String? = await Task.detached(priority: .userInitiated) {
            do { try ProfileLibrary.moveToTrash(profile, in: data, trash: Self.trash); return nil } catch { return error.localizedDescription }
        }.value
        if let failure {
            log.post(.error, "Could not move “\(profile.name)” to the Trash: \(failure)", source: "Profiles")
            profileMessage = .failed(String(localized: "“\(profile.name)” could not be moved to the Trash. \(failure)"))
            return
        }
        let wasSelected = currentProfile?.id == profile.id
        profiles.removeAll { $0.id == profile.id }
        if wasSelected { selectedProfileID = profiles.first?.id }
        if backupsFor == profile.id { backupsFor = nil }
        saveProfiles()
        saveState()
        log.post(.info, "Moved “\(profile.name)” to the Trash", source: "Profiles")
    }

    /// To the Trash; in a test run to a folder in the test data, never the real Trash.
    nonisolated static func trash(_ url: URL) throws {
        let fm = FileManager.default
        guard Store.isOverridden else {
            try fm.trashItem(at: url, resultingItemURL: nil)
            return
        }
        let bin = Store.folder.appending(path: "Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.moveItem(at: url, to: bin.appending(path: "\(url.lastPathComponent)-\(UUID().uuidString.prefix(8))"))
    }

    func reveal(_ profile: Profile) {
        let home = EngineLaunch.home(for: profile, in: Store.folder)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([home])
    }

    func showBackups(_ profile: Profile) {
        backupMessage = nil
        backupError = nil
        backupsFor = profile.id
    }

    // MARK: Save backups

    /// A dated zip of the saves, when they changed since the last one. Returns why it failed, or nil when it is done or
    /// there was nothing to do (no saves, or none changed).
    func backUpBeforePlay(_ profile: Profile) async -> String? {
        let home = EngineLaunch.home(for: profile, in: Store.folder)
        let changed = await Task.detached { ProfileSaves.changedSinceLastBackup(home: home) }.value
        guard changed else { return nil }
        guard await backUpSaves(profile, label: String(localized: "before play")) != nil else {
            return backupError ?? SaveBackup.Failure.failed("").message
        }
        backupMessage = nil
        return nil
    }

    /// Zips the profile's saves and savestates into its Backups folder.
    @discardableResult
    func backUpSaves(_ profile: Profile, label: String? = nil) async -> URL? {
        guard !isBackingUp else { return nil }
        isBackingUp = true
        defer { isBackingUp = false }
        backupError = nil
        backupMessage = nil
        let home = EngineLaunch.home(for: profile, in: Store.folder), name = profile.name
        let result = await Task.detached(priority: .userInitiated) { () async -> Result<URL, SaveBackup.Failure> in
            do throws(SaveBackup.Failure) { return .success(try await ProfileSaves.backUp(home: home, profileName: name, label: label)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let zip):
            log.post(.info, "Backed up the saves of “\(name)” as \(zip.lastPathComponent)", source: "Backups")
            if label == nil { backupMessage = String(localized: "Backed up as \(zip.deletingPathExtension().lastPathComponent).") }
            return zip
        case .failure(let failure):
            log.post(.error, "Back up “\(name)”: \(failure)", source: "Backups")
            backupError = failure.message
            return nil
        }
    }

    /// Back Up Now in the sheet.
    @discardableResult
    func backUpNow(_ profile: Profile) async -> Bool {
        await backUpSaves(profile) != nil
    }

    /// Puts a backup back. The current saves are backed up first ("before restore"). Refused while the game runs.
    @discardableResult
    func restoreSaves(_ profile: Profile, from zip: URL) async -> Bool {
        guard !isBackingUp else { return false }
        if isRunning(profile) {
            backupError = String(localized: "Saves can’t be restored while the game is running. Stop the game first.")
            return false
        }
        let home = EngineLaunch.home(for: profile, in: Store.folder)
        let hasSaves = ProfileSaves.hasSaves(home: home)
        if hasSaves, await backUpSaves(profile, label: String(localized: "before restore")) == nil { return false }
        isBackingUp = true
        defer { isBackingUp = false }
        let scoped = zip.startAccessingSecurityScopedResource()
        defer { if scoped { zip.stopAccessingSecurityScopedResource() } }
        let result = await Task.detached(priority: .userInitiated) { () async -> Result<Void, SaveBackup.Failure> in
            do throws(SaveBackup.Failure) { return .success(try await ProfileSaves.restore(zip, home: home)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success:
            log.post(.info, "Restored the saves of “\(profile.name)” from \(zip.lastPathComponent)", source: "Backups")
            let name = zip.deletingPathExtension().lastPathComponent
            backupMessage = hasSaves
                ? String(localized: "Restored \(name). The saves from before are in the list, marked “before restore”.")
                : String(localized: "Restored \(name).")
            return true
        case .failure(let failure):
            log.post(.error, "Restore “\(profile.name)” from \(zip.lastPathComponent): \(failure)", source: "Backups")
            backupError = failure.message
            return false
        }
    }

    // MARK: Play time of a game that ended while the launcher was closed

    /// Adds the time of each game whose process is gone (see RunRecovery), then clears its record.
    func recoverPlayTime() {
        let ended = RunRecovery.endedGames(in: Store.folder)
        guard !ended.isEmpty else { return }
        for game in ended {
            let (seconds, endedAt) = RunRecovery.playTime(of: game.record, home: game.home)
            if let index = profiles.firstIndex(where: { $0.id == game.record.profileID }) {
                profiles[index].playTime += seconds
                profiles[index].lastPlayed = endedAt
                log.post(.info, "FF7 ended while the launcher was closed; added \(Int(seconds)) s of play to “\(profiles[index].name)”", source: "Play")
            }
            RunRecord.remove(in: game.home)
        }
        saveProfiles()
    }

    // MARK: Settings

    /// A binding to one setting of the current profile; a change is saved at once.
    func setting<Value>(_ keyPath: WritableKeyPath<Profile, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: { self.currentProfile?[keyPath: keyPath] ?? fallback },
            set: { value in
                guard let id = self.currentProfile?.id, let index = self.profiles.firstIndex(where: { $0.id == id }) else { return }
                self.profiles[index][keyPath: keyPath] = value
                self.saveProfiles()
            })
    }
}
