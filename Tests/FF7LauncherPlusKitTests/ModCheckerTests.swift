import FF7Mods
import Foundation
import Testing
@testable import FF7LauncherPlusKit

enum ZipFixture {
    /// A deflated zip made by the system's zip tool.
    static func zip(_ files: [(String, Data)]) throws -> Data {
        let folder = tempFolder("zipsrc")
        for (name, data) in files {
            let url = folder.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let out = tempFolder("zipout").appending(path: "x.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        process.arguments = ["-q", "-r", out.path, "."]
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: out)
    }
}

@Suite(.serialized) struct ModCheckerTests {
    func catalog(_ port: UInt16, path: String, id: String = "cccccccc-0000-0000-0000-0000000000c1", version: String = "1.0") -> CatalogMod {
        CatalogMod(id: id, name: "Checked", version: version, links: ["iros://Url/http$127.0.0.1:\(port)/\(path)"], sizeKB: 100)
    }

    func iro(extra: String = "", files: [String] = ["data/a.txt"], padding: Int = 0) throws -> Data {
        var spec = ModFixture.Spec(id: "dddddddd-0000-0000-0000-0000000000c1", name: "Checked")
        spec.extra = extra
        spec.files = files
        let url = try ModFixture.write(spec, in: tempFolder("iro"))
        return try Data(contentsOf: url) + Data(count: padding)
    }

    @Test func anIroWithAWindowsLibraryNeedsWindowsCodeAndOnlyItsDirectoryIsRead() async throws {
        let big = try iro(extra: "<LoadLibrary>Jobs.dll</LoadLibrary>", padding: 3_000_000)
        let server = try LocalWebServer { _ in .file(big, etag: "\"e\"") }
        defer { server.stop() }
        let checker = ModChecker(file: nil)
        let result = await checker.check(catalog(server.port, path: "a.iro"))
        #expect(result.verdict == .needsWindowsCode && result.evidence.contains { $0.contains("Jobs.dll") })
        #expect(result.bytesRead < 200_000 && result.bytesRead < ModChecker.budget, "read \(result.bytesRead) bytes of \(big.count)")
        #expect(server.requests.allSatisfy { $0.headers["range"] != nil && $0.method == "GET" })
        #expect(server.requests.allSatisfy { $0.headers["user-agent"]?.hasPrefix("FF7LauncherPlus") == true && $0.headers["cookie"] == nil })
    }

    @Test func aPlainIroFindsNoWindowsCodeAndADllInTheFileListCounts() async throws {
        let plain = try iro()
        let withDLL = try iro(files: ["data/a.txt", "plugins/helper.DLL"])
        let server = try LocalWebServer { r in r.path == "/dll.iro" ? .file(withDLL) : .file(plain) }
        defer { server.stop() }
        let checker = ModChecker(file: nil)
        #expect(await checker.check(catalog(server.port, path: "plain.iro")).verdict == .noneFound)
        let dll = await checker.check(catalog(server.port, path: "dll.iro", id: "cccccccc-0000-0000-0000-0000000000c2"))
        #expect(dll.verdict == .needsWindowsCode && dll.evidence == ["plugins/helper.DLL"])
    }

    @Test func aZipIsReadByItsDirectoryAndItsModXML() async throws {
        let modXML = Data(ModFixture.modXML({ var s = ModFixture.Spec(id: "dddddddd-0000-0000-0000-0000000000c3", name: "Zipped"); s.extra = "<LoadPlugin>x.asi</LoadPlugin>"; return s }()).utf8)
        let plainXML = Data(ModFixture.modXML(.init(id: "dddddddd-0000-0000-0000-0000000000c4", name: "Plain Zip")).utf8)
        let needs = try ZipFixture.zip([("Zipped/mod.xml", modXML), ("Zipped/data/a.txt", Data(count: 5000))])
        let none = try ZipFixture.zip([("mod.xml", plainXML), ("data/a.txt", Data(count: 5000))])
        let nested = try ZipFixture.zip([("inner.iro", Data(count: 500))])
        let server = try LocalWebServer { r in r.path == "/needs.zip" ? .file(needs) : r.path == "/nested.zip" ? .file(nested) : .file(none) }
        defer { server.stop() }
        let checker = ModChecker(file: nil)
        let a = await checker.check(catalog(server.port, path: "needs.zip", id: "cccccccc-0000-0000-0000-0000000000d1"))
        #expect(a.verdict == .needsWindowsCode && a.evidence.contains { $0.contains("x.asi") })
        #expect(await checker.check(catalog(server.port, path: "none.zip", id: "cccccccc-0000-0000-0000-0000000000d2")).verdict == .noneFound)
        let n = await checker.check(catalog(server.port, path: "nested.zip", id: "cccccccc-0000-0000-0000-0000000000d3"))
        #expect(n.verdict == .couldNotCheck && n.why == .nestedArchive)
    }

