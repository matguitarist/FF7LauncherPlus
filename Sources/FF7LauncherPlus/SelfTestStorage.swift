import AppKit
import AppTestKit
import FF7LauncherPlusKit
import FileKit
import Foundation
import ProcessKit

extension SelfTest {
    static func entries(_ folder: URL) -> [DataMove.Entry] { (try? DataMove.entries(in: folder)) ?? [] }

    /// A scratch folder outside the test data, in /tmp.
    static func scratch(_ name: String) -> URL {
        let url = URL(fileURLWithPath: "/tmp/FF7LauncherPlus-selftest-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Makes data worth moving: a profile with its saves and the link into the scratch copy of FF7, mods, the game, a download
    /// that is over, the catalog's cache and a build folder.
    static func fillData(model: AppModel, game valid: URL, megabytes: Int = 0) async -> Bool {
        let fm = FileManager.default
        model.forgetCopy()
        await model.choose(valid)
        guard let sha = model.gameSource?.exeSHA1, (try? fakeEngine(sha: sha)) != nil else { return false }
        model.loadEngine()
        guard await play(model), let profile = model.currentProfile else { return false }
        func put(_ path: String, _ bytes: Data, in base: URL = Store.folder) {
            let file = base.appending(path: path)
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? bytes.write(to: file)
        }
        put("Profiles/\(profile.id.uuidString)/game/save/save00.ff7", Data((0..<65_109).map { UInt8(truncatingIfNeeded: $0 &* 7) }))
        put("Profiles/\(profile.id.uuidString)/savestates/a.state", Data("state".utf8))
        for index in 0..<6 { put("Mods/mod\(index)/mod.iro", Data((0..<30_000).map { UInt8(truncatingIfNeeded: $0 &* (index + 2)) })) }
        put("Downloads/over/leftover.part", Data(count: 20_000))
        put("Catalog/feed.xml", Data(count: 20_000))
        put("Catalog/Pictures/a.heic", Data(count: 20_000))
        put("Build/engine/src/a.o", Data(count: 50_000), in: BuildTools.build(in: Store.buildRoot).deletingLastPathComponent())
        if megabytes > 0 {
            // Real bytes that don't compress or clone, so a copy to another disk has to read and write them.
            for index in 0..<3 {
                let file = Store.folder.appending(path: "Mods/big\(index)/mod.iro")
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: file.path, contents: nil)
                guard let handle = try? FileHandle(forWritingTo: file) else { return false }
                for _ in 0..<(megabytes / 3) {
                    var chunk = [UInt8](repeating: 0, count: 1 << 20)
                    arc4random_buf(&chunk, chunk.count)
                    try? handle.write(contentsOf: chunk)
                }
                try? handle.close()
            }
        }
        return true
    }

    /// S-024: the data folder's setting, space used, the move, Clear and the missing drive, on a /tmp store. No window.
    static func storageChecks(model: AppModel) async {
        let fm = FileManager.default
        check("a test run's own suite is not the real app's domain", Store.testSuite != "com.mathieuares.ff7launcherplus" && Store.defaults !== UserDefaults.standard)
        check("nothing is chosen at first: the standard folder, in the test data", Store.dataState == .standard(Store.standardFolder) && Store.folder.path.hasPrefix("/tmp/"))
        // The scratch copy of FF7 is outside the data, as the player's own is.
        let ff7 = scratch("ff7")
        defer { try? SafeRemove.tree(ff7) }
        let valid = ff7.appending(path: "valid", directoryHint: .isDirectory)
        try? fm.copyItem(at: FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory), to: valid)
        guard await fillData(model: model, game: valid) else { check("the data for the storage checks is made", false); return }
        let data = Store.folder
        let before = entries(data)
        let gameFolder = URL(fileURLWithPath: model.gameSource?.folderPath ?? "/nowhere", isDirectory: true)
        let gameBefore = listing(of: gameFolder)
        check("the data has a link to your copy of FF7 in its profile", before.contains { $0.kind == .link && $0.path.hasSuffix("game/data") })

        // Space used
        await model.loadStorage()
        let usage = model.storage
        check("the space used is counted by part, with the total", (usage?.mods ?? 0) >= 6 * 30_000 && (usage?.profiles ?? 0) >= 65_000 && (usage?.game ?? 0) > 0
              && (usage?.downloads ?? 0) >= 90_000 && (usage?.total ?? 0) >= (usage?.mods ?? 0) + (usage?.profiles ?? 0) + (usage?.game ?? 0), "\(String(describing: usage))")
        check("what your copy of FF7 holds is not counted", (usage?.total ?? .max) < 5_000_000)

        // Busy: refused while the game runs, a build runs or a mod downloads
        let target = scratch("move")
        defer { try? SafeRemove.tree(target) }
        model.playState = .starting
        await model.prepareMove(to: target)
        check("a move is refused while the game runs", model.storageBusy == .playing && model.pendingMove == nil && model.moveState == .idle)
        model.playState = .idle
        model.build = .building
        await model.prepareMove(to: target)
        check("a move is refused while a build runs", model.storageBusy == .building && model.pendingMove == nil)
        model.build = .idle
        model.downloads["busy"] = ModDownload(id: "busy", name: "Busy", version: "1", links: [], sizeBytes: 10, kind: .add)
        await model.prepareMove(to: target)
        check("a move is refused while a mod downloads", model.storageBusy == .downloading && model.pendingMove == nil)
        model.downloads = [:]
        check("nothing is busy now", model.storageBusy == nil)

        // Folders that can't be used, and one that is already there
        await model.prepareMove(to: data)
        check("the data folder itself can't be chosen", model.moveState == .unusable(.insideData, folder: data.lastPathComponent) && model.pendingMove == nil)
        await model.prepareMove(to: gameFolder)
        check("your copy of FF7 can't be chosen", model.moveState == .unusable(.insideGame, folder: gameFolder.lastPathComponent), "\(model.moveState) \(gameFolder.path)")
        let taken = scratch("taken")
        defer { try? SafeRemove.tree(taken) }
        try? fm.createDirectory(at: taken.appending(path: "FF7LauncherPlus"), withIntermediateDirectories: true)
        await model.prepareMove(to: taken)
        check("a folder that already has FF7LauncherPlus is refused, and nothing is written in it",
              model.moveState == .exists(folder: taken.lastPathComponent) && ((try? fm.contentsOfDirectory(atPath: taken.appending(path: "FF7LauncherPlus").path)) ?? ["x"]).isEmpty)
        let locked = scratch("locked")
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path); try? SafeRemove.tree(locked) }
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        await model.prepareMove(to: locked)
        check("a read-only folder is refused", model.moveState == .unusable(.readOnly, folder: locked.lastPathComponent))
        model.moveState = .idle

        // Canceled: nothing changes, nothing is left behind
        await model.prepareMove(to: target)
        check("a folder that can be used asks first, with the size", model.pendingMove?.plan.destination.lastPathComponent == "FF7LauncherPlus"
              && (model.pendingMove?.plan.needed ?? 0) > 100_000 && model.pendingMove?.folderName == target.lastPathComponent)
        model.startMove()
        model.cancelMove()
        await model.moveTask?.value
        check("a canceled move says so", model.moveState == .canceled, "\(model.moveState)")
        check("a canceled move leaves the data in use and whole, and nothing in the folder", entries(data) == before && Store.dataState == .standard(Store.standardFolder)
              && ((try? fm.contentsOfDirectory(atPath: target.path)) ?? ["x"]).isEmpty && Store.location.stagingInProgress == nil)

        // The move keeps every file
        await model.prepareMove(to: target)
        model.startMove()
        check("the move runs, with progress, and Play waits", model.isMoving && !model.canPlay)
        await model.moveTask?.value
        let destination = target.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory)
        check("the move is done and says where", model.moveState == .moved(destination.path), "\(model.moveState)")
        check("the new place is kept in the app's settings and is the data folder now", Store.dataState == .chosen(destination) && Store.folder.path == destination.path
              && Store.location.chosenPath == destination.path)
        check("every file, folder and link is in the new place", entries(destination) == before)
        check("the link into FF7 is still a link to the same place, and nothing of FF7 was copied or written",
              (try? fm.destinationOfSymbolicLink(atPath: destination.appending(path: before.first { $0.kind == .link && $0.path.hasSuffix("game/data") }!.path).path)) != nil
                  && !entries(destination).contains { $0.path.contains("ff7_en.exe") && $0.size > 100_000_000 } && listing(of: gameFolder) == gameBefore, "\(entries(destination).filter { $0.path.contains("data") }.prefix(3))")
        check("the old folder is gone only now, the data was reloaded from the new place", !fm.fileExists(atPath: data.path) && model.profiles.count == 1 && model.readyEngine != nil, "\(model.profiles.count)")
        check("no staging folder is left beside it", ((try? fm.contentsOfDirectory(atPath: target.path)) ?? []) == ["FF7LauncherPlus"])
        let played = await play(model)
        check("Play works from the new place", played, "\(model.playNotice as Any) \(model.canPlay) \(model.engine as Any)")

        // Clear
        model.build = .building
        await model.clearStorage()
        check("Clear is refused while a build runs", fm.fileExists(atPath: destination.appending(path: "Catalog").path))
        model.build = .idle
        let kept = ["Mods", "Profiles", "Engine"].flatMap { entries(destination.appending(path: $0)) }
        await model.clearStorage()
        check("Clear removes finished downloads, the catalog cache and the build folder",
              !fm.fileExists(atPath: destination.appending(path: "Downloads/over").path) && !fm.fileExists(atPath: destination.appending(path: "Catalog").path)
                  && !fm.fileExists(atPath: BuildTools.build(in: Store.buildRoot).appending(path: "engine").path), model.clearNote ?? "")
        check("Clear never touches Mods, Profiles, Engine or the saves", ["Mods", "Profiles", "Engine"].flatMap { entries(destination.appending(path: $0)) } == kept)

        // The drive isn't connected: the app says so, waits, and starts nothing over
        let drive = scratch("drive")
        try? SafeRemove.tree(drive)
        let gone = drive.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory)
        try? Store.location.choose(destination)
        Store.defaults.set(gone.path, forKey: "dataFolderPath")
        Store.defaults.removeObject(forKey: "dataFolderBookmark")
        try? SafeRemove.tree(Store.standardFolder)
        await model.reloadData()
        check("a drive that isn't connected is named, and the app waits", model.dataMissing?.path == gone.path && model.profiles.isEmpty && !model.canPlay && model.engine == nil)
        _ = Store.folder
        await model.startGame()
        check("nothing is made in its place, nor an empty data folder anywhere", !fm.fileExists(atPath: drive.path) && !fm.fileExists(atPath: Store.standardFolder.path)
              && Store.folder.path == Store.missingPlaceholder.path)
        await model.tryAgain()
        check("Try Again with the drive still out says so, and still waits", model.dataMissing != nil && model.stillMissing && !fm.fileExists(atPath: drive.path))
        // The drive comes back, with the data on it.
        try? fm.createDirectory(at: drive, withIntermediateDirectories: true)
        try? FileClone.copy(destination, to: gone)
        await model.tryAgain()
        check("Try Again with the drive back loads the data from it", model.dataMissing == nil && model.profiles.count == 1 && model.readyEngine != nil && !model.stillMissing)
        // The player gives up on it: a new folder, after being asked
        try? fm.moveItem(at: gone, to: drive.appending(path: "aside"))
        await model.reloadData()
        check("the data is missing again", model.dataMissing != nil)
        await model.useNewFolder()
        check("Use a New Folder starts the standard folder empty, and forgets the setting; the old data is not deleted",
              model.dataMissing == nil && Store.location.chosenPath == nil && model.profiles.isEmpty && fm.fileExists(atPath: drive.appending(path: "aside/Profiles").path))
        try? SafeRemove.tree(drive)
        try? SafeRemove.tree(destination)
        Store.location.useStandard()
        await model.reloadData()
    }

    /// APP_SELFTEST_MOVE=<folder on another volume>: a real move of about 200 MB of made-up data to it, and it stays there
    /// (the setting too) for APP_SELFTEST_MISSING. With APP_SELFTEST_MOVE_SMALL=1 the folder is too small: the move is refused.
    static func volumeChecks(model: AppModel, folder: String) async {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: folder, isDirectory: true)
        // The checks before this one removed the test data, and the made-up copy of FF7 with it.
        FixtureHome.build()
        let ff7 = scratch("ff7v")
        defer { try? SafeRemove.tree(ff7) }
        let valid = ff7.appending(path: "valid", directoryHint: .isDirectory)
        try? fm.copyItem(at: FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory), to: valid)
        guard await fillData(model: model, game: valid, megabytes: 198) else { check("the data for the volume move is made", false); return }
        let data = Store.folder
        let before = entries(data)
        let sameVolume = (try? data.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject) == (try? target.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject)
        check("the chosen folder is on another volume", !sameVolume, folder)
        await model.prepareMove(to: target)
        if ProcessInfo.processInfo.environment["APP_SELFTEST_MOVE_SMALL"] == "1" {
            if case .notEnoughRoom(let needed, let available, _) = model.moveState {
                check("a disk too small for the data is refused, with how much is needed and free", needed > available && needed > 190_000_000, "\(needed) \(available)")
            } else { check("a disk too small for the data is refused", false, "\(model.moveState)") }
            check("nothing was written to it, and the data stays in use and whole", ((try? fm.contentsOfDirectory(atPath: target.path)) ?? []).filter { !$0.hasPrefix(".") || $0.hasPrefix(".FF7") }.isEmpty
                  && entries(data) == before && Store.dataState == .standard(Store.standardFolder))
            return
        }
        check("the folder can take the data", model.pendingMove != nil, "\(model.moveState)")
        model.startMove()
        await model.moveTask?.value
        let destination = target.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory)
        check("the data moved to the other volume", model.moveState == .moved(destination.path), "\(model.moveState)")
        check("every file, folder and link is there, with the same sizes and link targets", entries(destination) == before)
        check("the old folder is deleted and the app uses the new place", !fm.fileExists(atPath: data.path) && Store.folder.path == destination.path && model.profiles.count == 1)
        check("no staging folder is left", ((try? fm.contentsOfDirectory(atPath: target.path)) ?? []) == ["FF7LauncherPlus"] && Store.location.stagingInProgress == nil)
        check("Play works from the other volume", await play(model))
    }

    /// The run after a drive was ejected (APP_SELFTEST_MISSING=1 with APP_SELFTEST_KEEP_LOCATION=1): the app says so and makes nothing.
    static func missingDriveRun(model: AppModel) async {
        let fm = FileManager.default
        let path = Store.location.chosenPath ?? ""
        check("the setting still points at the drive's folder", !path.isEmpty, path)
        check("the drive isn't connected", !fm.fileExists(atPath: path))
        check("the app knows the data is missing and names the drive", model.dataMissing?.path == path && model.dataMissing?.drive == DataLocation.drive(of: path), "\(String(describing: model.dataMissing))")
        check("nothing was read: no profiles, no game", model.profiles.isEmpty && model.engine == nil && !model.canPlay && model.gameSource == nil)
        check("nothing was made: no empty data folder, nothing at the drive's path", !fm.fileExists(atPath: Store.standardFolder.path) && !fm.fileExists(atPath: path)
              && !fm.fileExists(atPath: "/Volumes/\(DataLocation.drive(of: path) ?? "-")"))
        await model.startGame()
        model.load()
        check("starting again changes nothing", !fm.fileExists(atPath: Store.standardFolder.path) && model.dataMissing != nil)
        if let shots = ProcessInfo.processInfo.environment["LIVE_SHOTS"], let window = WindowShot.mainWindow() {
            model.sidebar = .play
            try? await Task.sleep(for: .seconds(1))
            await WindowShot.capture(window, to: URL(fileURLWithPath: shots).appending(path: "missing-drive.png"))
        }
    }
}