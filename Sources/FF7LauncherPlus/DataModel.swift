import AppKit
import FF7LauncherPlusKit
import FileKit
import Foundation
import LogKit
import ProcessKit

/// What the Storage section says about a move.
nonisolated enum MoveState: Equatable, Sendable {
    case idle
    /// Counting what a move would copy, and checking the folder.
    case checking
    case moving(done: Int64, total: Int64)
    case canceled
    /// Said in words for the player; the details are in the log. The old folder is in use and whole.
    case failed(String)
    case notEnoughRoom(needed: Int64, available: Int64, folder: String)
    case unusable(DataMove.Unusable, folder: String)
    /// A `FF7LauncherPlus` folder is already in the chosen one.
    case exists(folder: String)
    case moved(String)
}

/// A folder the player chose that can hold the data: asked about before anything is copied.
nonisolated struct PendingMove: Equatable, Sendable {
    var parent: URL
    var plan: DataMove.Plan
    var folderName: String
}

/// Why the data can't be moved or cleared now.
nonisolated enum StorageBusy: Equatable, Sendable {
    case playing, building, downloading, adding, importing, backingUp, moving

    var text: String {
        switch self {
        case .playing: String(localized: "FF7 is running. Quit it first.")
        case .building: String(localized: "The game is being built. Wait for it, or cancel it.")
        case .downloading: String(localized: "A mod is downloading. Wait for it, or cancel it.")
        case .adding, .importing, .backingUp: String(localized: "Something is being saved. Wait a moment.")
        case .moving: String(localized: "The data is being moved.")
        }
    }
}

extension AppModel {
    var isMoving: Bool { if case .moving = moveState { true } else { moveTask != nil } }

    /// The folder the data is in now, for the player.
    var dataPath: String { dataState.url?.path ?? Store.location.chosenPath ?? Store.standardFolder.path }

    var dataMissing: (path: String, drive: String?)? {
        if case .missing(let path, let drive) = dataState { (path, drive) } else { nil }
    }

    /// What is writing in the data folder now. A move and Clear are refused while it lasts.
    var storageBusy: StorageBusy? {
        if isMoving { return .moving }
        if isPlaying { return .playing }
        if isBuilding { return .building }
        if downloadCount > 0 { return .downloading }
        if modAdding != nil { return .adding }
        if importFor != nil, saveImport != .choosing { return .importing }
        if isBackingUp || isDuplicating { return .backingUp }
        return nil
    }

    // MARK: Space used

    /// Counts the parts of the data folder off the main thread.
    func loadStorage() async {
        guard !storageFrozen, !dataState.isMissing else { return }
        storageCounting = true
        let data = Store.folder, tree = BuildTools.build(in: Store.buildRoot).appending(path: "engine", directoryHint: .isDirectory)
        let usage = try? await StorageUsage.measure(data: data, buildTree: tree)
        storageCounting = false
        if let usage { storage = usage }
    }

    func showDataInFinder() {
        guard let url = dataState.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Moving

    /// Asks for a folder, then checks it.
    func chooseDataFolder() {
        guard storageBusy == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose where to keep the data. It goes in a folder named FF7LauncherPlus there.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await prepareMove(to: url) }
    }

    /// Checks a chosen folder: can it be used, is there room, and how much is moved. Nothing is changed.
    func prepareMove(to parent: URL) async {
        guard storageBusy == nil, let data = dataState.url else { return }
        moveState = .checking
        pendingMove = nil
        let game = gameSource.map { URL(fileURLWithPath: $0.folderPath, isDirectory: true) }
        let name = parent.lastPathComponent
        let result: Result<DataMove.Plan, DataMove.Failure> = await Task.detached {
            do { return .success(try DataMove.plan(data: data, into: parent, game: game)) } catch let failure as DataMove.Failure { return .failure(failure) } catch {
                return .failure(.copyFailed(error.localizedDescription))
            }
        }.value
        switch result {
        case .success(let plan):
            pendingMove = PendingMove(parent: parent, plan: plan, folderName: name)
            moveState = .idle
        case .failure(let failure):
            moveState = Self.state(for: failure, folder: name)
            log.post(.info, "The folder \(parent.path) can't take the data: \(failure)", source: "Storage")
        }
    }

    nonisolated static func state(for failure: DataMove.Failure, folder: String) -> MoveState {
        switch failure {
        case .unusable(let reason): .unusable(reason, folder: folder)
        case .destinationExists: .exists(folder: folder)
        case .notEnoughSpace(let needed, let available): .notEnoughRoom(needed: needed, available: available, folder: folder)
        case .copyFailed(let why): .failed(why)
        case .verifyFailed(let path): .failed(String(localized: "A copied file didn’t match the original (\(path)).", comment: "Move failure"))
        case .changed: .failed(String(localized: "Something changed in the data while it was copied. Try again."))
        case .switchFailed(let why): .failed(why)
        }
    }

