import AppKit
import FF7LauncherPlusKit
import FF7Mods
import Foundation
import SwiftUI

enum BrowseSort: String, CaseIterable, Identifiable {
    case name, newest, size

    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .newest: String(localized: "Newest")
        case .size: String(localized: "Size")
        }
    }
    var sort: ModCatalog.Sort {
        switch self {
        case .name: .name
        case .newest: .newest
        case .size: .size
        }
    }
}

/// What the Browse page shows besides the list.
enum BrowseState: Equatable {
    /// Nothing to show yet, and the catalog is being fetched.
    case loading
    case list
    /// No copy of the catalog and no way to get one.
    case unavailable
}

/// The catalog (S-013): the last good copy, fetched only when Browse opens (at most every six hours) or on Refresh.
extension AppModel {
    var catalogMods: [CatalogMod] { ModCatalog.filter(catalog, query: browseQuery, category: browseCategory, sort: browseSort.sort) }
    var catalogCategories: [String] { ModCatalog.categories(of: catalog) }
    var selectedCatalogMod: CatalogMod? { catalog.first { $0.id == browseSelection } }

    var browseState: BrowseState {
        if catalog.isEmpty { return catalogTask != nil ? .loading : (catalogFailed || catalogLoaded ? .unavailable : .loading) }
        return .list
    }

    /// Showing a copy because the last try failed.
    var catalogIsOffline: Bool { catalogFailed && !catalog.isEmpty }

    func clearSearch() {
        browseQuery = ""
        browseCategory = nil
    }

    /// The page opens: the copy on disk at once, then the network when the copy is six hours old.
    func openBrowse() { loadCatalog(force: false) }

    /// Refresh (⌘R) and Try Again.
    func refreshCatalog() { loadCatalog(force: true) }

    private func loadCatalog(force: Bool) {
        guard catalogTask == nil, !catalogFrozen else { return }
        let store = ensureCatalogStore()
        catalogTask = Task {
            defer { catalogTask = nil }
            if catalog.isEmpty { apply(await store.cached(), fresh: false) }
            let snapshot = await store.refresh(force: force)
            apply(snapshot, fresh: true)
        }
    }

    func apply(_ snapshot: CatalogSnapshot, fresh: Bool) {
        catalog = snapshot.mods
        catalogDate = snapshot.copyDate
        if fresh {
            catalogLoaded = true
            catalogFailed = snapshot.failed
            if snapshot.failed { log.post(.warning, "The catalog couldn’t be fetched; showing the last copy\(snapshot.hasCopy ? "" : " (there is none)")", source: "Browse") }
            else { log.post(.info, "Catalog: \(snapshot.mods.count) mods", source: "Browse") }
        }
        if let selected = browseSelection, !catalog.contains(where: { $0.id == selected }) { browseSelection = nil }
    }

    @discardableResult
    func ensureCatalogStore() -> CatalogStore {
        if let catalogStore { return catalogStore }
        let folder = Store.folder.appending(path: "Catalog", directoryHint: .isDirectory)
        let store = CatalogStore(folder: folder, feeds: Store.catalogFeeds)
        catalogStore = store
        pictures = CatalogPictures(folder: folder.appending(path: "Pictures", directoryHint: .isDirectory))
        return store
    }

    /// The library's mod for a catalog entry: by the catalog ID kept at download, or the mod.xml's own ID.
    func libraryMod(for mod: CatalogMod) -> LibraryMod? {
        library.first { $0.record.catalogID?.lowercased() == mod.id || $0.info?.id.lowercased() == mod.id }
    }

    func openWebPage(_ address: String) {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), ModNetwork.isWeb(url) else { return }
        NSWorkspace.shared.open(url)
    }

    static func sizeText(kb: Int) -> String {
        kb <= 0 ? String(localized: "Size unknown") : (Int64(kb) * 1024).bytesText
    }
}
