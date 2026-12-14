import AppKit
import FF7LauncherPlusKit
import FF7Mods
import Foundation
import ProcessKit
import SwiftUI

/// What the library says while a file is being added.
struct ModAddState: Equatable {
    var name: String
    var stage: ModAdder.Stage
    var waiting: Int
}

/// What the Mods page says besides the list.
enum ModMessage: Equatable {
    /// A file that couldn't be added, and why (already in the app's language).
    case failed(file: String, title: String, why: String)
    case added(names: [String], updated: Bool)
}

/// One line of the Mods list for the profile Play uses.
struct ModRowData: Identifiable, Equatable {
    var mod: LibraryMod
    /// The mod is in this profile's list (otherwise it is off and listed below the others).
    var isInProfile: Bool
    var isOn: Bool
    var id: String { mod.id }
}

/// The mod library (S-010): adding a file or folder, the list for the current profile, removing.
extension AppModel {
    // MARK: List

    /// The mods of the current profile in load order, then the library's other mods, off.
    var modRows: [ModRowData] {
        let known = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = currentProfile?.mods ?? []
        var rows: [ModRowData] = []
        var seen: Set<String> = []
        for entry in entries {
            guard let mod = known[entry.modID], seen.insert(mod.id).inserted else { continue }
            rows.append(ModRowData(mod: mod, isInProfile: true, isOn: entry.isOn && !mod.needsWindowsCode))
        }
        for mod in library where !seen.contains(mod.id) { rows.append(ModRowData(mod: mod, isInProfile: false, isOn: false)) }
        return rows
    }

    var selectedMod: LibraryMod? { library.first { $0.id == modSelection } }

    func loadLibrary() {
        let data = Store.folder
        Task {
            let mods = await Task.detached(priority: .userInitiated) { ModLibrary.load(in: data) }.value
            library = mods
            if let selected = modSelection, !mods.contains(where: { $0.id == selected }) { modSelection = nil }
        }
    }

    /// At launch: the library, after clearing what a cut-short add left behind.
    func startMods() {
        let data = Store.folder
        ModLibrary.removeStaging(in: data)
        library = ModLibrary.load(in: data)
    }

    // MARK: On and off

    /// Switches a mod for the current profile. A mod that needs Windows code stays off.
    func setMod(_ id: String, on: Bool) {
        guard let mod = library.first(where: { $0.id == id }), let profileID = ensureProfile().id as UUID?,
              let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if on && mod.needsWindowsCode { return }
        if let at = profiles[index].mods.firstIndex(where: { $0.modID == id }) {
            guard profiles[index].mods[at].isOn != on else { return }
            profiles[index].mods[at].isOn = on
        } else if on {
            profiles[index].mods.append(Profile.ModEntry(modID: id, isOn: true))
        }
        saveProfiles()
        log.post(.info, "\(on ? "Turned on" : "Turned off") “\(mod.name)” for “\(profiles[index].name)”", source: "Mods")
    }

    // MARK: Add

