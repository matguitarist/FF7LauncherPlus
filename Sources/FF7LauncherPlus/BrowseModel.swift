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
        checker = ModChecker(file: folder.appending(path: "checks.json"), driveBase: Store.driveBase)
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

/// What we found about Windows code in the selected mod (S-015): asked for the one mod that is selected, never for the whole catalog.
extension AppModel {
    func check(for mod: CatalogMod) -> ModCheckResult? { checks[ModChecker.key(mod)] }
    func isChecking(_ mod: CatalogMod) -> Bool { checking.contains(ModChecker.key(mod)) }

    func checkSelected() {
        guard let mod = selectedCatalogMod else { return }
        let key = ModChecker.key(mod)
        // A mod in the library is read from its real files: that replaces any guess.
        if let local = libraryMod(for: mod) {
            checks[key] = ModCheckResult.real(of: local)
            return
        }
        if let known = checks[key], known.verdict != .couldNotCheck || known.why == .noLink { return }
        guard !checking.contains(key), !catalogFrozen else { return }
        ensureCatalogStore()
        guard let checker else { return }
        checking.insert(key)
        Task {
            let result = await checker.check(mod)
            checking.remove(key)
            checks[key] = result
            log.post(.info, "Checked “\(mod.name)” before downloading: \(result.verdict.rawValue)\(result.evidence.isEmpty ? "" : " (\(result.evidence.joined(separator: ", ")))")", source: "Browse")
        }
    }

    /// After a download the result from the real files replaces the guess.
    func recordRealCheck(for done: ModDownload) {
        guard let local = library.first(where: { $0.record.catalogID == done.id }) else { return }
        let result = ModCheckResult.real(of: local)
        checks["\(done.id)@\(done.version)"] = result
        let checker = self.checker
        Task { await checker?.store(result, id: done.id, version: done.version) }
    }

    static func text(for why: ModCheckResult.Why) -> String {
        switch why {
        case .unsupportedFormat(let ext): String(localized: "A .\(ext) archive can’t be read without downloading all of it.")
        case .noRanges: String(localized: "This server only sends whole files.")
        case .tooBig: String(localized: "Its list of files is too big to read from here.")
        case .offline: String(localized: "There is no connection.")
        case .http(let status): String(localized: "The server answered with an error (\(status)).")
        case .unreadable: String(localized: "Its files couldn’t be read.")
        case .noLink: String(localized: "It has no link FF7 Launcher Plus can read.")
        case .notAFile: String(localized: "The server sent a web page instead of the file.")
        case .nestedArchive: String(localized: "It holds archives inside archives.")
        }
    }
}
