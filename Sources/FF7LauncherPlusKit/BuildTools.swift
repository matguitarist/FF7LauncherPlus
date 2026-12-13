import DownloadKit
import Foundation
import ProcessKit
import Synchronization

/// Why the build tools can't be had.
public enum BuildToolsError: Error, Equatable, Sendable {
    /// Neither the Command Line Tools nor the active developer folder has clang and python3.
    case missingCommandLineTools
    /// The folder's path has a space or a colon, which the build scripts don't survive.
    case pathNotAllowed(String)
    /// A downloaded file isn't the one the recipe names, or didn't unpack.
    case damaged(String)
    /// No answer, or the server refused.
    case download(String, String)
    /// The venv or pip failed; the last lines.
    case python(String)

    /// What to do, in English, for the log. The app words it for the player.
    public var summary: String {
        switch self {
        case .missingCommandLineTools: "Apple's Command Line Tools are missing. Install them with: xcode-select --install"
        case .pathNotAllowed(let path): "The build folder's path has a space or a colon: \(path)"
        case .damaged(let name): "\(name) is not the file the recipe names"
        case .download(let name, let detail): "Could not download \(name): \(detail)"
        case .python(let detail): "Could not set up Python: \(detail)"
        }
    }
}

/// Apple's Command Line Tools, or an Xcode that has the same two programs.
public struct CommandLineTools: Equatable, Sendable {
    /// What `DEVELOPER_DIR` is set to.
    public var developerDir: URL
    public var clang: URL
    public var python3: URL

    public init(developerDir: URL, clang: URL, python3: URL) {
        self.developerDir = developerDir
        self.clang = clang
        self.python3 = python3
    }

    public static let standardFolder = URL(fileURLWithPath: "/Library/Developer/CommandLineTools", isDirectory: true)

    /// `standard` when it has clang and python3, else `active` (`xcode-select -p`) when it has them, else an error.
    public static func find(standard: URL = standardFolder, active: URL? = activeDeveloperFolder()) throws(BuildToolsError) -> CommandLineTools {
        if let found = inspect(standard) { return found }
        if let active, let found = inspect(active) { return found }
        throw .missingCommandLineTools
    }

    /// The folder if it has both programs: in `usr/bin`, or in an Xcode's default toolchain.
    public static func inspect(_ folder: URL) -> CommandLineTools? {
        let fm = FileManager.default
        for relative in ["usr/bin", "Toolchains/XcodeDefault.xctoolchain/usr/bin"] {
            let bin = folder.appending(path: relative, directoryHint: .isDirectory)
            let clang = bin.appending(path: "clang")
            let python = bin.appending(path: "python3")
            if fm.isExecutableFile(atPath: clang.path), fm.isExecutableFile(atPath: python.path) {
                return CommandLineTools(developerDir: folder, clang: clang, python3: python)
            }
        }
        return nil
    }

    public static func activeDeveloperFolder() -> URL? {
        guard let output = try? Shell.runSync("/usr/bin/xcode-select", ["-p"], options: Shell.Options(timeout: .seconds(15))),
              output.succeeded else { return nil }
        let path = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Asks macOS to install them (its own window). Never called from tests.
    public static func install() {
        _ = try? Shell.runSync("/usr/bin/xcode-select", ["--install"], options: Shell.Options(timeout: .seconds(30)))
    }
}

/// Our tools: CMake and Ninja unpacked, and a venv with capstone, all pinned by SHA-256.
public struct Toolchain: Equatable, Sendable {
    public var developerDir: URL
    public var cmake: URL
    public var ninja: URL
    /// The venv's `bin` folder.
    public var venvBin: URL

    public init(developerDir: URL, cmake: URL, ninja: URL, venvBin: URL) {
        self.developerDir = developerDir
        self.cmake = cmake
        self.ninja = ninja
        self.venvBin = venvBin
    }

    /// Our venv, Ninja, CMake, then the system. Never Homebrew.
    public var path: String {
        [venvBin, ninja.deletingLastPathComponent(), cmake.deletingLastPathComponent()].map(\.path)
            .joined(separator: ":") + ":/usr/bin:/bin:/usr/sbin:/sbin"
    }

