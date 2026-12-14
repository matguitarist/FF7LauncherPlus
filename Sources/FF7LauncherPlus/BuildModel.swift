import AppKit
import FF7LauncherPlusKit
import Foundation
import LogKit
import ProcessKit

/// What the Build Game card shows besides "ready".
nonisolated enum BuildState: Equatable, Sendable {
    case idle
    case building
    /// A rebuild finished (S-021). `waiting`: a game is running, so the new build is used once it has ended.
    case ready(waiting: Bool)
    case canceled
    case failed(BuildFailure)
    /// Apple's Command Line Tools aren't installed.
    case toolsMissing
    case notEnoughSpace(needed: Int64, available: Int64)
}

/// Why a build failed, in words the player can read; the details are in the log.
nonisolated struct BuildFailure: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case patch(String)
        case fetch
        /// The tools couldn’t be downloaded.
        case toolsDownload
        /// A file doesn’t match the recipe.
        case damaged
        case python
        case step(BuildStep)
        case tools
        case rejected
        case copy
        case install
        case busy
        case other
    }

    var kind: Kind
    /// The last lines the tool printed, for the log.
    var detail: String

    init(_ failure: GameBuilder.Failure) {
        detail = failure.summary
        switch failure {
        case .patch(let name): kind = .patch(name)
        case .fetch: kind = .fetch
        case .wrongCommit: kind = .damaged
        case .command(let step, _): kind = .step(step)
        case .tools(.download): kind = .toolsDownload
        case .tools(.damaged): kind = .damaged
        case .tools(.python): kind = .python
        case .tools: kind = .tools
        case .rejected: kind = .rejected
        case .copy, .copyChanged: kind = .copy
        case .install: kind = .install
        case .alreadyBuilding: kind = .busy
        case .notEnoughSpace: kind = .other
        }
    }

    init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }
}

extension BuildStep {
    var title: String {
        switch self {
        case .tools: String(localized: "Getting the build tools")
        case .sources: String(localized: "Fetching the engine")
        case .libraries: String(localized: "Fetching the libraries")
        case .toolkits: String(localized: "Preparing the toolkits")
        case .gameFiles: String(localized: "Reading your game files")
        case .translating: String(localized: "Translating the game’s code")
        case .movies: String(localized: "Building the movie player")
        case .shaders: String(localized: "Building the shaders")
        case .compiling: String(localized: "Building the game")
        case .checking: String(localized: "Checking the result")
        case .saving: String(localized: "Saving the game")
        }
    }
}

extension AppModel {
    /// At launch: the game built for this recipe, when it is there.
    func loadEngine() {
        engine = EngineInfo.load(in: Store.folder, version: BuildRecipe.current.version, exeSHA1: gameSource?.exeSHA1)
        pendingEngine = nil
    }

    var isBuilding: Bool { build == .building }

    /// A game from an older recipe is in use and nothing is being built: Play shows the offer to rebuild (S-021).
    var upgradeAvailable: Bool { build == .idle && EngineUpgrade.isOffered(engine: readyEngine) }

    /// Deletes the games of older recipes once the current recipe's game is the one in use, except those a game still
    /// runs from (they go at the next launch, or when that game has ended). Only folders holding a valid
    /// `engine.json` of ours are touched, with `SafeRemove`.
    @discardableResult
    func removeOldEngines() -> Task<Void, Never> {
        let model = self
        guard let engine, engine.recipeVersion == BuildRecipe.current.version, pendingEngine == nil else { return Task {} }
        let data = Store.folder, version = engine.recipeVersion
        return Task.detached {
            let result = EngineUpgrade.removeObsolete(in: data, keeping: version)
            await MainActor.run {
                for name in result.removed { model.log.post(.info, "Removed the game of the older recipe \(name)", source: "Build") }
                for name in result.waiting { model.log.post(.info, "The game of the older recipe \(name) is running; it is removed later", source: "Build") }
            }
        }
    }

    /// A game has ended: a finished rebuild that waited for it is used now, and older games can go.
    func gameEndedForBuild() {
        if let pending = pendingEngine {
            engine = pending
            pendingEngine = nil
            if build == .ready(waiting: true) { build = .ready(waiting: false) }
        }
        removeOldEngines()
    }
    /// The built game, when it was made from the copy of FF7 the player has chosen now.
    var readyEngine: EngineInfo? {
        guard let engine, let sha = gameSource?.exeSHA1, engine.exeSHA1 == sha else { return nil }
        return engine
    }

