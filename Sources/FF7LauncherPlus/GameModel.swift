import FF7LauncherPlusKit
import FileKit
import Foundation
import LogKit
import SteamKit

/// A copy the finder found, and what the check says about it.
nonisolated struct FoundCopy: Identifiable, Sendable, Hashable {
    var candidate: GameFinder.Candidate
    var result: Result<GameCopy, GameProblem>

    var id: String { candidate.id }
    var copy: GameCopy? { if case .success(let copy) = result { copy } else { nil } }
    var problem: GameProblem? { if case .failure(let problem) = result { problem } else { nil } }
}

/// What a saved copy is like now.
nonisolated enum SavedCopyState: Equatable, Sendable {
    case usable
    /// The folder is gone (moved, deleted, a drive that isn't connected).
    case missing
    case problem(GameProblem)
}

/// A folder the player chose or dropped that can't be used.
nonisolated struct ChosenProblem: Equatable, Sendable {
    var problem: GameProblem
    var folderName: String
}

extension AppModel {
    /// At launch: loads the saved copy and checks it is still there; with none saved, looks for copies.
    func startGame() async {
        guard !dataState.isMissing else { return }
        do {
            gameSource = try Store.gameSourceFile.load(setAsideDamaged: true)
        } catch {
            log.post(.warning, "The saved copy of FF7 could not be read: \(error.localizedDescription)", source: "Game")
        }
        if let source = gameSource {
            savedCopyState = await Task.detached { Self.state(of: source) }.value
            if savedCopyState != .usable { log.post(.warning, "The saved copy of FF7 is not usable: \(String(describing: savedCopyState))", source: "Game") }
        }
        loadEngine()
        startPlay()
        // Older games that a game was running from last time go now, if it has ended.
        removeOldEngines()
        await findCopies()
    }

    nonisolated static func state(of source: GameSource) -> SavedCopyState {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.folderPath, isDirectory: &isDir), isDir.boolValue else { return .missing }
        switch GameCheck.check(URL(fileURLWithPath: source.folderPath, isDirectory: true)) {
        case .success: return .usable
        case .failure(let problem): return .problem(problem)
        }
    }

    /// Looks in Steam and the CrossOver bottles, then checks each copy, off the main thread. "Looking" shows after half a second.
    func findCopies() async {
        isLooking = true
        showsLooking = false
        let delay = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if isLooking { showsLooking = true }
        }
        let finder = Store.finder
        let found = await Task.detached(priority: .userInitiated) {
            finder.find().map { FoundCopy(candidate: $0, result: GameCheck.check($0.folder)) }
        }.value
        delay.cancel()
        copies = found
        selectedCopy = found.first { $0.copy != nil }?.id
        isLooking = false
        showsLooking = false
        log.post(.info, "Looked for FF7: \(found.count) found", source: "Game")
    }

    func useCopy(_ found: FoundCopy) {
        guard let copy = found.copy else { return }
        save(copy, found: found.candidate.found)
    }

    /// Checks the folder (or the folder a dropped file is in) and keeps it when it is a usable copy.
    func choose(_ url: URL) async {
        isChecking = true
        chosenProblem = nil
        let result = await Task.detached(priority: .userInitiated) { Self.checkPicked(url) }.value
        isChecking = false
        switch result {
        case .success(let copy):
            save(copy, found: .chosen)
        case .failure(let problem):
            chosenProblem = ChosenProblem(problem: problem, folderName: url.lastPathComponent)
            log.post(.info, "The folder \(url.lastPathComponent) is not usable: \(problem)", source: "Game")
        }
    }

    nonisolated static func checkPicked(_ url: URL) -> Result<GameCopy, GameProblem> {
        var isDir: ObjCBool = false
        let folder = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            ? url.deletingLastPathComponent() : url
        return GameCheck.check(folder)
    }

    private func save(_ copy: GameCopy, found: GameSource.Found) {
        let source = GameSource(folderPath: copy.folder.path, found: found, exeSHA1: copy.exeSHA1, checked: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), languages: copy.languages)
        do {
            try Store.gameSourceFile.save(source)
        } catch {
            log.post(.error, "Could not save the copy of FF7: \(error.localizedDescription)", source: "Game")
        }
        gameSource = source
        savedCopyState = .usable
        chosenProblem = nil
        isChanging = false
        loadEngine()
        ensureProfile()
        log.post(.info, "Using the copy of FF7 in \(copy.folder.path)", source: "Game")
    }

    /// Forgets the copy (for snapshots and the self-test): no file, no choice.
    func forgetCopy() {
        try? Store.gameSourceFile.remove()
        gameSource = nil
        savedCopyState = .usable
        chosenProblem = nil
        isChanging = false
        isChecking = false
    }
}

/// A fake home with a Steam copy and a CrossOver bottle copy of FF7, and folders to choose, for snapshots and the
/// self-test. Everything is in the test data folder in /tmp.
nonisolated enum FixtureHome {
    /// Folders for choosing, beside the fake home.
    static var chosen: URL { Store.folder.appending(path: "fixture-chosen", directoryHint: .isDirectory) }

    @discardableResult
    static func build() -> Bool {
        guard Store.isOverridden else { return false }
        do {
            let home = Store.fixtureHome
            try? FileManager.default.removeItem(at: home)
            let name = "FINAL FANTASY VII Steam Edition"
            let steam = try SteamFixture(root: Steam.defaultRoot(home: home))
            try FF7Fixture.install(at: steam.install(appID: GameFinder.appID, name: "FINAL FANTASY VII", installDir: name, macApp: false),
                                   languages: [.en, .fr, .de, .es])
            let bottle = home.appending(path: "Library/Application Support/CrossOver/Bottles/Steam/drive_c/Program Files (x86)/Steam")
            let inBottle = try SteamFixture(root: bottle)
            try FF7Fixture.install(at: inBottle.install(appID: GameFinder.appID, name: "FINAL FANTASY VII", installDir: name, macApp: false))
            try? FileManager.default.removeItem(at: chosen)
            try FF7Fixture.install(at: chosen.appending(path: "valid/" + name), languages: [.en, .fr])
            try FF7Fixture.install(at: chosen.appending(path: "old"), variant: .oldRelease)
            try FF7Fixture.install(at: chosen.appending(path: "gap"), variant: .missingData)
            return true
        } catch {
            return false
        }
    }
}
