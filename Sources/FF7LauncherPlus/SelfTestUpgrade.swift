import AppTestKit
import FF7LauncherPlusKit
import Foundation
import ProcessKit

extension SelfTest {
    /// S-021: with an older game, Play works and the card offers the new one; a failed or canceled rebuild leaves Play as
    /// it was; a finished rebuild waits for a running game and the older game goes after it. Fake tools, no network.
    static func upgradeChecks(model: AppModel) async {
        let fm = FileManager.default
        let valid = FixtureHome.chosen.appending(path: "valid", directoryHint: .isDirectory)
        model.forgetCopy()
        await model.choose(valid)
        guard let source = model.gameSource, let sha = source.exeSHA1 else { check("a copy for the rebuild checks", false); return }
        try? fm.removeItem(at: Store.folder.appending(path: "Engine"))
        let olderVersion = "2025.1.1.1"
        guard let older = try? fakeEngine(sha: sha, version: olderVersion) else { check("an older game is made", false); return }
        model.loadEngine()
        let olderApp = EngineInfo.app(in: Store.folder, version: olderVersion)
        let currentFolder = EngineInfo.folder(in: Store.folder, version: BuildRecipe.current.version)
        check("an older game is the one in use", model.engine == older && model.readyEngine == older, "\(String(describing: model.engine))")
        check("the card offers the new build", model.upgradeAvailable && model.build == .idle)
        let playable = model.canPlay
        let playedOlder = await play(model)
        check("Play works with the older game", playable && playedOlder)

        var builder = Store.builder
        builder.freeSpace = { _ in 100 * GameBuilder.gigabyte }
        func untouched() -> Bool {
            model.engine == older && model.readyEngine == older && model.canPlay && fm.fileExists(atPath: olderApp.path)
                && !fm.fileExists(atPath: currentFolder.path)
        }

        // A rebuild that fails
        builder.prepareTools = { _, _ in throw BuildToolsError.download("cmake", "offline") }
        model.builderOverride = builder
        model.startBuild()
        check("Rebuild starts the build", model.isBuilding)
        await model.waitForBuild()
        check("a failed rebuild says so", { if case .failed = model.build { true } else { false } }(), "\(model.build)")
        check("a failed rebuild leaves the older game and Play as they were", untouched())
        check("Play works after a failed rebuild", await play(model))

        // A rebuild that is canceled, with Play working while it runs
        builder.prepareTools = { cancel, _ in
            while !cancel.isCancelled { try await Task.sleep(for: .milliseconds(50)) }
            throw CancellationError()
        }
        model.builderOverride = builder
        model.startBuild()
        check("a second rebuild starts", model.isBuilding)
        let whileBuilding = model.canPlay && model.isBuilding
        let playedWhileBuilding = await play(model)
        check("Play works while a rebuild runs", whileBuilding && playedWhileBuilding && model.isBuilding)
        model.cancelBuild()
        await model.waitForBuild()
        check("a canceled rebuild says so", model.build == .canceled, "\(model.build)")
        check("a canceled rebuild leaves the older game and Play as they were", untouched())
        check("Play works after a canceled rebuild", await play(model))

        // A finished rebuild waits for a game that runs, then takes over and the older game goes
        guard let newer = try? fakeEngine(sha: sha) else { check("the new game is made", false); return }
        model.builderOverride = nil
        model.build = .idle
        await model.play()
        check("a game runs from the older build", { if case .playing = model.playState { true } else { false } }())
        model.pendingEngine = newer
        model.build = .ready(waiting: true)
        check("the older game stays in use while it runs", model.engine == older && model.pendingEngine == newer)
        await model.stopGame()
        _ = await wait { model.playState == .idle }
        await model.removeOldEngines().value
        check("the new game takes over once the game has ended", model.engine == newer && model.pendingEngine == nil && model.build == .ready(waiting: false))
        check("then the older game is deleted and the new one stays", !fm.fileExists(atPath: olderApp.deletingLastPathComponent().path)
              && EngineInfo.load(in: Store.folder, version: BuildRecipe.current.version) == newer)
        check("no upgrade is offered for the current game", !model.upgradeAvailable)
        model.build = .idle
        check("Play works with the new game", await play(model))
        // A newer game than the recipe (the app was downgraded) gets no offer and is not deleted
        if let ahead = try? fakeEngine(sha: sha, version: "2099.1.1.1") {
            check("a game from a newer recipe gets no offer", !EngineUpgrade.isOffered(engine: ahead))
            await model.removeOldEngines().value
            check("and is not deleted", fm.fileExists(atPath: EngineInfo.app(in: Store.folder, version: "2099.1.1.1").path))
            try? SafeRemove.tree(EngineInfo.folder(in: Store.folder, version: "2099.1.1.1"))
        }
        model.profiles = []
        try? Store.profilesFile.remove()
    }
}
