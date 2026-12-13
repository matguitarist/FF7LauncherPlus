import Foundation
import DownloadKit
import ProcessKit
import Testing
@testable import FF7LauncherPlusKit

/// The folder of our patches in this repository.
let repositoryPatches = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "engine/patches", directoryHint: .isDirectory)

@Suite("BuildRecipe and BuildTools")
struct BuildToolsTests {
    let tmp: URL

    init() throws {
        tmp = FileManager.default.temporaryDirectory.appending(path: "ff7-tools-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    /// A version and the fingerprint it stands for. Changing a pin, a tool or a patch fails the test below until the
    /// recipe's version is bumped and its new fingerprint is added here.
    static let known: [String: String] = [
        "2026.12.12.1": "43ed4cb782e13af0be09fa15a4363811b1033a30a951f6b3a85ffb37ce480e77",
    ]

    @Test("The recipe's version and fingerprint go together")
    func fingerprint() throws {
        let recipe = BuildRecipe.current
        let fingerprint = try recipe.fingerprint(patchesFolder: repositoryPatches)
        #expect(Self.known[recipe.version] == fingerprint, "bump BuildRecipe.current.version, then add \(fingerprint) for it")
    }

    @Test("Changing a pin or a patch changes the fingerprint")
    func fingerprintChanges() throws {
        let base = try BuildRecipe.current.fingerprint(patchesFolder: repositoryPatches)
        var pinned = BuildRecipe.current
        pinned.commit = String(repeating: "a", count: 40)
        #expect(try pinned.fingerprint(patchesFolder: repositoryPatches) != base)
        var nfsu2 = BuildRecipe.current
        nfsu2.nfsu2Commit = String(repeating: "b", count: 40)
        #expect(try nfsu2.fingerprint(patchesFolder: repositoryPatches) != base)
        let copy = tmp.appending(path: "patches", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: repositoryPatches, to: copy)
        #expect(try BuildRecipe.current.fingerprint(patchesFolder: copy) == base)
        try Data("changed".utf8).write(to: copy.appending(path: "03-fullscreen.patch"))
        #expect(try BuildRecipe.current.fingerprint(patchesFolder: copy) != base)
    }

    @Test("The recipe pins the engine, the tools and the patches in order")
    func pins() {
        let recipe = BuildRecipe.current
        #expect(recipe.commit == "7e530059e5adec02449da6e5c3ff330a68998675")
        #expect(recipe.nfsu2Commit == "71d6c7f8ce08b7797ad09ab1071a3b6073756bc6")
        #expect(recipe.repository.absoluteString == "https://github.com/goodjoeth/gj-materia.git")
        #expect(recipe.patches.map(\.name) == ["00-pin-nfsu2", "01-snowboard-thiscall", "03-fullscreen", "02-ffnx-snowboard-hook"])
        #expect(recipe.patches.map(\.stage) == [.afterClone, .afterClone, .afterClone, .afterSetup])
        #expect(recipe.patches.last?.target == .ffnx)
        for sha in [recipe.cmake.sha256, recipe.ninja.sha256, recipe.capstone.sha256] { #expect(sha.count == 64) }
        #expect(recipe.cmake.version == "4.5.1" && recipe.ninja.version == "1.13.2" && recipe.capstone.version == "5.0.7")
    }

    @Test("Every patch of the recipe is in engine/patches")
    func patchFiles() {
        for patch in BuildRecipe.current.patches {
            #expect(FileManager.default.fileExists(atPath: repositoryPatches.appending(path: patch.file).path), "\(patch.file)")
        }
    }

    // MARK: Command Line Tools

    private func fakeDeveloperFolder(_ name: String, programs: [String] = ["clang", "python3"], xcode: Bool = false) throws -> URL {
        let folder = tmp.appending(path: name, directoryHint: .isDirectory)
        let bin = folder.appending(path: xcode ? "Toolchains/XcodeDefault.xctoolchain/usr/bin" : "usr/bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for program in programs {
            let file = bin.appending(path: program)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        return folder
    }

    @Test("The Command Line Tools are used when they have clang and python3; DEVELOPER_DIR is the one used")
    func standardFirst() throws {
        let standard = try fakeDeveloperFolder("clt")
        let active = try fakeDeveloperFolder("xcode", xcode: true)
        let found = try CommandLineTools.find(standard: standard, active: active)
        #expect(found.developerDir == standard)
        #expect(found.python3.path.hasSuffix("clt/usr/bin/python3"))
    }

    @Test("The active developer folder is the second choice, an Xcode included")
    func activeSecond() throws {
        let incomplete = try fakeDeveloperFolder("clt", programs: ["clang"])
        let active = try fakeDeveloperFolder("xcode", xcode: true)
        let found = try CommandLineTools.find(standard: incomplete, active: active)
        #expect(found.developerDir == active)
        #expect(found.clang.path.contains("XcodeDefault.xctoolchain"))
    }

    @Test("Without them the error says how to install them")
    func missing() throws {
        let empty = try fakeDeveloperFolder("none", programs: [])
        do {
            _ = try CommandLineTools.find(standard: empty, active: nil)
            Issue.record("expected an error")
        } catch {
            #expect(error == .missingCommandLineTools)
            #expect(error.summary.contains("xcode-select --install"))
        }
        #expect(throws: BuildToolsError.missingCommandLineTools) { try CommandLineTools.find(standard: empty, active: empty) }
    }

    // MARK: PATH and environment

    private var toolchain: Toolchain {
        Toolchain(developerDir: URL(fileURLWithPath: "/Library/Developer/CommandLineTools"),
                  cmake: URL(fileURLWithPath: "/c/Tools/cmake-4.5.1/CMake.app/Contents/bin/cmake"),
                  ninja: URL(fileURLWithPath: "/c/Tools/ninja-1.13.2/ninja"),
                  venvBin: URL(fileURLWithPath: "/c/Tools/venv/bin"))
    }

    @Test("The build's PATH has our tools then the system, never Homebrew")
    func path() {
        #expect(toolchain.path == "/c/Tools/venv/bin:/c/Tools/ninja-1.13.2:/c/Tools/cmake-4.5.1/CMake.app/Contents/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(!toolchain.path.contains("/opt/homebrew") && !toolchain.path.contains("/usr/local"))
    }

    @Test("The child's environment is built from nothing")
    func environment() {
        let environment = toolchain.environment(home: URL(fileURLWithPath: "/Users/p"), temporary: URL(fileURLWithPath: "/var/t"))
        #expect(Set(environment.keys) == ["HOME", "TMPDIR", "LANG", "PATH", "DEVELOPER_DIR", "CMAKE_IGNORE_PREFIX_PATH"])
        #expect(environment["DEVELOPER_DIR"] == "/Library/Developer/CommandLineTools")
        #expect(environment["CMAKE_IGNORE_PREFIX_PATH"] == "/opt/homebrew;/usr/local")
        let options = toolchain.options(directory: nil, cancel: nil, timeout: .seconds(1))
        #expect(options.inheritsEnvironment == false)
    }

    @Test("A fake child sees only that environment")
    func childEnvironment() async throws {
        setenv("FF7_LEAK_TEST", "leaked", 1)
        defer { unsetenv("FF7_LEAK_TEST") }
        let output = try await Shell.run("/usr/bin/env", [], options: toolchain.options(directory: tmp, cancel: nil, timeout: .seconds(10)))
        let names = Set(output.lines.compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        #expect(!names.contains("FF7_LEAK_TEST"))
        #expect(output.text.contains("DEVELOPER_DIR=/Library/Developer/CommandLineTools"))
    }

    // MARK: Folders

    @Test("The build folder is in Caches, or in the temporary folder when the path has a space or a colon")
    func root() {
        let temporary = URL(fileURLWithPath: "/private/var/t", isDirectory: true)
        #expect(BuildTools.root(caches: URL(fileURLWithPath: "/Users/p/Library/Caches/FF7LauncherPlus"), temporary: temporary).path == "/Users/p/Library/Caches/FF7LauncherPlus")
        #expect(BuildTools.root(caches: URL(fileURLWithPath: "/Users/My Name/Library/Caches/FF7LauncherPlus"), temporary: temporary).path == "/private/var/t/FF7LauncherPlus")
        #expect(BuildTools.root(caches: URL(fileURLWithPath: "/Users/a:b/Library/Caches/FF7LauncherPlus"), temporary: temporary).path == "/private/var/t/FF7LauncherPlus")
    }

    // MARK: Downloads

    @Test("A downloaded file with the wrong SHA-256 is refused and removed; the right one is kept")
    func wrongHash() async throws {
        let source = URL(string: "https://example.invalid/tool.bin")!
        FakeServer.body = Data("hello".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        let options = DownloadOptions(session: URLSession(configuration: configuration), retry: .none)
        let good = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let target = tmp.appending(path: "got/file.bin")
        await #expect(throws: BuildToolsError.damaged("thing")) {
            try await BuildTools.fetch(source, to: target, sha256: String(repeating: "0", count: 64), name: "thing", cancel: nil, options: options)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        try await BuildTools.fetch(source, to: target, sha256: good, name: "thing", cancel: nil, options: options)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test("A tool folder is reused only when its recorded hash and executable match the recipe")
    func toolState() throws {
        let tool = BuildRecipe.Tool(name: "t", version: "1", url: URL(string: "https://example.com/t.zip")!, sha256: "abc", executable: "bin/t")
        #expect(BuildTools.state(of: tool, in: tmp) == .missing)
        let home = tmp.appending(path: "t-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "bin"), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: home.appending(path: ".sha256"))
        #expect(BuildTools.state(of: tool, in: tmp) == .mismatch)
        let exe = home.appending(path: "bin/t")
        try Data("#!/bin/sh\n".utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        #expect(BuildTools.state(of: tool, in: tmp) == .ready)
        try Data("other".utf8).write(to: home.appending(path: ".sha256"))
        #expect(BuildTools.state(of: tool, in: tmp) == .mismatch)
    }
}

/// Answers every request with `body`, so downloads are tested with no network.
final class FakeServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(Self.body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
