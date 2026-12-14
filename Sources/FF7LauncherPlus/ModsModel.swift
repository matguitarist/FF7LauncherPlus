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
    case note(String)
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
        modUndoTarget.model = self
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

    // MARK: Options (S-012)

    /// What the player stored for a mod in the profile Play uses (keys lower case); nothing when it was never changed.
    func storedOptions(_ modID: String) -> [String: Int] {
        currentProfile?.mods.first { $0.modID == modID }?.optionValues ?? [:]
    }

    /// Every option's value for display: what was stored, else the mod's default.
    func optionValues(_ mod: LibraryMod) -> [String: Int] {
        mod.info?.values(chosen: storedOptions(mod.id)) ?? [:]
    }

    /// Saved at once in the profile, under the lower-case ID the game reads. A mod not yet in the profile joins it, off.
    func setOption(_ mod: LibraryMod, key: String, value: Int) {
        let key = key.lowercased()
        guard let profileID = ensureProfile().id as UUID?, let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let at = profiles[index].mods.firstIndex(where: { $0.modID == mod.id }) {
            guard profiles[index].mods[at].optionValues[key] != value else { return }
            profiles[index].mods[at].optionValues[key] = value
        } else {
            profiles[index].mods.append(Profile.ModEntry(modID: mod.id, isOn: false, optionValues: [key: value]))
        }
        saveProfiles()
        log.post(.info, "Set option \(key) of “\(mod.name)” to \(value) for “\(profiles[index].name)”", source: "Mods")
    }

    /// Use Defaults: forgets every stored value of this mod in this profile.
    func useDefaultOptions(_ mod: LibraryMod) {
        guard let index = profiles.firstIndex(where: { $0.id == currentProfile?.id }),
              let at = profiles[index].mods.firstIndex(where: { $0.modID == mod.id }), !profiles[index].mods[at].optionValues.isEmpty else { return }
        profiles[index].mods[at].optionValues = [:]
        saveProfiles()
        AccessibilityNotification.Announcement(String(localized: "Options of “\(mod.name)” are back to their defaults")).post()
        log.post(.info, "Options of “\(mod.name)” back to defaults for “\(profiles[index].name)”", source: "Mods")
    }

    // MARK: Order (S-011)

    /// The problems of the mods that are on, by mod id: what they need, what they can't be with, what order they want.
    var modProblems: [String: [ModOrder.Problem]] {
        let rows = modRows
        let items = rows.filter(\.isInProfile).map { ModOrder.Item(id: $0.id, name: $0.mod.name, isOn: $0.isOn, info: $0.mod.info) }
        let everything = library.map { ModOrder.Item(id: $0.id, name: $0.name, isOn: false, info: $0.info) }
        return ModOrder.problems(items, library: everything)
    }

    var modProblemCount: Int { modProblems.values.reduce(0) { $0 + $1.count } }

    static func text(for problem: ModOrder.Problem) -> String {
        switch problem {
        case .needs(let name, let versions):
            versions.isEmpty ? String(localized: "Needs \(name)") : String(localized: "Needs \(name) \(versions)")
        case .conflicts(let name): String(localized: "Doesn’t work with \(name)")
        case .mustBeAbove(let name): String(localized: "Must be above \(name)")
        case .mustBeBelow(let name): String(localized: "Must be below \(name)")
        }
    }

    /// Drag in the list.
    func moveMods(from source: IndexSet, to destination: Int) {
        var ids = modRows.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        guard let moved = source.first.flatMap({ modRows.indices.contains($0) ? modRows[$0].mod.name : nil }) else { return }
        applyOrder(ids, announcement: String(localized: "Moved “\(moved)”"))
    }

    /// ⌥⌘↑ and ⌥⌘↓.
    func moveSelectedMod(up: Bool) {
        let rows = modRows
        guard let id = modSelection, let at = rows.firstIndex(where: { $0.id == id }) else { return }
        let to = up ? at - 1 : at + 1
        guard rows.indices.contains(to) else { return }
        var ids = rows.map(\.id)
        ids.swapAt(at, to)
        applyOrder(ids, announcement: String(localized: "Moved “\(rows[at].mod.name)” to place \(to + 1) of \(rows.count)"))
    }

    /// Fix Order: a stable sort that meets every Before and After rule, or the mods that loop.
    func fixOrder() {
        let items = modRows.map { ModOrder.Item(id: $0.id, name: $0.mod.name, isOn: $0.isOn, info: $0.mod.info) }
        switch ModOrder.fix(items) {
        case .sorted(let ids):
            guard ids != items.map(\.id) else {
                modMessage = .note(String(localized: "The order already meets every rule."))
                return
            }
            applyOrder(ids, announcement: String(localized: "Order fixed"))
        case .cycle(let names):
            log.post(.warning, "Fix Order: these mods' rules loop: \(names.joined(separator: ", "))", source: "Mods")
            modMessage = .failed(file: "", title: String(localized: "The order can’t be fixed."),
                                 why: String(localized: "These mods each want to be above another: \(names.joined(separator: ", ")). Turn one off."))
        }
    }

    /// Writes the order to the profile, announces it and registers its undo.
    private func applyOrder(_ ids: [String], announcement: String) {
        guard let profile = currentProfile, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let before = profiles[index].mods
        var byID: [String: Profile.ModEntry] = [:]
        for entry in before where byID[entry.modID] == nil { byID[entry.modID] = entry }
        var after = ids.map { byID[$0] ?? Profile.ModEntry(modID: $0, isOn: false) }
        let known = Set(ids)
        after += before.filter { !known.contains($0.modID) }
        guard after.map(\.modID) != before.map(\.modID) else { return }
        setMods(after, of: profile.id, undoing: before, announcement: announcement)
    }

    func undoStep(_ step: ModUndoStep) {
        setMods(step.restore, of: step.profileID, undoing: step.redo, announcement: String(localized: "Undid: \(step.announcement)"))
    }

    private func setMods(_ mods: [Profile.ModEntry], of profileID: UUID, undoing old: [Profile.ModEntry], announcement: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].mods = mods
        saveProfiles()
        AccessibilityNotification.Announcement(announcement).post()
        log.post(.info, announcement, source: "Mods")
        modUndoTarget.model = self
        let step = ModUndoStep(profileID: profileID, restore: old, redo: mods, announcement: announcement)
        modUndo?.registerUndo(withTarget: modUndoTarget, selector: #selector(ModUndoTarget.undo(_:)), object: step)
        modUndo?.setActionName(String(localized: "Move Mod"))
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
        guard !urls.isEmpty, !isMoving, !dataState.isMissing else { return }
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

/// One order change, kept for Undo and Redo.
final class ModUndoStep: NSObject {
    let profileID: UUID
    let restore: [Profile.ModEntry]
    let redo: [Profile.ModEntry]
    let announcement: String

    init(profileID: UUID, restore: [Profile.ModEntry], redo: [Profile.ModEntry], announcement: String) {
        self.profileID = profileID
        self.restore = restore
        self.redo = redo
        self.announcement = announcement
    }
}

/// What the UndoManager calls (it needs an Objective-C target).
final class ModUndoTarget: NSObject {
    weak var model: AppModel?

    @objc func undo(_ step: ModUndoStep) {
        MainActor.assumeIsolated { model?.undoStep(step) }
    }
}
