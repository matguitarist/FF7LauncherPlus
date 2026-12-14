import AppKit
import FF7LauncherPlusKit
import Foundation
import ProcessKit

/// Where Play is.
nonisolated enum PlayState: Equatable, Sendable {
    case idle
    /// Preparing the profile's folder and starting the game.
    case starting
    case playing(since: Date)
    case stopping
}

/// What the Play page says besides the state.
nonisolated enum PlayNotice: Equatable, Sendable {
    /// Your copy (or its drive) isn't there.
    case copyMissing(String)
    case stoppedUnexpectedly(RunEnding.Reason)
    case engineMissing
    case copyChanged
    case couldNotPrepare(String)
    case couldNotStart(String)
    /// The backup before Play failed: the game was not started. Play Anyway starts it without one.
    case backupFailed(String)
}

extension AppModel {
    /// What the page shows before the first Play has made the default profile.
    var shownProfile: Profile {
        currentProfile ?? Profile(name: String(localized: "My Game"), gameLanguage: Self.defaultLanguage(for: gameSource))
    }

    var isPlaying: Bool { playState != .idle }

    /// Ready to start: a copy, a game built from it, and nothing running.
    var canPlay: Bool { playState == .idle && readyEngine != nil && savedCopyState == .usable && !isBuilding }

    /// The Mac's language when the copy has it, else English.
    static func defaultLanguage(for source: GameSource?, preferred: [String] = Locale.preferredLanguages) -> Profile.GameLanguage {
        guard let code = preferred.first.flatMap({ Locale.Language(identifier: $0).languageCode?.identifier }),
              let language = Profile.GameLanguage(rawValue: code),
              source?.languages.contains(language) == true else { return .en }
        return language
    }

    /// At launch: the profiles, and a game still running from before.
    func startPlay() {
        do {
            profiles = try Store.profilesFile.load(setAsideDamaged: true) ?? []
        } catch {
            log.post(.warning, "The profiles could not be read: \(error.localizedDescription)", source: "Play")
        }
        loadState()
        recoverPlayTime()
        if gameSource != nil { ensureProfile() }
        guard let running = EngineLaunch.runningGames(in: Store.folder).first else { return }
        runRecord = running.record
        playState = .playing(since: running.record.launched)
        log.post(.info, "FF7 was already running (process \(running.record.identity.pid)); watching it", source: "Play")
        watch(running.record, home: running.home)
    }

    func saveProfiles() {
        do { try Store.profilesFile.save(profiles) } catch {
            log.post(.error, "Could not save the profiles: \(error.localizedDescription)", source: "Play")
        }
    }

    /// The first Play makes "My Game".
    @discardableResult
    func ensureProfile() -> Profile {
        if let profile = currentProfile { return profile }
        let profile = Profile(name: String(localized: "My Game"), gameLanguage: Self.defaultLanguage(for: gameSource))
        profiles = [profile]
        selectedProfileID = profile.id
        saveProfiles()
        saveState()
        log.post(.info, "Made the profile “\(profile.name)” (\(profile.gameLanguage.rawValue))", source: "Play")
        return profile
    }

    /// Play (⌘R). One game at a time: asked again while one runs, it does nothing.
    func play(backUpFirst: Bool = true) async {
        guard playState == .idle else {
            log.post(.info, "Play refused: a game is already running", source: "Play")
            return
        }
        guard canPlay, let source = gameSource, let engine = readyEngine else { return }
        playState = .starting
        playNotice = nil
        // A game from another launcher session counts too.
        if let running = EngineLaunch.runningGames(in: Store.folder).first {
            runRecord = running.record
            playState = .playing(since: running.record.launched)
            log.post(.info, "Play refused: FF7 is already running (process \(running.record.identity.pid))", source: "Play")
            watch(running.record, home: running.home)
            return
        }
        if let problem = EngineLaunch.problem(with: source) {
            playState = .idle
            playNotice = .copyMissing(source.folderPath)
            log.post(.warning, problem.summary, source: "Play")
            return
        }
        let profile = ensureProfile()
        startingProfileID = profile.id
        if backUpFirst, let failure = await backUpBeforePlay(profile) {
            playState = .idle
            startingProfileID = nil
            playNotice = .backupFailed(failure)
            log.post(.error, "The saves of “\(profile.name)” could not be backed up; Play stopped: \(failure)", source: "Play")
            return
        }
        let app = EngineInfo.app(in: Store.folder, version: engine.recipeVersion)
        let data = Store.folder
        let test = Store.isOverridden ? testEnvironment : [:]
        let prepared: Result<EngineLaunch.Prepared, EngineLaunch.Failure> = await Task.detached {
            do throws(EngineLaunch.Failure) { return .success(try EngineLaunch.prepare(engineApp: app, engine: engine, source: source, profile: profile, data: data, test: test)) }
            catch { return .failure(error) }
        }.value
        switch prepared {
        case .failure(let failure):
            playState = .idle
            startingProfileID = nil
            switch failure {
            case .installMissing, .dataMissing: playNotice = .copyMissing(source.folderPath)
            case .engineMissing: playNotice = .engineMissing
            case .copyChanged: playNotice = .copyChanged
            case .dataIsNotALink, .write: playNotice = .couldNotPrepare(failure.summary)
            }
            log.post(.error, failure.summary, source: "Play")
        case .success(let launch):
            for note in launch.notes { log.post(.warning, note, source: "Mods") }
            start(launch, profile: profile)
        }
    }

