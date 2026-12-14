import Darwin
import Foundation
import ProcessKit
import Synchronization

/// Builds the game on this Mac from the player's copy of FF7 (S-004): the engine at its pinned commit, our patches,
/// the engine's own scripts with our tools, then checks the result and keeps it in `<data>/Engine/<version>/`.
///
/// Folders: `work` is `<Caches>/Build`, with `engine/` (the clone and everything the build makes in it, 6 GB), `tree.json`
/// (the recipe fingerprint the tree was made for) and `.lock`. The tree stays after a failure or a cancel and a retry
/// continues in it when the fingerprint still matches; a good build deletes it.
public struct GameBuilder: Sendable {
    public typealias Note = @Sendable (String) -> Void

    public enum Volume: Sendable, Equatable { case build, data }

    /// Why a built game is not accepted.
    public enum Rejection: Error, Equatable, Sendable {
        case noExecutable
        case notArm64(String)
        case linksOutside([String])
        case missingFFNx(String)
        /// `ff7_en.sha1` isn't the SHA-1 of the chosen copy's exe.
        case wrongSHA1(found: String)
        /// The executable is older than the tree: not made by this build.
        case notFromThisTree
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The copy of FF7 can't be used any more.
        case copy(GameProblem)
        /// The copy's exe is not the one the player chose.
        case copyChanged
        case notEnoughSpace(Volume, needed: Int64, available: Int64)
        case tools(BuildToolsError)
        case alreadyBuilding
        /// A patch doesn't apply to the pinned sources.
        case patch(String)
        /// git couldn't fetch the engine.
        case fetch(String)
        case wrongCommit
        /// A script failed in this step; its last lines.
        case command(BuildStep, String)
        case rejected(Rejection)
        case install(String)

        public var summary: String {
            switch self {
            case .copy(let problem): "The copy of FF7 can't be used: \(problem)"
            case .copyChanged: "The copy of FF7 changed since you chose it"
            case .notEnoughSpace(let volume, let needed, let available):
                "Not enough space on the \(volume == .build ? "build" : "data") volume: \(needed) bytes needed, \(available) free"
            case .tools(let error): error.summary
            case .alreadyBuilding: "Another build is running"
            case .patch(let name): "The patch \(name) does not apply to the engine"
            case .fetch(let text): "Could not fetch the engine: \(text)"
            case .wrongCommit: "The engine is not at the commit the recipe pins"
            case .command(let step, let text): "The build stopped in \(step): \(text)"
            case .rejected(let rejection): "The built game was not accepted: \(rejection)"
            case .install(let text): "Could not save the game: \(text)"
            }
        }
    }

    public struct Progress: Sendable {
        /// A new step began.
        public var step: @Sendable (BuildStep) -> Void
        /// A line worth keeping in the app's log: our own steps, build_mac.sh's headings, patches. Never raw output.
        public var note: Note

        public init(step: @escaping @Sendable (BuildStep) -> Void = { _ in }, note: @escaping Note = { _ in }) {
            self.step = step
            self.note = note
        }
    }

    public struct Built: Sendable, Equatable {
        public var engine: EngineInfo
        public var app: URL
        public var seconds: Double
    }

    public static let gigabyte: Int64 = 1_000_000_000
    public static let executableName = "GJ Materia"

    public var recipe: BuildRecipe
    /// The folder of our patch files (`Contents/Resources/engine-patches` in the app).
    public var patches: URL
    /// `<Caches>/Build`.
    public var work: URL
    /// The data folder: `Engine/` and `Logs/` are in it.
    public var data: URL
    public var requiredBuildBytes: Int64 = 15 * GameBuilder.gigabyte
    public var requiredDataBytes: Int64 = GameBuilder.gigabyte
    /// Gets the tools (the real one is `BuildTools.prepare`).
    public var prepareTools: @Sendable (Shell.CancelFlag, @escaping Note) async throws -> Toolchain
    /// Free bytes for important use on the volume holding the folder.
    public var freeSpace: @Sendable (URL) -> Int64?

