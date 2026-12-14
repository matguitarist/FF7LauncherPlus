import FF7LauncherPlusKit
import FF7Mods
import Foundation
import SwiftUI

/// Updates (S-016): which library mods have a newer catalog version. Nothing updates by itself: the player presses Update or Update All.
struct ModUpdate: Identifiable, Equatable {
    var mod: LibraryMod
    var catalog: CatalogMod
    var installed: String
    var id: String { mod.id }
    var available: String { catalog.version }
}

extension AppModel {
    /// The catalog entry of a library mod: by the catalog ID kept at download, or the mod.xml's own ID.
    func catalogMod(for mod: LibraryMod) -> CatalogMod? {
        let ids = [mod.record.catalogID, mod.info?.id].compactMap { $0?.lowercased() }
        return catalog.first { ids.contains($0.id) }
    }

    /// The version the library has: the catalog's own number when it came from the catalog, else the mod.xml's.
    static func installedVersion(_ mod: LibraryMod) -> String { mod.record.catalogVersion ?? mod.record.version }

    /// Mods with a newer catalog version. A version that can't be read gives no update.
    var updates: [ModUpdate] {
        library.compactMap { mod in
            guard let entry = catalogMod(for: mod), ModVersion.isNewer(entry.version, than: Self.installedVersion(mod)) else { return nil }
            return ModUpdate(mod: mod, catalog: entry, installed: Self.installedVersion(mod))
        }
    }

    /// The words under a row while its update is on the way.
    static func updateWords(_ phase: ModDownload.Phase) -> String {
        switch phase {
        case .failed: String(localized: "Update failed")
        case .waitingForGame: String(localized: "Updates after you quit the game")
        case .paused: String(localized: "Update paused")
        case .adding: String(localized: "Replacing the files…")
        case .waiting, .downloading: String(localized: "Updating")
        }
    }

    func update(for mod: LibraryMod) -> ModUpdate? { updates.first { $0.id == mod.id } }

    /// An update's download, while there is one.
    func updateJob(for mod: LibraryMod) -> ModDownload? {
        let ids = [mod.record.catalogID, mod.info?.id].compactMap { $0?.lowercased() }
        return ids.compactMap { downloads[$0] }.first { $0.kind == .update }
    }

    /// Updates that still wait for the player to press the button.
    var updatesWaiting: [ModUpdate] { updates.filter { downloads[$0.catalog.id] == nil } }

    func update(_ update: ModUpdate) {
        guard downloads[update.catalog.id] == nil else { return }
        get(update.catalog, update: true)
    }

    func updateAll() {
        for item in updatesWaiting { update(item) }
    }

    /// At launch: the copy of the catalog on disk, so Mods can show updates without a network (Browse is what fetches).
    func loadCachedCatalog() {
        guard catalog.isEmpty, !catalogFrozen else { return }
        let store = ensureCatalogStore()
        Task {
            guard catalog.isEmpty else { return }
            let snapshot = await store.cached()
            if catalog.isEmpty { apply(snapshot, fresh: false) }
        }
    }
}