    private func start(_ launch: EngineLaunch.Prepared, profile: Profile) {
        let model = self
        do {
            // The previous run's log stays as ff7.prev.log (the game moves it itself).
            let record = try EngineLaunch.start(launch, profile: profile) { output in
                let status: Int32? = output.signal == nil ? output.status : nil
                let signal = output.signal
                Task { @MainActor in model.gameEnded(status: status, signal: signal) }
            }
            runRecord = record
            playState = .playing(since: record.launched)
            log.post(.info, "Started FF7 for “\(profile.name)” (process \(record.identity.pid))\(profile.fullScreen ? ", full screen" : "")", source: "Play")
        } catch {
            playState = .idle
            startingProfileID = nil
            playNotice = .couldNotStart("\(error)")
            log.post(.error, "FF7 could not be started: \(error)", source: "Play")
        }
    }

    /// Waits for a game we didn't start in this session: its record is checked every second, and the process must still
    /// be the one recorded.
    private func watch(_ record: RunRecord, home: URL) {
        watcher?.cancel()
        let model = self
        watcher = Task.detached {
            while !Task.isCancelled, record.identity.isRunning { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled else { return }
            await MainActor.run { model.gameEnded(status: nil, signal: nil) }
        }
    }

    /// Stop asks first (Stop in the Game menu and on the page), then ends the game we started and only it.
    func stopGame() async {
        guard var record = runRecord, case .playing = playState else { return }
        playState = .stopping
        record.stopRequested = record.identity.isRunning
        runRecord = record
        log.post(.info, "Stopping FF7 (process \(record.identity.pid))", source: "Play")
        let home = EngineLaunch.home(for: profiles.first { $0.id == record.profileID } ?? shownProfile, in: Store.folder)
        let timing = stopTiming
        let ended = await GameStop.stop(record, home: home, timing: timing)
        if !ended { log.post(.error, "FF7 did not end after SIGKILL", source: "Play") }
    }

    func gameEnded(status: Int32?, signal: Int32?) {
        guard let record = runRecord, playState != .idle else { return }
        watcher?.cancel()
        watcher = nil
        let profile = profiles.first { $0.id == record.profileID }
        let home = EngineLaunch.home(for: profile ?? shownProfile, in: Store.folder)
        let seconds = record.playSeconds()
        let ending = RunEnding.classify(status: status, signal: signal, stopRequested: record.stopRequested,
                                        seconds: Date().timeIntervalSince(record.launched),
                                        log: RunEnding.logTail(EngineLaunch.log(in: home)))
        RunRecord.remove(in: home)
        runRecord = nil
        playState = .idle
        startingProfileID = nil
        if let index = profiles.firstIndex(where: { $0.id == record.profileID }) {
            profiles[index].playTime += seconds
            profiles[index].lastPlayed = Date()
            saveProfiles()
        }
        let how = status.map { "status \($0)" } ?? signal.map { "signal \($0)" } ?? "ended while the launcher was closed"
        switch ending {
        case .normal:
            log.post(.info, "FF7 ended (\(how)) after \(Int(seconds)) s of play", source: "Play")
        case .stopped:
            log.post(.info, "FF7 was stopped (\(how)) after \(Int(seconds)) s of play", source: "Play")
        case .unexpected(let reason):
            playNotice = .stoppedUnexpectedly(reason)
            log.post(.error, "FF7 stopped unexpectedly (\(how), \(reason)) after \(Int(seconds)) s of play", source: "Play")
        }
    }

    /// The log of the game's last run, for the sheet.
    var gameLogURL: URL { EngineLaunch.log(in: EngineLaunch.home(for: shownProfile, in: Store.folder)) }
}