    public init(recipe: BuildRecipe = .current, patches: URL, work: URL, data: URL,
                prepareTools: @escaping @Sendable (Shell.CancelFlag, @escaping Note) async throws -> Toolchain,
                freeSpace: @escaping @Sendable (URL) -> Int64? = GameBuilder.availableBytes) {
        self.recipe = recipe
        self.patches = patches
        self.work = work
        self.data = data
        self.prepareTools = prepareTools
        self.freeSpace = freeSpace
    }

    /// The real tools: Command Line Tools, then `BuildTools.prepare` into `<root>/Tools`.
    public static func standard(root: URL, patches: URL, data: URL, recipe: BuildRecipe = .current) -> GameBuilder {
        GameBuilder(recipe: recipe, patches: patches, work: BuildTools.build(in: root), data: data, prepareTools: { cancel, note in
            guard let clt = try? CommandLineTools.find() else { throw Failure.tools(.missingCommandLineTools) }
            do {
                return try await BuildTools.prepare(recipe: recipe, clt: clt, folder: BuildTools.tools(in: root), cancel: cancel, log: note)
            } catch let error as BuildToolsError {
                throw Failure.tools(error)
            }
        })
    }

    public var tree: URL { work.appending(path: "engine", directoryHint: .isDirectory) }

    /// Deletes the build's sources and their state (the build folder), for Clear in Settings. Refused with
    /// `Failure.alreadyBuilding` while a build holds the lock. Links in it are removed as links.
    public static func clearTree(work: URL) throws {
        guard FileManager.default.fileExists(atPath: work.path) else { return }
        guard let lock = BuildLock(folder: work) else { throw Failure.alreadyBuilding }
        defer { lock.release() }
        try SafeRemove.tree(work.appending(path: "engine", directoryHint: .isDirectory))
        try? FileManager.default.removeItem(at: work.appending(path: "tree.json"))
    }
    var stateFile: URL { work.appending(path: "tree.json") }
    var app: URL { tree.appending(path: "build/macos/\(EngineInfo.appName)", directoryHint: .isDirectory) }

    public static func availableBytes(at url: URL) -> Int64? {
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder = folder.deletingLastPathComponent() }
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    struct TreeState: Codable, Equatable {
        var fingerprint: String
        var commit: String
        var created: Date
    }