    func cancelPendingMove() { pendingMove = nil }

    /// Copies, checks, switches, reloads, and only then deletes the old folder.
    func startMove() {
        guard let pending = pendingMove, storageBusy == nil, !isMoving, let data = dataState.url else { return }
        pendingMove = nil
        let cancel = Shell.CancelFlag()
        moveCancel = cancel
        moveState = .moving(done: 0, total: pending.plan.needed)
        let location = Store.location
        let game = gameSource.map { URL(fileURLWithPath: $0.folderPath, isDirectory: true) }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Moving the data")
        log.post(.info, "Moving the data from \(data.path) to \(pending.plan.destination.path) (\(pending.plan.needed) bytes)", source: "Storage")
        announce(String(localized: "Moving the data"))
        let model = self
        moveTask = Task {
            let result: Result<DataMove.Moved, any Error> = await Task.detached {
                do {
                    return .success(try DataMove.move(data: data, into: pending.parent, game: game, stop: { cancel.isCancelled },
                                                      progress: { done, total in Task { @MainActor in model.moveProgress(done, total) } },
                                                      staging: { location.stagingInProgress = $0 }, deleteOld: false,
                                                      switchTo: { try location.choose($0) }))
                } catch { return .failure(error) }
            }.value
            await model.finishMove(result, folder: pending.folderName)
        }
    }

    private func moveProgress(_ done: Int64, _ total: Int64) {
        guard case .moving = moveState else { return }
        moveState = .moving(done: done, total: total)
    }

    private func finishMove(_ result: Result<DataMove.Moved, any Error>, folder: String) async {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        moveCancel = nil
        switch result {
        case .success(let moved):
            // The setting is switched: reload from the new place, and only then delete the old folder.
            await reloadData()
            let old = moved.old
            let gone = await Task.detached { DataMove.deleteOld(old) }.value
            moveState = .moved(moved.destination.path)
            log.post(.info, "The data is now in \(moved.destination.path)\(gone ? "" : "; the old folder couldn't be deleted completely")", source: "Storage")
            announce(String(localized: "The data was moved"))
            await loadStorage()
        case .failure(let error):
            if error is CancellationError {
                moveState = .canceled
                log.post(.info, "The move was canceled; the data stays where it was", source: "Storage")
            } else if let failure = error as? DataMove.Failure {
                moveState = Self.state(for: failure, folder: folder)
                log.post(.error, "The move failed: \(failure)", source: "Storage")
            } else {
                moveState = .failed(error.localizedDescription)
                log.post(.error, "The move failed: \(error)", source: "Storage")
            }
            announce(String(localized: "The move didn’t finish"))
        }
        moveTask = nil
    }

    func cancelMove() { moveCancel?.cancel() }

    // MARK: Clear

    /// Clears finished downloads, the catalog's cache and the build folder; never Mods, Profiles, Engine or the saves.
    func clearStorage() async {
        guard storageBusy == nil, let data = dataState.url else { return }
        let work = BuildTools.build(in: Store.buildRoot)
        let freed = await Task.detached { try? StorageUsage.clear(data: data, buildWork: work) }.value
        catalogStore = nil
        pictures = nil
        checker = nil
        if let freed {
            clearNote = String(localized: "Cleared \(freed.bytesText).")
            log.post(.info, "Cleared \(freed) bytes of downloads and build files", source: "Storage")
        } else {
            clearNote = String(localized: "Some files couldn’t be cleared. Nothing else was changed.")
        }
        await loadStorage()
    }

    // MARK: The data isn't there

    /// Reads everything again from where the data is now.
    func reloadData() async {
        dataState = Store.dataState
        downloader = nil
        catalogStore = nil
        pictures = nil
        checker = nil
        profiles = []
        library = []
        downloads = [:]
        catalog = []
        catalogDate = nil
        catalogLoaded = false
        engine = nil
        pendingEngine = nil
        build = .idle
        runRecord = nil
        modSelection = nil
        selectedProfileID = nil
        playNotice = nil
        gameSource = nil
        storage = nil
        guard !dataState.isMissing else { return }
        load()
        await startGame()
    }

    /// Try Again on the missing-drive page.
    func tryAgain() async {
        let state = Store.dataState
        if state.isMissing {
            stillMissing = true
            dataState = state
            announce(String(localized: "The data still can’t be found"))
            return
        }
        stillMissing = false
        await reloadData()
        log.post(.info, "The data folder is back: \(dataPath)", source: "Storage")
    }

    /// Use a New Folder (the player has been asked): back to the app's own folder, empty. What is on the other drive is
    /// not deleted, and not used.
    func useNewFolder() async {
        log.post(.warning, "Using a new data folder instead of \(Store.location.chosenPath ?? "")", source: "Storage")
        Store.location.useStandard()
        stillMissing = false
        await reloadData()
    }
}