    @Test func sevenZipRarAndServersWithoutRangesCannotBeChecked() async throws {
        let server = try LocalWebServer { _ in .file(try! DownloadFixture.iro(padding: 1_000_000), ranges: false) }
        defer { server.stop() }
        let checker = ModChecker(file: nil)
        let seven = await checker.check(catalog(server.port, path: "a.7z"))
        #expect(seven.verdict == .couldNotCheck && seven.why == .unsupportedFormat("7z") && server.requests.isEmpty, "no request for a .7z")
        let rar = await checker.check(catalog(server.port, path: "a.rar", id: "cccccccc-0000-0000-0000-0000000000e2"))
        #expect(rar.why == .unsupportedFormat("rar") && server.requests.isEmpty)
        let none = await checker.check(catalog(server.port, path: "a.iro", id: "cccccccc-0000-0000-0000-0000000000e3"))
        #expect(none.verdict == .couldNotCheck && none.why == .noRanges, "\(none)")
        let page = await checker.check(CatalogMod(id: "cccccccc-0000-0000-0000-0000000000e4", name: "Mega", version: "1", links: ["iros://Mega/https$mega.test/x"]))
        #expect(page.verdict == .couldNotCheck && page.why == .noLink)
    }

    @Test func errorsAndABudgetThatIsTooSmallAreCouldNotCheckAndNeverCompatible() async throws {
        let big = try iro(padding: 1000)
        let server = try LocalWebServer { r in r.path == "/missing.iro" ? .plain(status: 404) : .file(big) }
        defer { server.stop() }
        let checker = ModChecker(file: nil)
        let missing = await checker.check(catalog(server.port, path: "missing.iro"))
        #expect(missing.verdict == .couldNotCheck && missing.why == .http(404))
        let tiny = ModChecker(file: nil, budget: 40)
        let result = await tiny.check(catalog(server.port, path: "a.iro", id: "cccccccc-0000-0000-0000-0000000000f1"))
        #expect(result.verdict == .couldNotCheck && result.why == .tooBig && result.bytesRead <= 40)
        server.stop()
        let offline = await checker.check(catalog(server.port, path: "x.iro", id: "cccccccc-0000-0000-0000-0000000000f2"))
        #expect(offline.verdict == .couldNotCheck)
    }

    @Test func answersAreCachedByCatalogIDAndVersionAndTheRealFilesReplaceTheGuess() async throws {
        let file = try iro(extra: "<LoadLibrary>Jobs.dll</LoadLibrary>")
        let server = try LocalWebServer { _ in .file(file) }
        defer { server.stop() }
        let cache = tempFolder("cache").appending(path: "checks.json")
        let checker = ModChecker(file: cache)
        let mod = catalog(server.port, path: "a.iro", version: "1.0")
        _ = await checker.check(mod)
        let count = server.requests.count
        _ = await checker.check(mod)
        #expect(server.requests.count == count, "the second look is from the cache")
        let again = ModChecker(file: cache)
        #expect(await again.cached(mod)?.verdict == .needsWindowsCode, "kept on disk")
        _ = await again.check(catalog(server.port, path: "a.iro", version: "1.1"))
        #expect(server.requests.count > count, "another version is checked again")
        await again.store(ModCheckResult(verdict: .noneFound, fromFiles: true), id: mod.id, version: "1.0")
        let replaced = await again.check(mod)
        #expect(replaced.verdict == .noneFound && replaced.fromFiles)
    }

    @Test func theLibraryModsRealFilesSaySo() async throws {
        let data = tempFolder("data")
        var spec = ModFixture.Spec(id: "dddddddd-0000-0000-0000-0000000000c9", name: "Real")
        spec.extra = "<LoadLibrary>A.dll</LoadLibrary>"
        _ = try await ModAdder.add(try ModFixture.write(spec, in: tempFolder("f")), to: data)
        let mod = try #require(ModLibrary.load(in: data).first)
        let result = ModCheckResult.real(of: mod)
        #expect(result.verdict == .needsWindowsCode && result.fromFiles)
    }
}