    func readState() -> TreeState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: stateFile)).flatMap { try? decoder.decode(TreeState.self, from: $0) }
    }

    func writeState(_ state: TreeState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: stateFile)
    }

    // MARK: Build

    /// Runs every step. `folder` is the player's install folder (only read); `expectedSHA1` the exe they chose.
    /// Throws `CancellationError` when `cancel` is set, with no child left running.
    public func build(copy folder: URL, expectedSHA1: String?, cancel: Shell.CancelFlag = Shell.CancelFlag(),
                      progress: Progress = Progress()) async throws -> Built {
        let started = Date()
        let fm = FileManager.default
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        guard let lock = BuildLock(folder: work) else { throw Failure.alreadyBuilding }
        defer { lock.release() }
        let log = BuildLog(data: data)
        defer { log.close() }
        let note: Note = { line in
            log.write("[app] " + line)
            progress.note(line)
        }
        do {
            let built = try await run(folder: folder, expectedSHA1: expectedSHA1, cancel: cancel, progress: progress, log: log, note: note)
            return Built(engine: built.engine, app: built.app, seconds: Date().timeIntervalSince(started))
        } catch is CancellationError {
            log.write("[app] canceled")
            throw CancellationError()
        } catch {
            log.write("[app] failed: \((error as? Failure)?.summary ?? "\(error)")")
            throw error
        }
    }

    private func run(folder: URL, expectedSHA1: String?, cancel: Shell.CancelFlag, progress: Progress, log: BuildLog, note: @escaping Note) async throws
        -> (engine: EngineInfo, app: URL) {
        note("Recipe \(recipe.version)")
        let copy: GameCopy
        switch GameCheck.check(folder) {
        case .success(let value): copy = value
        case .failure(let problem): throw Failure.copy(problem)
        }
        if let expectedSHA1, expectedSHA1 != copy.exeSHA1 { throw Failure.copyChanged }
        try checkSpace()

        let reporter = StepReporter(progress.step)
        func begin(_ step: BuildStep) throws {
            if cancel.isCancelled { throw CancellationError() }
            note("Step: \(step)")
            reporter.send(step)
        }

        try begin(.tools)
        let tools: Toolchain
        do {
            tools = try await prepareTools(cancel, { log.write("[tools] " + $0) })
        } catch let error as BuildToolsError {
            throw Failure.tools(error)
        }
        if cancel.isCancelled { throw CancellationError() }

        let fingerprint = try recipe.fingerprint(patchesFolder: patches)
        let context = Context(tools: tools, cancel: cancel, log: log, note: note)

        try begin(.sources)
        try await prepareTree(fingerprint: fingerprint, context: context)
        for patch in recipe.patches where patch.stage == .afterClone { try await apply(patch, context) }

        try begin(.libraries)
        try await script(.libraries, ["bash", "tools/fetch_deps_mac.sh"], context)

        try begin(.toolkits)
        try await setUpToolkits(context)

        try begin(.gameFiles)
        try await script(.gameFiles, ["bash", "tools/build_mac.sh", copy.folder.path], context) { line in
            if let step = BuildOutput.step(of: line) {
                note("build_mac.sh: " + BuildOutput.plain(line))
                reporter.send(step)
            } else if BuildOutput.stage(of: line) != nil {
                note("build_mac.sh: " + BuildOutput.plain(line))
            }
        }

        try begin(.checking)
        let state = readState()
        if let rejection = Self.accept(app: app, expectedSHA1: copy.exeSHA1, treeCreated: state?.created) { throw Failure.rejected(rejection) }
        note("The built game passed the checks")

        try begin(.saving)
        let engine = EngineInfo(recipeVersion: recipe.version, exeSHA1: copy.exeSHA1, built: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))
        let installed: URL
        do {
            installed = try Self.install(app: app, engine: engine, in: data)
        } catch {
            throw Failure.install("\(error)")
        }
        note("Saved the game in \(EngineInfo.folder(in: data, version: recipe.version).path)")
        // Only now: the last good game is in place.
        try? SafeRemove.tree(tree)
        try? FileManager.default.removeItem(at: stateFile)
        note("Removed the build folder")
        return (engine, installed)
    }

    func checkSpace() throws {
        if let free = freeSpace(work), free < requiredBuildBytes {
            throw Failure.notEnoughSpace(.build, needed: requiredBuildBytes, available: free)
        }
        if let free = freeSpace(data), free < requiredDataBytes {
            throw Failure.notEnoughSpace(.data, needed: requiredDataBytes, available: free)
        }
    }

    // MARK: Running things

    struct Context: Sendable {
        var tools: Toolchain
        var cancel: Shell.CancelFlag
        var log: BuildLog
        var note: Note
    }

    /// Runs a command in the tree (or `directory`) under the build's environment. Every line goes to the log file,
    /// `onLine` sees them too; a failure keeps the last lines.
    @discardableResult
    func script(_ step: BuildStep, _ command: [String], _ context: Context, directory: URL? = nil,
                onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let tail = TailLines(keep: 8)
        let executable = command[0] == "bash" ? "/bin/bash" : command[0]
        let output = try await Shell.run(executable, Array(command.dropFirst()), options: context.tools.options(
            directory: directory ?? tree, cancel: context.cancel, timeout: .seconds(7200), onLine: { raw in
                context.log.write(raw)
                tail.add(BuildOutput.plain(raw))
                onLine?(raw)
            }))
        if output.cancelled || context.cancel.isCancelled { throw CancellationError() }
        guard output.succeeded else { throw Failure.command(step, tail.lines.joined(separator: "\n")) }
        return output.text
    }

    func git(_ arguments: [String], in directory: URL, _ context: Context) async throws {
        try await script(.sources, ["/usr/bin/git"] + arguments, context, directory: directory)
    }

    // MARK: Tree and patches

    /// The clone at the pinned commit: kept when its fingerprint is this recipe's, started over otherwise.
    func prepareTree(fingerprint: String, context: Context) async throws {
        let fm = FileManager.default
        let state = readState()
        let hasRepository = fm.fileExists(atPath: tree.appending(path: ".git").path)
        if let state, state.fingerprint == fingerprint, state.commit == recipe.commit, hasRepository {
            context.note("Continuing in the build folder from before")
            return
        }
        if fm.fileExists(atPath: tree.path) {
            context.note("Starting the build folder over")
            try? SafeRemove.tree(tree)
        }
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        try? fm.removeItem(at: stateFile)
        do {
            try await git(["init", "-q"], in: tree, context)
            try await git(["fetch", "-q", "--depth", "1", recipe.repository.absoluteString, recipe.commit], in: tree, context)
            try await git(["-c", "advice.detachedHead=false", "checkout", "-q", "FETCH_HEAD"], in: tree, context)
        } catch Failure.command(_, let text) {
            throw Failure.fetch(text)
        }
        let head = try await script(.sources, ["/usr/bin/git", "rev-parse", "HEAD"], context, directory: tree)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard head == recipe.commit else { throw Failure.wrongCommit }
        try writeState(TreeState(fingerprint: fingerprint, commit: recipe.commit, created: Date()))
        context.note("Fetched the engine at \(recipe.commit.prefix(10))")
    }

    public enum PatchStatus: Equatable, Sendable { case applied, applicable, broken }

    func directory(for patch: BuildRecipe.Patch) -> URL {
        patch.target == .ffnx ? tree.appending(path: "external/FFNx", directoryHint: .isDirectory) : tree
    }

    /// Whether a patch is already in, can go in, or can't.
    func status(of patch: BuildRecipe.Patch, _ context: Context) async -> PatchStatus {
        let file = patches.appending(path: patch.file).path
        let folder = directory(for: patch)
        if (try? await git(["apply", "--reverse", "--check", file], in: folder, context)) != nil { return .applied }
        if (try? await git(["apply", "--check", file], in: folder, context)) != nil { return .applicable }
        return .broken
    }

    /// Applies a patch once: one already in is left alone, one that doesn't apply stops the build and is named.
    func apply(_ patch: BuildRecipe.Patch, _ context: Context) async throws {
        switch await status(of: patch, context) {
        case .applied:
            context.note("Patch \(patch.name) is already applied")
        case .applicable:
            do {
                try await git(["apply", patches.appending(path: patch.file).path], in: directory(for: patch), context)
            } catch {
                if context.cancel.isCancelled { throw CancellationError() }
                throw Failure.patch(patch.name)
            }
            context.note("Applied patch \(patch.name)")
        case .broken:
            if context.cancel.isCancelled { throw CancellationError() }
            throw Failure.patch(patch.name)
        }
    }

    /// setup_mac.sh (which resets external/FFNx), our patch there, and the marker build_mac.sh looks for: with the right
    /// one it doesn't run the setup again, which would undo the patch.
    func setUpToolkits(_ context: Context) async throws {
        let key = try await script(.toolkits, ["/bin/bash", "-c", "cat tools/setup_mac.sh patches/*/*.patch tools/ffnx_edit_mac.py 2>/dev/null | shasum | cut -c1-16"], context)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = tree.appending(path: "external/.setup-mac-done")
        let done = FileManager.default.fileExists(atPath: tree.appending(path: "external/FFNx/.git").path)
            && (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == key
        if done {
            context.note("The toolkits are already set up")
        } else {
            try await script(.toolkits, ["bash", "tools/setup_mac.sh"], context)
        }
        for patch in recipe.patches where patch.stage == .afterSetup { try await apply(patch, context) }
        try Data((key + "\n").utf8).write(to: marker)
    }

    // MARK: Accepting the result

    /// The libraries a program loads from `otool -L` that aren't in /usr/lib or /System.
    public static func outsideLibraries(otool output: String) -> [String] {
        output.split(separator: "\n").dropFirst().compactMap { line in
            let path = line.trimmingCharacters(in: .whitespaces).components(separatedBy: " (").first ?? ""
            return path.isEmpty || path.hasPrefix("/usr/lib/") || path.hasPrefix("/System/") ? nil : path
        }
    }

    /// Nil when the built app is good: its executable exists, was made by this tree, is arm64, links only macOS,
    /// has FFNx's settings and shaders, and was made from the chosen copy's exe.
    public static func accept(app: URL, expectedSHA1: String, treeCreated: Date?) -> Rejection? {
        let fm = FileManager.default
        let exe = app.appending(path: "Contents/MacOS/\(executableName)")
        guard fm.isExecutableFile(atPath: exe.path) else { return .noExecutable }
        if let treeCreated {
            let modified = (try? fm.attributesOfItem(atPath: exe.path)[.modificationDate] as? Date) ?? nil
            if let modified, modified < treeCreated.addingTimeInterval(-2) { return .notFromThisTree }
        } else {
            return .notFromThisTree
        }
        let archs = (try? Shell.runSync("/usr/bin/lipo", ["-archs", exe.path], options: Shell.Options(timeout: .seconds(30))))?.text
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard archs == "arm64" else { return .notArm64(archs) }
        let links = (try? Shell.runSync("/usr/bin/otool", ["-L", exe.path], options: Shell.Options(timeout: .seconds(30))))?.text ?? ""
        let outside = outsideLibraries(otool: links)
        guard outside.isEmpty else { return .linksOutside(outside) }
        let resources = app.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        guard fm.fileExists(atPath: resources.appending(path: "ffnx/FFNx.toml").path) else { return .missingFFNx("FFNx.toml") }
        let shaders = (try? fm.contentsOfDirectory(atPath: resources.appending(path: "ffnx/shaders").path)) ?? []
        guard !shaders.isEmpty else { return .missingFFNx("shaders") }
        let recorded = (try? String(contentsOf: resources.appending(path: "ff7_en.sha1"), encoding: .utf8))?
            .split(whereSeparator: \.isWhitespace).first.map { String($0).lowercased() } ?? ""
        guard recorded == expectedSHA1.lowercased() else { return .wrongSHA1(found: recorded) }
        return nil
    }

    // MARK: Keeping the game

    /// Copies the app (without its .dSYM and main.d) and `engine.json` into a staging folder, then swaps it for
    /// `Engine/<version>` in one step. Any failure leaves the game that was there untouched.
    @discardableResult
    public static func install(app: URL, engine: EngineInfo, in data: URL) throws -> URL {
        let fm = FileManager.default
        let engineFolder = data.appending(path: "Engine", directoryHint: .isDirectory)
        try fm.createDirectory(at: engineFolder, withIntermediateDirectories: true)
        let staging = engineFolder.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let copy = staging.appending(path: EngineInfo.appName, directoryHint: .isDirectory)
            try fm.copyItem(at: app, to: copy)
            let macOS = copy.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
            for name in try fm.contentsOfDirectory(atPath: macOS.path) where name != executableName {
                try SafeRemove.tree(macOS.appending(path: name))
            }
            guard fm.isExecutableFile(atPath: macOS.appending(path: executableName).path) else { throw Rejection.noExecutable }
            try engine.write(to: staging)
            return try swap(staging: staging, into: EngineInfo.folder(in: data, version: engine.recipeVersion))
        } catch {
            try? SafeRemove.tree(staging)
            throw error
        }
    }

    /// Puts `staging` where `final` is, in one step when `final` exists. Returns the app inside it.
    static func swap(staging: URL, into final: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: final.path) {
            _ = try fm.replaceItemAt(final, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: final)
        }
        return final.appending(path: EngineInfo.appName, directoryHint: .isDirectory)
    }
}

/// One build at a time, in this app and in any other copy of it: an exclusive lock on a file.
final class BuildLock: Sendable {
    private let descriptor: Int32

    init?(folder: URL) {
        let path = folder.appending(path: ".lock").path
        let fd = open(path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

/// Tells the app a step began, once.
final class StepReporter: Sendable {
    private let last = Mutex<BuildStep?>(nil)
    private let sink: @Sendable (BuildStep) -> Void

    init(_ sink: @escaping @Sendable (BuildStep) -> Void) { self.sink = sink }

    func send(_ step: BuildStep) {
        let changed = last.withLock { current in
            if current == step { return false }
            current = step
            return true
        }
        if changed { sink(step) }
    }
}
