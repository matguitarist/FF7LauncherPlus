import AppKit
import FF7LauncherPlusKit
import FF7Mods
import Foundation
import SwiftUI

/// Downloads from the catalog (S-014): Get, Pause, Resume, Cancel, and the mod joining the library off in every profile.
extension AppModel {
    var downloadCount: Int { downloads.values.filter(\.isActive).count }

    /// A paused or failed download of this catalog mod, or a running one.
    func download(for mod: CatalogMod) -> ModDownload? { downloads[mod.id] }

    @discardableResult
    func ensureDownloader() -> ModDownloads {
        if let downloader { return downloader }
        let created = ModDownloads(
            data: Store.folder, driveBase: Store.driveBase,
            swapAllowed: { EngineLaunch.runningGames(in: Store.folder).isEmpty },
            onChange: { list in Task { @MainActor in AppModel.current?.downloadsChanged(list) } },
            onAdded: { done, outcome in Task { @MainActor in AppModel.current?.downloadAdded(done, outcome) } })
        downloader = created
        return created
    }

    func downloadsChanged(_ list: [ModDownload]) {
        let before = downloads
        downloads = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for job in list {
            if case .failed(let failure) = job.phase, !(before[job.id]?.phase == job.phase) {
                log.post(.warning, "Download of “\(job.name)” failed: \(failure.summary)", source: "Browse")
                AccessibilityNotification.Announcement(String(localized: "Download of “\(job.name)” failed")).post()
            }
        }
    }

    /// At launch: what a quit or a crash left, paused.
    func restoreDownloads() {
        let downloader = ensureDownloader()
        Task { await downloader.restore() }
    }

    func get(_ mod: CatalogMod, update: Bool = false) {
        guard !isMoving else { return }
        let downloader = ensureDownloader()
        log.post(.info, "\(update ? "Updating" : "Getting") “\(mod.name)” \(mod.version)", source: "Browse")
        AccessibilityNotification.Announcement(String(localized: "Downloading “\(mod.name)”")).post()
        Task { await downloader.start(mod, kind: update ? .update : .add) }
    }

    func pauseDownload(_ id: String) { Task { await ensureDownloader().pause(id) } }
    func resumeDownload(_ id: String) {
        guard !isMoving else { return }
        let entry = catalog.first { $0.id == id }
        Task { await ensureDownloader().resume(id, catalog: entry) }
    }
    func cancelDownload(_ id: String) { Task { await ensureDownloader().cancel(id) } }

    /// A game ended: updates that were waiting for it can join the library.
    func downloadsGameEnded() {
        guard let downloader else { return }
        Task { await downloader.gameEnded() }
    }

    /// A download joined the library. A new mod is off in every profile (unlike one added by hand), an updated one keeps its place and state.
    func downloadAdded(_ done: ModDownload, _ outcome: ModAdder.Outcome) {
        library = ModLibrary.load(in: Store.folder)
        for added in outcome.added {
            log.post(.info, "\(added.updated ? "Updated" : "Added") “\(added.record.name)” \(added.record.version) from the catalog", source: "Browse")
        }
        for skipped in outcome.skipped { log.post(.warning, "Skipped “\(skipped.name)” from the catalog: \(skipped.failure.summary)", source: "Browse") }
        recordRealCheck(for: done)
        AccessibilityNotification.Announcement(String(localized: "“\(done.name)” is in your library")).post()
    }

    func showInMods(_ mod: CatalogMod) {
        guard let local = libraryMod(for: mod) else { return }
        sidebar = .mods
        modSelection = local.id
    }

    static func text(for failure: ModDownload.Failure) -> String {
        switch failure {
        case .offline: String(localized: "The connection was lost or isn’t available.")
        case .http(let status): String(localized: "The server answered with an error (\(status)).")
        case .notAFile: String(localized: "The server sent a web page instead of the file.")
        case .driveQuota: String(localized: "Google Drive won’t send this file right now because too many people downloaded it. Try again later.")
        case .noLink: String(localized: "This mod has no link FF7 Launcher Plus can download.")
        case .noSpace(let needed, let available): String(localized: "There isn’t enough room on this Mac: it needs \(needed.bytesText) and \(available.bytesText) is free.")
        case .refusedLink: String(localized: "A link led somewhere that isn’t a web address, so it was not followed.")
        case .add: String(localized: "The file isn’t a mod FF7 Launcher Plus can add.")
        case .other: String(localized: "The download didn’t finish.")
        }
    }
}