    /// The child's whole environment, built from nothing: nothing of the player's shell gets in.
    public func environment(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            temporary: URL = FileManager.default.temporaryDirectory) -> [String: String] {
        ["HOME": home.path, "TMPDIR": temporary.path, "LANG": "en_US.UTF-8", "PATH": path,
         "DEVELOPER_DIR": developerDir.path, "CMAKE_IGNORE_PREFIX_PATH": "/opt/homebrew;/usr/local"]
    }

    /// Shell options for a child of the build: only `environment()`, never the app's own.
    public func options(directory: URL?, cancel: Shell.CancelFlag?, timeout: Duration,
                        onLine: (@Sendable (String) -> Void)? = nil) -> Shell.Options {
        Shell.Options(directory: directory, environment: environment(), inheritsEnvironment: false, stdout: .capture, stderr: .merged,
                      timeout: timeout, cancel: cancel, onLine: onLine)
    }
}

public enum BuildTools {
    /// Where building happens: `caches` (~/Library/Caches/FF7LauncherPlus), or a folder in `temporary` when that path
    /// has a space or a colon (the build scripts break on both).
    public static func root(caches: URL, temporary: URL) -> URL {
        isAllowed(caches.path) ? caches : temporary.appending(path: "FF7LauncherPlus", directoryHint: .isDirectory)
    }

    public static func isAllowed(_ path: String) -> Bool { !path.contains(" ") && !path.contains(":") }

    public static func tools(in root: URL) -> URL { root.appending(path: "Tools", directoryHint: .isDirectory) }
    public static func build(in root: URL) -> URL { root.appending(path: "Build", directoryHint: .isDirectory) }

    public enum ToolState: Equatable, Sendable { case ready, mismatch, missing }

