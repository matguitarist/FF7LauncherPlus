import Foundation
import ProcessKit
import Synchronization
import Testing
@testable import FF7LauncherPlusKit

/// A fake engine: a git repository with scripts that print what the real ones print and build a tiny arm64 app, our four
/// patches written for its files, a fake copy of FF7, and the folders a build uses. No network, no real engine.
final class FakeWorld: @unchecked Sendable {
    let root: URL
    let repo: URL
    let patches: URL
    let install: URL
    let work: URL
    let data: URL
    var recipe: BuildRecipe
    let developerDir: URL
    let prepared = Recorder<Int>()

    var calls: [String] { ((try? String(contentsOf: work.appending(path: "calls.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var tree: URL { work.appending(path: "engine") }

    static let exe: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ff7-fake-exe-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! "int main(void) { return 0; }\n".write(to: folder.appending(path: "main.c"), atomically: true, encoding: .utf8)
        let out = try! Shell.runSync("/usr/bin/clang", ["-arch", "arm64", "-o", folder.appending(path: "fake_exe").path, folder.appending(path: "main.c").path])
        precondition(out.succeeded, out.errorText)
        return folder.appending(path: "fake_exe")
    }()

    @discardableResult
    static func sh(_ command: String, in directory: URL) throws -> String {
        let out = try Shell.runSync("/bin/bash", ["-c", command], in: directory)
        guard out.succeeded else { throw NSError(domain: "FakeWorld", code: Int(out.status), userInfo: [NSLocalizedDescriptionKey: out.errorText + out.text]) }
        return out.text
    }

    static func patch(_ file: String, _ old: String, _ new: String) -> String {
        "diff --git a/\(file) b/\(file)\n--- a/\(file)\n+++ b/\(file)\n@@ -1,2 +1,2 @@\n-\(old)\n+\(new)\n \(old == "one" ? "two" : "x")\n"
    }

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appending(path: "ff7-build-\(UUID().uuidString)", directoryHint: .isDirectory)
        repo = root.appending(path: "upstream")
        patches = root.appending(path: "patches")
        install = root.appending(path: "player/FINAL FANTASY VII Steam Edition")
        work = root.appending(path: "caches/Build")
        data = root.appending(path: "data")
        developerDir = try CommandLineTools.find().developerDir
        try fm.createDirectory(at: repo.appending(path: "tools"), withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appending(path: "patches/a"), withIntermediateDirectories: true)
        try fm.createDirectory(at: patches, withIntermediateDirectories: true)
        try FF7Fixture.install(at: install)
        try fm.copyItem(at: Self.exe, to: repo.appending(path: "tools/fake_exe"))
        func put(_ name: String, _ text: String, in folder: URL) throws {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        try put("a.txt", "one\ntwo\n", in: repo)
        try put("b.txt", "alpha\nx\n", in: repo)
        try put("c.txt", "red\nx\n", in: repo)
        try put("patches/a/a.patch", "text\n", in: repo)
        try put("tools/ffnx_edit_mac.py", "pass\n", in: repo)
        try put("tools/setup_mac.sh", Self.setup, in: repo)
        try put("tools/fetch_deps_mac.sh", Self.fetch, in: repo)
        try put("tools/build_mac.sh", Self.build, in: repo)
        try Self.sh("git init -q && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m fake", in: repo)
        let commit = try Self.sh("git rev-parse HEAD", in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try put("00-pin-nfsu2.patch", Self.patch("a.txt", "one", "ONE"), in: patches)
        try put("01-snowboard-thiscall.patch", Self.patch("b.txt", "alpha", "ALPHA"), in: patches)
        try put("03-fullscreen.patch", Self.patch("c.txt", "red", "RED"), in: patches)
        try put("02-ffnx-snowboard-hook.patch", Self.patch("src/ff7_opengl.cpp", "base", "hooked"), in: patches)
        var recipe = BuildRecipe.current
        recipe.repository = URL(string: "file://" + repo.path)!
        recipe.commit = commit
        recipe.version = "9999.1"
        self.recipe = recipe
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static let setup = """
    #!/bin/bash
    set -e
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    cd "$ROOT"
    echo setup >> "$ROOT/../calls.log"
    rm -rf external/FFNx && mkdir -p external/FFNx/src && cd external/FFNx
    printf 'base\nx\n' > src/ff7_opengl.cpp
    git init -q && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m ffnx
    """

    static let fetch = """
    #!/bin/bash
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    echo fetch >> "$ROOT/../calls.log"
    echo ok
    """

    static let build = """
    #!/bin/bash
    set -euo pipefail
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    OUT="$ROOT/.."
    cd "$ROOT"
    echo build >> "$OUT/calls.log"
    env | sort > "$OUT/env.log"
    { cat a.txt b.txt c.txt external/FFNx/src/ff7_opengl.cpp; ls sentinel 2>/dev/null || echo nosentinel; } > "$OUT/applied.log"
    step() { printf '\n\\033[1m== %s\\033[0m\n' "$*"; }
    GAME="$1"
    step "1/8 checking the tools"
    step "2/8 toolkits and libraries (pinned, patched)"
    step "3/8 your game files"
    mkdir -p game && ln -sfn "$GAME/ff7/workingdir/data" game/data
    step "4/8 translating the game's code (the lift)"
    step "5/8 FFmpeg (movies)"
    step "6/8 shaders (bgfx shaderc, Metal)"
    i=0; while [ $i -lt 3000 ]; do echo "shaderc noise $i"; i=$((i+1)); done
    if [ -f "$OUT/fail-build" ]; then echo "boom: the build failed" >&2; exit 1; fi
    if [ -f "$OUT/hang" ]; then sleep 300 & echo $! > "$OUT/child.pid"; wait; fi
    step "7/8 compiling the app (the first time takes a while)"
    APP="build/macos/GJ Materia.app"
    mkdir -p "$APP/Contents/MacOS/GJ Materia.dSYM" "$APP/Contents/MacOS/main.d" "$APP/Contents/Resources/ffnx/shaders"
    cp tools/fake_exe "$APP/Contents/MacOS/GJ Materia"
    echo x > "$APP/Contents/Resources/ffnx/FFNx.toml"; echo x > "$APP/Contents/Resources/ffnx/shaders/a.mtl"
    if [ -f "$OUT/bad-sha" ]; then echo 0000 > "$APP/Contents/Resources/ff7_en.sha1"; else shasum "$GAME/ff7/resources/ff7_1.02/ff7_en" | cut -d' ' -f1 > "$APP/Contents/Resources/ff7_en.sha1"; fi
    step "8/8 done"
    """

    func builder(freeSpace: @escaping @Sendable (URL) -> Int64? = { _ in 100 * GameBuilder.gigabyte }) -> GameBuilder {
        let developerDir = developerDir
        let counter = prepared
        return GameBuilder(recipe: recipe, patches: patches, work: work, data: data, prepareTools: { _, _ in
            counter.add(1)
            return Toolchain(developerDir: developerDir, cmake: URL(fileURLWithPath: "/nowhere/cmake"), ninja: URL(fileURLWithPath: "/nowhere/ninja"),
                             venvBin: URL(fileURLWithPath: "/nowhere/venv/bin"))
        }, freeSpace: freeSpace)
    }

    var installedSHA1: String {
        if case .success(let copy) = GameCheck.check(install) { return copy.exeSHA1 }
        return ""
    }

    func flag(_ name: String) {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: work.appending(path: name).path, contents: Data())
    }
    func unflag(_ name: String) { try? FileManager.default.removeItem(at: work.appending(path: name)) }

    func build(_ builder: GameBuilder? = nil, expected: String? = nil, cancel: Shell.CancelFlag = Shell.CancelFlag(), steps: Recorder<BuildStep>? = nil,
               notes: Recorder<String>? = nil) async throws -> GameBuilder.Built {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return try await (builder ?? self.builder()).build(copy: install, expectedSHA1: expected ?? installedSHA1, cancel: cancel, progress: .init(
            step: { step in steps?.add(step) }, note: { line in notes?.add(line) }))
    }
}

@Suite("GameBuilder", .serialized)
struct GameBuilderTests {
    @Test("A good build runs the steps in order, applies the patches, keeps the game and deletes the tree")
    func goodBuild() async throws {
        let world = try FakeWorld()
        let steps = Recorder<BuildStep>()
        let notes = Recorder<String>()
        let built = try await world.build(steps: steps, notes: notes)
                #expect(steps.values == BuildStep.allCases)
        #expect(world.calls == ["fetch", "setup", "build"])
        let applied = try String(contentsOf: world.work.appending(path: "applied.log"), encoding: .utf8)
        #expect(applied == "ONE\ntwo\nALPHA\nx\nRED\nx\nhooked\nx\nnosentinel\n")
        // The app is kept without its .dSYM and main.d, with engine.json.
        let folder = EngineInfo.folder(in: world.data, version: "9999.1")
        let macOS = folder.appending(path: "GJ Materia.app/Contents/MacOS")
        #expect((try FileManager.default.contentsOfDirectory(atPath: macOS.path)) == ["GJ Materia"])
        let info = EngineInfo.load(in: world.data, version: "9999.1")
        #expect(info == built.engine)
        #expect(info?.exeSHA1 == world.installedSHA1 && info?.recipeVersion == "9999.1")
        // Sources and generated code are gone; the player's folder is whole.
        #expect(!FileManager.default.fileExists(atPath: world.tree.path))
        #expect(FileManager.default.fileExists(atPath: world.install.appending(path: GameCheck.dataPath + "/battle").path))
        #expect(FileManager.default.fileExists(atPath: world.install.appending(path: GameCheck.exePath).path))
        // Full output in build.log (and the one before kept), key lines only in the notes.
        let log = try String(contentsOf: BuildLog.url(in: world.data), encoding: .utf8)
        #expect(log.components(separatedBy: "shaderc noise").count > 3000)
        #expect(notes.values.count < 40)
        #expect(!notes.values.contains { $0.contains("noise") })
        _ = try await world.build()
        #expect(FileManager.default.fileExists(atPath: BuildLog.previousURL(in: world.data).path))
    }

    @Test("The scripts see an environment built from nothing")
    func environment() async throws {
        setenv("FF7_LEAK_TEST", "leaked", 1)
        defer { unsetenv("FF7_LEAK_TEST") }
        let world = try FakeWorld()
        _ = try await world.build()
        let env = try String(contentsOf: world.work.appending(path: "env.log"), encoding: .utf8)
        let names = Set(env.split(separator: "\n").compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        #expect(!names.contains("FF7_LEAK_TEST"))
        #expect(names.isSubset(of: ["HOME", "TMPDIR", "LANG", "PATH", "DEVELOPER_DIR", "CMAKE_IGNORE_PREFIX_PATH", "PWD", "SHLVL", "_", "OLDPWD"]))
        #expect(env.contains("PATH=/nowhere/venv/bin:/nowhere:/nowhere:/usr/bin:/bin:/usr/sbin:/sbin"))
    }

    @Test("A patch that doesn't apply stops the build and is named")
    func patchFailure() async throws {
        let world = try FakeWorld()
        try "diff --git a/c.txt b/c.txt\n--- a/c.txt\n+++ b/c.txt\n@@ -1,2 +1,2 @@\n-nothing like it\n+x\n y\n"
            .write(to: world.patches.appending(path: "03-fullscreen.patch"), atomically: true, encoding: .utf8)
        await #expect(throws: GameBuilder.Failure.patch("03-fullscreen")) { try await world.build() }
        #expect(world.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: EngineInfo.folder(in: world.data, version: "9999.1").path))
    }

    @Test("The patch in FFNx that doesn't apply is named too")
    func ffnxPatchFailure() async throws {
        let world = try FakeWorld()
        try "--- a/src/ff7_opengl.cpp\n+++ b/src/ff7_opengl.cpp\n@@ -1,2 +1,2 @@\n-different\n+x\n x\n"
            .write(to: world.patches.appending(path: "02-ffnx-snowboard-hook.patch"), atomically: true, encoding: .utf8)
        await #expect(throws: GameBuilder.Failure.patch("02-ffnx-snowboard-hook")) { try await world.build() }
        #expect(world.calls == ["fetch", "setup"])
    }

    @Test("A retry continues in the same tree when the recipe is the same, and starts over when it isn't")
    func resume() async throws {
        let world = try FakeWorld()
        world.flag("fail-build")
        do {
            _ = try await world.build()
            Issue.record("expected the build to fail")
        } catch let failure as GameBuilder.Failure {
            guard case .command(let step, let text) = failure else { Issue.record("\(failure)"); return }
            #expect(step == .gameFiles)
            #expect(text.contains("boom"))
        }
        #expect(world.calls == ["fetch", "setup", "build"])
        #expect(FileManager.default.fileExists(atPath: world.tree.path))
        try "kept".write(to: world.tree.appending(path: "sentinel"), atomically: true, encoding: .utf8)
        world.unflag("fail-build")
        _ = try await world.build()
        // The clone stayed, the patches were not applied twice, and the setup (which would undo the FFNx patch) didn't run again.
        #expect(world.calls == ["fetch", "setup", "build", "fetch", "build"])
        let applied = try String(contentsOf: world.work.appending(path: "applied.log"), encoding: .utf8)
        #expect(applied == "ONE\ntwo\nALPHA\nx\nRED\nx\nhooked\nx\nsentinel\n")

        // A different recipe fingerprint starts over.
        let again = try FakeWorld()
        again.flag("fail-build")
        _ = try? await again.build()
        try "gone".write(to: again.tree.appending(path: "sentinel"), atomically: true, encoding: .utf8)
        again.unflag("fail-build")
        try "diff --git a/c.txt b/c.txt\n--- a/c.txt\n+++ b/c.txt\n@@ -1,2 +1,2 @@\n-red\n+BLUE\n x\n"
            .write(to: again.patches.appending(path: "03-fullscreen.patch"), atomically: true, encoding: .utf8)
        _ = try await again.build()
        #expect(again.calls == ["fetch", "setup", "build", "fetch", "setup", "build"])
        let fresh = try String(contentsOf: again.work.appending(path: "applied.log"), encoding: .utf8)
        #expect(fresh.hasSuffix("nosentinel\n") && fresh.contains("BLUE"))
    }

    @Test("Cancel ends the script and every child it started")
    func cancel() async throws {
        let world = try FakeWorld()
        world.flag("hang")
        let cancel = Shell.CancelFlag()
        let task = Task { try await world.build(cancel: cancel) }
        let pidFile = world.work.appending(path: "child.pid")
        var waited = 0
        while !FileManager.default.fileExists(atPath: pidFile.path), waited < 300 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        let pid = pid_t((try String(contentsOf: pidFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        #expect(pid > 0 && kill(pid, 0) == 0, "the child runs before the cancel")
        cancel.cancel()
        do {
            _ = try await task.value
            Issue.record("expected a cancel")
        } catch is CancellationError {}
        var alive = true
        for _ in 0..<50 where alive {
            alive = kill(pid, 0) == 0
            if alive { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(!alive, "no child is left running")
        #expect(!FileManager.default.fileExists(atPath: EngineInfo.folder(in: world.data, version: "9999.1").path))
        // The tree stays for the next try.
        #expect(FileManager.default.fileExists(atPath: world.tree.path))
    }

    @Test("A game made from another copy's exe is refused, and the last good game stays")
    func wrongSHA1() async throws {
        let world = try FakeWorld()
        let old = EngineInfo.folder(in: world.data, version: "9999.1")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try "last good".write(to: old.appending(path: "old.txt"), atomically: true, encoding: .utf8)
        world.flag("bad-sha")
        await #expect(throws: GameBuilder.Failure.rejected(.wrongSHA1(found: "0000"))) { try await world.build() }
        #expect(try String(contentsOf: old.appending(path: "old.txt"), encoding: .utf8) == "last good")
        #expect(FileManager.default.fileExists(atPath: world.tree.path))
        let staging = try FileManager.default.contentsOfDirectory(atPath: world.data.appending(path: "Engine").path).filter { $0.hasPrefix(".staging") }
        #expect(staging.isEmpty)
    }

    @Test("A copy that changed or isn't usable stops the build before anything runs")
    func copyChecks() async throws {
        let world = try FakeWorld()
        await #expect(throws: GameBuilder.Failure.copyChanged) { try await world.build(expected: String(repeating: "a", count: 40)) }
        let old = world.root.appending(path: "older")
        try FF7Fixture.install(at: old, variant: .oldRelease)
        await #expect(throws: GameBuilder.Failure.copy(.wrongVersion)) {
            try await world.builder().build(copy: old, expectedSHA1: nil)
        }
        #expect(world.prepared.values.isEmpty)
        #expect(world.calls.isEmpty)
    }

    @Test("It asks for 15 GB on the build volume and 1 GB on the data volume before starting")
    func space() async throws {
        let world = try FakeWorld()
        let build = world.work.path
        let short = world.builder(freeSpace: { url in url.path == build ? 14 * GameBuilder.gigabyte : 100 * GameBuilder.gigabyte })
        await #expect(throws: GameBuilder.Failure.notEnoughSpace(.build, needed: 15 * GameBuilder.gigabyte, available: 14 * GameBuilder.gigabyte)) {
            try await world.build(short)
        }
        let dataShort = world.builder(freeSpace: { url in url.path == build ? 100 * GameBuilder.gigabyte : GameBuilder.gigabyte / 2 })
        await #expect(throws: GameBuilder.Failure.notEnoughSpace(.data, needed: GameBuilder.gigabyte, available: GameBuilder.gigabyte / 2)) {
            try await world.build(dataShort)
        }
        #expect(world.prepared.values.isEmpty)
    }

    @Test("Only one build runs at a time")
    func oneAtATime() async throws {
        let world = try FakeWorld()
        try FileManager.default.createDirectory(at: world.work, withIntermediateDirectories: true)
        let held = try #require(BuildLock(folder: world.work))
        await #expect(throws: GameBuilder.Failure.alreadyBuilding) { try await world.build() }
        held.release()
        _ = try await world.build()
    }

    // MARK: Accepting and keeping

    private func app(in folder: URL, exe: URL = FakeWorld.exe, sha: String = "abc", toml: Bool = true, shaders: Bool = true) throws -> URL {
        let fm = FileManager.default
        let app = folder.appending(path: "GJ Materia.app")
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appending(path: "Contents/Resources/ffnx/shaders"), withIntermediateDirectories: true)
        try fm.copyItem(at: exe, to: app.appending(path: "Contents/MacOS/GJ Materia"))
        if toml { try "x".write(to: app.appending(path: "Contents/Resources/ffnx/FFNx.toml"), atomically: true, encoding: .utf8) }
        if shaders { try "x".write(to: app.appending(path: "Contents/Resources/ffnx/shaders/a"), atomically: true, encoding: .utf8) }
        try sha.write(to: app.appending(path: "Contents/Resources/ff7_en.sha1"), atomically: true, encoding: .utf8)
        return app
    }

    private func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ff7-accept-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("Accepts an arm64 app that links only macOS, with FFNx's files and the right SHA-1")
    func accepts() throws {
        let app = try app(in: try temporary())
        #expect(GameBuilder.accept(app: app, expectedSHA1: "ABC", treeCreated: Date().addingTimeInterval(-60)) == nil)
    }

    @Test("Refuses a missing executable, a wrong architecture, missing files and an exe older than the tree")
    func refuses() throws {
        let folder = try temporary()
        let created = Date().addingTimeInterval(-60)
        #expect(GameBuilder.accept(app: folder.appending(path: "none.app"), expectedSHA1: "abc", treeCreated: created) == .noExecutable)
        let text = folder.appending(path: "script")
        try "#!/bin/sh\n".write(to: text, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: text.path)
        let notMachO = try app(in: try temporary(), exe: text)
        if case .notArm64? = GameBuilder.accept(app: notMachO, expectedSHA1: "abc", treeCreated: created) {} else { Issue.record("expected notArm64") }
        #expect(GameBuilder.accept(app: try app(in: try temporary(), toml: false), expectedSHA1: "abc", treeCreated: created) == .missingFFNx("FFNx.toml"))
        #expect(GameBuilder.accept(app: try app(in: try temporary(), shaders: false), expectedSHA1: "abc", treeCreated: created) == .missingFFNx("shaders"))
        let good = try app(in: try temporary())
        #expect(GameBuilder.accept(app: good, expectedSHA1: "abc", treeCreated: Date().addingTimeInterval(3600)) == .notFromThisTree)
        #expect(GameBuilder.accept(app: good, expectedSHA1: "abc", treeCreated: nil) == .notFromThisTree)
    }

    @Test("A game that links a library outside /usr/lib and /System is refused")
    func badLinks() throws {
        let folder = try temporary()
        let lib = folder.appending(path: "libextra.dylib")
        try "int extra(void) { return 1; }\n".write(to: folder.appending(path: "extra.c"), atomically: true, encoding: .utf8)
        try "int extra(void);\nint main(void) { return extra(); }\n".write(to: folder.appending(path: "main.c"), atomically: true, encoding: .utf8)
        #expect(try Shell.runSync("/usr/bin/clang", ["-arch", "arm64", "-dynamiclib", "-install_name", lib.path, "-o", lib.path, folder.appending(path: "extra.c").path]).succeeded)
        let exe = folder.appending(path: "linked")
        #expect(try Shell.runSync("/usr/bin/clang", ["-arch", "arm64", "-o", exe.path, folder.appending(path: "main.c").path, lib.path]).succeeded)
        let app = try app(in: try temporary(), exe: exe)
        let rejection = GameBuilder.accept(app: app, expectedSHA1: "abc", treeCreated: Date().addingTimeInterval(-60))
        #expect(rejection == .linksOutside([lib.path]))
    }

    @Test("otool's output is read for libraries outside macOS")
    func otoolParsing() {
        let output = """
        /x/GJ Materia:
        \t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)
        \t/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0)
        \t/opt/homebrew/lib/libfoo.dylib (compatibility version 1.0.0)
        \t@rpath/libbar.dylib (compatibility version 1.0.0)
        """
        #expect(GameBuilder.outsideLibraries(otool: output) == ["/opt/homebrew/lib/libfoo.dylib", "@rpath/libbar.dylib"])
    }

    @Test("A swap that fails leaves the last good game; one that works replaces it")
    func swap() throws {
        let data = try temporary()
        let engine = EngineInfo(recipeVersion: "9999.1", exeSHA1: "abc", built: Date(timeIntervalSince1970: 1_800_000_000))
        let first = try app(in: try temporary())
        try GameBuilder.install(app: first, engine: engine, in: data)
        let folder = EngineInfo.folder(in: data, version: "9999.1")
        try "keep".write(to: folder.appending(path: "last.txt"), atomically: true, encoding: .utf8)
        // A missing app: the copy fails halfway.
        #expect(throws: (any Error).self) { try GameBuilder.install(app: data.appending(path: "nothing.app"), engine: engine, in: data) }
        #expect(try String(contentsOf: folder.appending(path: "last.txt"), encoding: .utf8) == "keep")
        #expect(EngineInfo.load(in: data, version: "9999.1") == engine)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Engine").path)
        #expect(leftovers == ["9999.1"])
        // An app with no executable: refused before the swap.
        let broken = try temporary().appending(path: "GJ Materia.app")
        try FileManager.default.createDirectory(at: broken.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try GameBuilder.install(app: broken, engine: engine, in: data) }
        #expect(try String(contentsOf: folder.appending(path: "last.txt"), encoding: .utf8) == "keep")
        // A good one replaces it whole.
        let newer = EngineInfo(recipeVersion: "9999.1", exeSHA1: "def", built: Date(timeIntervalSince1970: 1_800_000_000))
        try GameBuilder.install(app: try app(in: try temporary()), engine: newer, in: data)
        #expect(EngineInfo.load(in: data, version: "9999.1") == newer)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "last.txt").path))
    }

    @Test("An older recipe's game is found when it was built from the chosen copy; staging folders are ignored")
    func olderEngine() throws {
        let data = try temporary()
        func put(_ version: String, sha: String, built: Double) throws {
            let info = EngineInfo(recipeVersion: version, exeSHA1: sha, built: Date(timeIntervalSince1970: built))
            try GameBuilder.install(app: try app(in: try temporary()), engine: info, in: data)
        }
        try put("9998.1", sha: "aaa", built: 1_700_000_000)
        try put("9998.2", sha: "aaa", built: 1_750_000_000)
        try put("9998.3", sha: "bbb", built: 1_790_000_000)
        // A half-written folder that looks complete.
        let staging = data.appending(path: "Engine/.staging-1")
        try FileManager.default.copyItem(at: EngineInfo.folder(in: data, version: "9998.3"), to: staging)
        try Data(#"{"recipeVersion":"9998.3","exeSHA1":"aaa","built":"2030-01-01T00:00:00Z"}"#.utf8).write(to: staging.appending(path: "engine.json"))
        #expect(EngineInfo.load(in: data, version: "9999.1", exeSHA1: "aaa")?.recipeVersion == "9998.2")
        #expect(EngineInfo.load(in: data, version: "9999.1", exeSHA1: "bbb")?.recipeVersion == "9998.3")
        #expect(EngineInfo.load(in: data, version: "9999.1", exeSHA1: "ccc") == nil)
        #expect(EngineInfo.load(in: data, version: "9999.1", exeSHA1: nil) == nil)
        // The current recipe wins when it is there.
        try put("9999.1", sha: "ccc", built: 1_600_000_000)
        #expect(EngineInfo.load(in: data, version: "9999.1", exeSHA1: "aaa")?.recipeVersion == "9999.1")
        #expect(EngineInfo.load(in: data, version: "9999.9", exeSHA1: "ccc")?.recipeVersion == "9999.1")
    }

    // MARK: Deleting

    @Test("Deleting the build tree removes the link into the player's install and never follows it")
    func safeRemove() throws {
        let folder = try temporary()
        let player = folder.appending(path: "player/ff7/workingdir/data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: player.appending(path: "battle"), withIntermediateDirectories: true)
        try "precious".write(to: player.appending(path: "battle/file.lgp"), atomically: true, encoding: .utf8)
        let tree = folder.appending(path: "engine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tree.appending(path: "game"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tree.appending(path: "external/deep/er"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: tree.appending(path: "game/data"), withDestinationURL: player)
        try FileManager.default.createSymbolicLink(at: tree.appending(path: "external/deep/up"), withDestinationURL: folder.appending(path: "player"))
        try "x".write(to: tree.appending(path: "external/deep/er/f"), atomically: true, encoding: .utf8)
        let readOnly = tree.appending(path: "external/deep/er/f")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        try SafeRemove.tree(tree)
        #expect(!FileManager.default.fileExists(atPath: tree.path))
        #expect(try String(contentsOf: player.appending(path: "battle/file.lgp"), encoding: .utf8) == "precious")
        // The root itself a link: only the link goes.
        let link = folder.appending(path: "rootlink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: player)
        try SafeRemove.tree(link)
        #expect((try? FileManager.default.attributesOfItem(atPath: link.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: player.appending(path: "battle/file.lgp").path))
    }

    // MARK: Progress

    @Test("build_mac.sh's headings are read through their colors")
    func parsing() {
        let bold = "\u{1B}[1m== 4/8 translating the game's code (the lift)\u{1B}[0m"
        #expect(BuildOutput.stage(of: bold) == 4)
        #expect(BuildOutput.step(of: bold) == .translating)
        #expect(BuildOutput.plain(bold) == "== 4/8 translating the game's code (the lift)")
        let steps = (1...8).map { BuildOutput.step(of: "\u{1B}[1m== \($0)/8 x\u{1B}[0m") }
        #expect(steps == [.gameFiles, nil, nil, .translating, .movies, .shaders, .compiling, .checking])
        #expect(BuildOutput.stage(of: "== 9/8 x") == nil)
        #expect(BuildOutput.stage(of: "43 shaders -> build/shaders-mtl") == nil)
        #expect(BuildOutput.stage(of: "\u{1B}[31mnot a heading\u{1B}[0m") == nil)
        #expect(BuildOutput.plain("2026-12-12 22:49:18.005 shadercRelease[91289:1] BX x\r") == "2026-12-12 22:49:18.005 shadercRelease[91289:1] BX x")
    }

    @Test("The bar moves inside a step and never passes its end early")
    func estimate() {
        var last = -1.0
        for step in BuildStep.allCases {
            let start = BuildEstimate.fraction(step: step, elapsed: 0)
            #expect(start >= last)
            let late = BuildEstimate.fraction(step: step, elapsed: step.expectedSeconds * 10)
            let mid = BuildEstimate.fraction(step: step, elapsed: step.expectedSeconds / 2)
            #expect(start < mid && mid < late)
            let end = BuildEstimate.fraction(step: step, elapsed: step.expectedSeconds)
            #expect(end == late)
            if let next = BuildStep(rawValue: step.rawValue + 1) {
                #expect(late < BuildEstimate.fraction(step: next, elapsed: 0))
            } else {
                #expect(late < 1)
            }
            last = late
        }
        #expect(BuildEstimate.fraction(step: .tools, elapsed: 0) == 0)
        #expect(BuildEstimate.secondsLeft(step: .tools, elapsed: 0) == BuildStep.totalSeconds)
        #expect(BuildEstimate.secondsLeft(step: .compiling, elapsed: 10) < BuildEstimate.secondsLeft(step: .compiling, elapsed: 0))
        #expect(BuildStep.totalSeconds > 700 && BuildStep.totalSeconds < 1200)
    }
}

/// Collects what a callback reports.
final class Recorder<T: Sendable>: Sendable {
    private let items = Mutex<[T]>([])
    func add(_ item: T) { items.withLock { $0.append(item) } }
    var values: [T] { items.withLock { $0 } }
}