    /// Add Mod… (⌘O).
    func presentAddPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add Mod")
        panel.message = String(localized: "Choose mods: .iro files, .7z, .zip or .rar archives, or folders.")
        panel.prompt = String(localized: "Add")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addMods(panel.urls)
    }

    /// Adds files and folders one after the other, each shown in the list while it is unpacked or copied.
    func addMods(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        sidebar = .mods
        modQueue += urls
        guard modWorker == nil else { modAdding?.waiting = modQueue.count; return }
        modWorker = Task { await runAdds() }
    }

    func cancelAdding() {
        modQueue = []
        modCancel?.cancel()
    }

    private func runAdds() async {
        defer { modWorker = nil; modAdding = nil; modCancel = nil }
        let data = Store.folder
        while !modQueue.isEmpty {
            let url = modQueue.removeFirst()
            let flag = Shell.CancelFlag()
            modCancel = flag
            modAdding = ModAddState(name: url.lastPathComponent, stage: .checking, waiting: modQueue.count)
            modMessage = nil
            let scoped = url.startAccessingSecurityScopedResource()
            let result: Result<ModAdder.Outcome, ModAddFailure> = await Task.detached(priority: .userInitiated) {
                do throws(ModAddFailure) {
                    return .success(try await ModAdder.add(url, to: data, cancel: flag) { stage in
                        Task { @MainActor in AppModel.current?.modAdding?.stage = stage }
                    })
                } catch { return .failure(error) }
            }.value
            if scoped { url.stopAccessingSecurityScopedResource() }
            switch result {
            case .success(let outcome):
                library = await Task.detached { ModLibrary.load(in: data) }.value
                finish(outcome, file: url.lastPathComponent)
            case .failure(.canceled):
                log.post(.info, "Adding “\(url.lastPathComponent)” was canceled", source: "Mods")
            case .failure(let failure):
                log.post(.error, "Could not add “\(url.lastPathComponent)”: \(failure.summary)", source: "Mods")
                modMessage = Self.message(for: failure, file: url.lastPathComponent)
            }
        }
    }

    /// The new mods are on in the profile Play uses (unless they need Windows code) and the last one is selected.
    private func finish(_ outcome: ModAdder.Outcome, file: String) {
        var profile = ensureProfile()
        var changed = false
        for added in outcome.added {
            let mod = library.first { $0.id == added.record.id }
            log.post(.info, "\(added.updated ? "Updated" : "Added") “\(added.record.name)” \(added.record.version) from \(file)", source: "Mods")
            if mod?.needsWindowsCode == true { log.post(.warning, "“\(added.record.name)” needs Windows code and stays off", source: "Mods") }
            if added.updated || mod?.needsWindowsCode == true { continue }
            if !profile.mods.contains(where: { $0.modID == added.record.id }) {
                profile.mods.append(Profile.ModEntry(modID: added.record.id, isOn: true))
                changed = true
            }
        }
        for skipped in outcome.skipped {
            log.post(.warning, "Skipped “\(skipped.name)” in \(file): \(skipped.failure.summary)", source: "Mods")
        }
        if changed, let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
            saveProfiles()
        }
        if let last = outcome.added.last { modSelection = last.record.id }
        modMessage = .added(names: outcome.added.map(\.record.name), updated: outcome.added.allSatisfy(\.updated))
    }

    static func message(for failure: ModAddFailure, file: String) -> ModMessage {
        let title = String(localized: "This file isn’t a FF7 mod.")
        let why: String
        switch failure {
        case .notAMod(.unknownFile): why = String(localized: "Add an .iro file, a .7z, .zip or .rar archive, or a folder.")
        case .notAMod(.nothingInside): why = String(localized: "There is no mod inside “\(file)”.")
        case .notAMod(.unreadableIro): why = String(localized: "The game can’t read this .iro. It may be damaged or from a newer tool.")
        case .missing: why = String(localized: "“\(file)” is not there any more.")
        case .notEnoughSpace(let needed, let available):
            why = String(localized: "There isn’t enough room on this Mac to add it: it needs \(needed.bytesText) and \(available.bytesText) is free.")
        case .unsafe: why = String(localized: "The archive tries to write outside its folder, so nothing was added.")
        case .archive: why = String(localized: "The archive can’t be unpacked. It may be damaged.")
        case .write(let text): why = String(localized: "It couldn’t be saved: \(text)")
        case .canceled: why = ""
        }
        return .failed(file: file, title: title, why: why)
    }

    // MARK: Remove

    /// Remove Mod (⌘⌫) asks first.
    func askRemove() {
        guard let mod = selectedMod else { return }
        removeTarget = mod
    }

    /// The mod's library copy goes to the Trash; the player's own file was never touched. Every profile forgets it.
    func remove(_ mod: LibraryMod) async {
        let failure: String? = await Task.detached(priority: .userInitiated) {
            do { try ModLibrary.remove(mod, trash: Self.trash); return nil } catch { return error.localizedDescription }
        }.value
        if let failure {
            log.post(.error, "Could not move “\(mod.name)” to the Trash: \(failure)", source: "Mods")
            modMessage = .failed(file: mod.name, title: String(localized: "“\(mod.name)” could not be removed."), why: failure)
            return
        }
        for index in profiles.indices { profiles[index].mods.removeAll { $0.modID == mod.id } }
        saveProfiles()
        library.removeAll { $0.id == mod.id }
        if modSelection == mod.id { modSelection = nil }
        log.post(.info, "Removed “\(mod.name)” (moved to the Trash)", source: "Mods")
    }
}