    /// Whether `Tools/` already holds this tool as the recipe names it.
    public static func state(of tool: BuildRecipe.Tool, in folder: URL) -> ToolState {
        let home = folder.appending(path: tool.folderName, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: home.path) else { return .missing }
        let recorded = (try? String(contentsOf: home.appending(path: ".sha256"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recorded == tool.sha256, FileManager.default.isExecutableFile(atPath: home.appending(path: tool.executable).path) else { return .mismatch }
        return .ready
    }

    /// Gets CMake, Ninja and the venv into `folder` (`Tools/`), reusing what is there and checked.
    public static func prepare(recipe: BuildRecipe, clt: CommandLineTools, folder: URL, cancel: Shell.CancelFlag? = nil,
                               log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Toolchain {
        guard isAllowed(folder.path) else { throw BuildToolsError.pathNotAllowed(folder.path) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cmake = try await unpack(recipe.cmake, in: folder, cancel: cancel, log: log)
        let ninja = try await unpack(recipe.ninja, in: folder, cancel: cancel, log: log)
        let venv = try await venv(recipe.capstone, clt: clt, in: folder, cancel: cancel, log: log)
        return Toolchain(developerDir: clt.developerDir, cmake: cmake, ninja: ninja, venvBin: venv)
    }

    /// Downloads `url` to `file`, refusing a file whose SHA-256 isn't `sha256`.
    public static func fetch(_ url: URL, to file: URL, sha256: String, name: String, cancel: Shell.CancelFlag?,
                             options: DownloadOptions = DownloadOptions(userAgent: "FF7LauncherPlus", retry: .standard)) async throws {
        do {
            _ = try await withCancel(cancel) {
                try await Download.file(url, to: file, sha256: sha256, options: options)
            }
        } catch _ where cancel?.isCancelled == true || Task.isCancelled {
            throw CancellationError()
        } catch DownloadError.checksumMismatch {
            try? FileManager.default.removeItem(at: file)
            throw BuildToolsError.damaged(name)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw BuildToolsError.download(name, "\(error)")
        }
    }

    /// Runs `work`, and stops it when `cancel` is set: a download stops on its task's cancellation only.
    static func withCancel<T: Sendable>(_ cancel: Shell.CancelFlag?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard let cancel else { return try await work() }
        if cancel.isCancelled { throw CancellationError() }
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                while !cancel.isCancelled { try await Task.sleep(for: .milliseconds(100)) }
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw CancellationError() }
            return value
        }
    }

    static func unpack(_ tool: BuildRecipe.Tool, in folder: URL, cancel: Shell.CancelFlag?,
                       log: @escaping @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        let home = folder.appending(path: tool.folderName, directoryHint: .isDirectory)
        let executable = home.appending(path: tool.executable)
        if state(of: tool, in: folder) == .ready { return executable }
        try? fm.removeItem(at: home)
        log("Downloading \(tool.folderName)")
        let archive = folder.appending(path: "downloads/\(tool.url.lastPathComponent)")
        defer { try? fm.removeItem(at: archive) }
        try await fetch(tool.url, to: archive, sha256: tool.sha256, name: tool.folderName, cancel: cancel)
        let partial = folder.appending(path: tool.folderName + ".partial", directoryHint: .isDirectory)
        try? fm.removeItem(at: partial)
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        // macOS's tar (bsdtar) reads .tar.gz and .zip alike.
        let result = try await Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", partial.path],
                                         options: Shell.Options(stderr: .merged, timeout: .seconds(300), cancel: cancel))
        if result.cancelled || cancel?.isCancelled == true {
            try? fm.removeItem(at: partial)
            throw CancellationError()
        }
        guard result.succeeded, fm.isExecutableFile(atPath: partial.appending(path: tool.executable).path) else {
            try? fm.removeItem(at: partial)
            throw BuildToolsError.damaged(tool.folderName)
        }
        try Data(tool.sha256.utf8).write(to: partial.appending(path: ".sha256"))
        try fm.moveItem(at: partial, to: home)
        return executable
    }

    /// The venv's `bin`, with the capstone wheel installed from the checked file (no index, no dependencies).
    static func venv(_ wheel: BuildRecipe.Wheel, clt: CommandLineTools, in folder: URL, cancel: Shell.CancelFlag?,
                     log: @escaping @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        let venv = folder.appending(path: "venv", directoryHint: .isDirectory)
        let bin = venv.appending(path: "bin", directoryHint: .isDirectory)
        let python = bin.appending(path: "python3")
        let marker = venv.appending(path: ".installed")
        let wanted = "\(wheel.name) \(wheel.version) \(wheel.sha256) \(clt.python3.path)"
        if fm.isExecutableFile(atPath: python.path),
           (try? String(contentsOf: marker, encoding: .utf8)) == wanted { return bin }
        try? fm.removeItem(at: venv)
        let file = folder.appending(path: "downloads/\(wheel.fileName)")
        defer { try? fm.removeItem(at: file) }
        log("Downloading \(wheel.name) \(wheel.version)")
        try await fetch(wheel.url, to: file, sha256: wheel.sha256, name: "\(wheel.name) \(wheel.version)", cancel: cancel)
        let toolchain = Toolchain(developerDir: clt.developerDir, cmake: folder, ninja: folder, venvBin: bin)
        func run(_ tool: String, _ arguments: [String]) async throws {
            let tail = TailLines(keep: 6)
            let output = try await Shell.run(tool, arguments, options: toolchain.options(directory: folder, cancel: cancel, timeout: .seconds(300), onLine: { tail.add($0) }))
            if output.cancelled || cancel?.isCancelled == true { throw CancellationError() }
            guard output.succeeded else { throw BuildToolsError.python(tail.lines.joined(separator: "\n")) }
        }
        log("Setting up Python")
        try await run(clt.python3.path, ["-m", "venv", venv.path])
        try await run(python.path, ["-m", "pip", "install", "--no-index", "--no-deps", "--disable-pip-version-check", "--quiet", file.path])
        try await run(python.path, ["-c", "import capstone"])
        try Data(wanted.utf8).write(to: marker)
        return bin
    }
}

/// The last lines a tool printed, kept for the failure message.
final class TailLines: Sendable {
    private let state = Mutex<[String]>([])
    let keep: Int

    init(keep: Int) { self.keep = keep }

    func add(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        state.withLock { lines in
            lines.append(trimmed)
            if lines.count > keep { lines.removeFirst(lines.count - keep) }
        }
    }

    var lines: [String] { state.withLock { $0 } }
}