    /// A game built from another copy: the player has to build again.
    var engineIsFromAnotherCopy: Bool { engine != nil && readyEngine == nil && gameSource != nil }

    /// 0 to 1, for the bar and the sidebar.
    func buildFraction(now: Date = Date()) -> Double {
        BuildEstimate.fraction(step: buildStep, elapsed: (frozenNow ?? now).timeIntervalSince(buildStepStarted))
    }

    func buildSecondsLeft(now: Date = Date()) -> Double {
        BuildEstimate.secondsLeft(step: buildStep, elapsed: (frozenNow ?? now).timeIntervalSince(buildStepStarted))
    }

    func startBuild() {
        guard !isBuilding, !isMoving, let source = gameSource, savedCopyState == .usable else { return }
        build = .building
        buildStep = .tools
        buildStepStarted = Date()
        buildStartedAt = Date()
        let cancel = Shell.CancelFlag()
        buildCancel = cancel
        // The Mac may not fall asleep while it builds (the display still can).
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Building the game")
        let builder = builderOverride ?? Store.builder
        let folder = URL(fileURLWithPath: source.folderPath, isDirectory: true)
        let sha = source.exeSHA1
        log.post(.info, "Build started (recipe \(builder.recipe.version))", source: "Build")
        announce(BuildStep.tools.title)
        let model = self
        buildTask = Task {
            let result: Result<GameBuilder.Built, any Error>
            do {
                result = .success(try await Task.detached {
                    try await builder.build(copy: folder, expectedSHA1: sha, cancel: cancel, progress: GameBuilder.Progress(
                        step: { step in Task { @MainActor in model.stepBegan(step) } },
                        note: { line in Task { @MainActor in model.log.post(.info, line, source: "Build") } }))
                }.value)
            } catch {
                result = .failure(error)
            }
            model.finishBuild(result)
        }
    }

    private func stepBegan(_ step: BuildStep) {
        guard isBuilding, step != buildStep else { return }
        buildStep = step
        buildStepStarted = Date()
        announce(step.title)
    }

    private func finishBuild(_ result: Result<GameBuilder.Built, any Error>) {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        buildCancel = nil
        buildTask = nil
        switch result {
        case .success(let built):
            let rebuilt = engine != nil
            if rebuilt, isPlaying {
                // The game that runs keeps its build; the new one is used once it has ended.
                pendingEngine = built.engine
                build = .ready(waiting: true)
            } else {
                engine = built.engine
                build = rebuilt ? .ready(waiting: false) : .idle
            }
            log.post(.info, "Build finished in \(Int(built.seconds)) s", source: "Build")
            announce(String(localized: "Ready to play"))
            removeOldEngines()
        case .failure(let error):
            if error is CancellationError {
                build = .canceled
                log.post(.info, "Build canceled", source: "Build")
                return
            }
            let failure = error as? GameBuilder.Failure
            switch failure {
            case .tools(.missingCommandLineTools)?:
                build = .toolsMissing
            case .notEnoughSpace(_, let needed, let available)?:
                build = .notEnoughSpace(needed: needed, available: available)
            case let failure?:
                build = .failed(BuildFailure(failure))
            case nil:
                build = .failed(BuildFailure(kind: .other, detail: "\(error)"))
            }
            log.post(.error, "Build failed: \(failure?.summary ?? "\(error)")", source: "Build")
        }
    }

    /// Stops the build: the whole process group of every script goes with it.
    func cancelBuild() {
        buildCancel?.cancel()
        buildTask?.cancel()
    }

    /// Waits for the build to end (after `cancelBuild`).
    func waitForBuild() async { await buildTask?.value }

    func installCommandLineTools() {
        Task.detached { CommandLineTools.install() }
    }

    /// Reads the end of the build log for the sheet.
    func buildLogText() -> String {
        BuildLog.tail(of: BuildLog.url(in: Store.folder))
    }

    /// VoiceOver reads the step when it changes.
    func announce(_ text: String) {
        guard let element = NSApp?.mainWindow ?? NSApp?.windows.first else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
