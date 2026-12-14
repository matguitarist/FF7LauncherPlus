import DownloadKit
import FF7Mods
import Foundation
import Testing
@testable import FF7LauncherPlusKit

final class Gate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var open = false
    func wait() { lock.lock(); let isOpen = open; lock.unlock(); if !isOpen { _ = semaphore.wait(timeout: .now() + 20) } }
    func release() { lock.lock(); open = true; lock.unlock(); for _ in 0..<8 { semaphore.signal() } }
}

enum DownloadFixture {
    static func iro(name: String = "Downloaded Mod", id: String = "dddddddd-0000-0000-0000-000000000001", version: String = "1.0", padding: Int = 0) throws -> Data {
        let folder = tempFolder("fixture")
        var spec = ModFixture.Spec(id: id, name: name)
        spec.version = version
        let url = try ModFixture.write(spec, in: folder)
        var data = try Data(contentsOf: url)
        data.append(Data(count: padding))
        return data
    }

    static func mod(_ catalogID: String = "cccccccc-0000-0000-0000-000000000001", name: String = "Catalog Mod", version: String = "1.0", links: [String], sizeKB: Int = 10) -> CatalogMod {
        CatalogMod(id: catalogID, name: name, version: version, links: links, sizeKB: sizeKB)
    }

    static func until(_ seconds: Double = 15, _ condition: @Sendable () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }

    static let fast = RetryPolicy(attempts: 4, delay: .milliseconds(30), maxDelay: .milliseconds(100))
}

@Suite(.serialized) struct ModDownloadsTests {
    func downloads(_ data: URL, retry: RetryPolicy = DownloadFixture.fast, drive: String = "https://drive.invalid/download", max: Int = 2,
                   free: @escaping @Sendable (URL) -> Int64? = { _ in nil }, swap: @escaping @Sendable () -> Bool = { true },
                   added: @escaping @Sendable (ModDownload, ModAdder.Outcome) -> Void = { _, _ in }) -> ModDownloads {
        ModDownloads(data: data, session: ModNetwork.session(timeout: 5), retry: retry, maxActive: max, driveBase: drive, spaceMargin: 0, freeSpace: free,
                     swapAllowed: swap, onAdded: added)
    }

    func leftovers(_ data: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Downloads").path)) ?? [] }

    @Test func aDirectDownloadJoinsTheLibraryWithItsCatalogIDAndVersionThenIsDeleted() async throws {
        let file = try DownloadFixture.iro()
        let server = try LocalWebServer { _ in .file(file, etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data)
        let mod = DownloadFixture.mod(version: "1.0", links: ["iros://Url/http$127.0.0.1:\(server.port)/Some Mod.iro"])
        await d.start(mod)
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        let library = ModLibrary.load(in: data)
        #expect(library.count == 1)
        let record = try #require(library.first?.record)
        #expect(record.catalogID == mod.id && record.catalogVersion == "1.0")
        #expect(record.id == "dddddddd-0000-0000-0000-000000000001" && record.catalogID != record.id, "the mod.xml ID differs from the catalog's")
        #expect(leftovers(data).isEmpty, "the download is deleted")
        let ua = server.requests.first?.headers["user-agent"] ?? ""
        #expect(ua.hasPrefix("FF7LauncherPlus") && server.requests.first?.headers["cookie"] == nil)
    }

    @Test func aDroppedConnectionContinuesFromTheBytesThatCame() async throws {
        let file = try DownloadFixture.iro(padding: 200_000)
        let count = Box(0)
        let server = try LocalWebServer { _ in
            count.value += 1
            return count.value == 1 ? .dropped(file, sent: 90_000) : .file(file, etag: "\"e\"")
        }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data)
        let mod = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"])
        await d.start(mod)
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        #expect(ModLibrary.load(in: data).count == 1)
        let ranged = server.requests.compactMap { $0.headers["range"] }
        #expect(server.requests.count >= 2)
        // When some bytes made it, the second try asked only for the rest (when none did, there is nothing to continue from).
        #expect(ranged.allSatisfy { $0.hasPrefix("bytes=") && $0 != "bytes=0-" }, "\(ranged)")
    }

    @Test func pauseKeepsThePartialFileAndResumeGoesOn() async throws {
        let file = try DownloadFixture.iro(padding: 300_000)
        let mode = Box("cut")
        let server = try LocalWebServer { _ in mode.value == "cut" ? .dropped(file, sent: 120_000) : .file(file, etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data, retry: .none)
        let mod = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"])
        await d.start(mod)
        #expect(await DownloadFixture.until { if case .failed = await d.download(mod.id)?.phase { return true } else { return false } })
        #expect(ModLibrary.load(in: data).isEmpty, "a broken file never joins the library")
        // after a quit: a new object finds it, paused, with what came
        let after = downloads(data, retry: .none)
        await after.restore()
        let kept = try #require(await after.download(mod.id))
        if case .failed = kept.phase {} else { Issue.record("a failed job stays failed: \(kept.phase)") }
        mode.value = "whole"
        await after.resume(mod.id)
        #expect(await DownloadFixture.until { await after.download(mod.id) == nil })
        #expect(ModLibrary.load(in: data).count == 1)
        if kept.received > 0 { #expect(server.requests.last?.headers["range"] == "bytes=\(kept.received)-") }
    }

    @Test func pauseAndCancelWhileDownloading() async throws {
        let file = try DownloadFixture.iro()
        let gate = Gate()
        let server = try LocalWebServer { _ in gate.wait(); return .file(file, etag: "\"e\"") }
        defer { server.stop(); gate.release() }
        let data = tempFolder("data")
        let d = downloads(data)
        let mod = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"])
        await d.start(mod)
        #expect(await DownloadFixture.until { await d.download(mod.id)?.phase == .downloading })
        #expect(await DownloadFixture.until { !server.requests.isEmpty })
        await d.pause(mod.id)
        #expect(await DownloadFixture.until { await d.download(mod.id)?.phase == .paused })
        // paused jobs are still on disk for the next launch
        let again = downloads(data)
        await again.restore()
        #expect(await again.download(mod.id)?.phase == .paused)
        gate.release()
        await d.resume(mod.id)
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        #expect(ModLibrary.load(in: data).count == 1)
        // cancel removes everything
        let gate2 = Gate()
        let server2 = try LocalWebServer { _ in gate2.wait(); return .file(file) }
        defer { server2.stop(); gate2.release() }
        let data2 = tempFolder("data")
        let d2 = downloads(data2)
        let mod2 = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server2.port)/b.iro"])
        await d2.start(mod2)
        #expect(await DownloadFixture.until { !server2.requests.isEmpty })
        await d2.cancel(mod2.id)
        #expect(await DownloadFixture.until { await d2.download(mod2.id) == nil })
        #expect(leftovers(data2).isEmpty && ModLibrary.load(in: data2).isEmpty)
    }

    @Test func aPageInPlaceOfAFileIsAFailureSaidPlainly() async throws {
        let server = try LocalWebServer { r in
            r.path.hasPrefix("/quota") ? .file(Data("<html><body>Too many users have viewed or downloaded this file recently.</body></html>".utf8), ranges: false)
                : .file(Data("<!DOCTYPE html><html><body>Please sign in</body></html>".utf8), ranges: false)
        }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data, retry: .none)
        let web = DownloadFixture.mod("cccccccc-0000-0000-0000-000000000002", links: ["iros://Url/http$127.0.0.1:\(server.port)/page.7z"])
        let quota = DownloadFixture.mod("cccccccc-0000-0000-0000-000000000003", links: ["iros://GDrive/quotaid"])
        let drive = downloads(data, retry: .none, drive: server.url("/quota").absoluteString)
        await d.start(web)
        await drive.start(quota)
        #expect(await DownloadFixture.until { if case .failed = await d.download(web.id)?.phase { return true } else { return false } })
        #expect(await DownloadFixture.until { if case .failed = await drive.download(quota.id)?.phase { return true } else { return false } })
        #expect(await d.download(web.id)?.phase == .failed(.notAFile))
        #expect(await drive.download(quota.id)?.phase == .failed(.driveQuota))
        #expect(ModLibrary.load(in: data).isEmpty)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Downloads/\(web.id)").path)) ?? []
        #expect(files.allSatisfy { $0 == "job.json" || $0.hasSuffix(".part") }, "no page is kept as a file: \(files)")
    }

    @Test func googleDriveWithItsLargeFileConfirmationPage() async throws {
        let file = try DownloadFixture.iro(padding: 5000)
        let port = Box<UInt16>(0)
        let server = try LocalWebServer { r in
            if r.path.hasPrefix("/drive?"), !r.path.contains("uuid=") {
                let html = "<html><body><form id=\"download-form\" action=\"http://127.0.0.1:\(port.value)/drive\" method=\"get\"><input type=\"hidden\" name=\"id\" value=\"bigid\"><input type=\"hidden\" name=\"export\" value=\"download\"><input type=\"hidden\" name=\"confirm\" value=\"t\"><input type=\"hidden\" name=\"uuid\" value=\"u-1\"></form></body></html>"
                return .file(Data(html.utf8), ranges: false)
            }
            return r.path.contains("uuid=u-1") ? .file(file, etag: "\"e\"") : .plain(status: 404)
        }
        port.value = server.port
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data, drive: server.url("/drive").absoluteString)
        let mod = DownloadFixture.mod(links: ["iros://GDrive/bigid"])
        await d.start(mod)
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        #expect(ModLibrary.load(in: data).count == 1)
        #expect(server.requests.count == 2 && server.requests[0].path.contains("id=bigid"))
    }

    @Test func severalLinksAreTriedInOrderAndLinksThatNeedABrowserAreNotFetched() async throws {
        let file = try DownloadFixture.iro()
        let server = try LocalWebServer { r in r.path.hasPrefix("/bad") ? .plain(status: 404) : .file(file, etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data, retry: .none)
        let mod = DownloadFixture.mod(links: ["iros://Mega/https$mega.test/x", "iros://Url/http$127.0.0.1:\(server.port)/bad.iro", "iros://Url/http$127.0.0.1:\(server.port)/good.iro"])
        await d.start(mod)
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        #expect(server.requests.map(\.path) == ["/bad.iro", "/good.iro"])
        #expect(ModLibrary.load(in: data).count == 1)
        let onlyBrowser = DownloadFixture.mod("cccccccc-0000-0000-0000-000000000009", links: ["iros://Mega/https$mega.test/x"])
        await d.start(onlyBrowser)
        #expect(await d.download(onlyBrowser.id)?.phase == .failed(.noLink))
    }

    @Test func aRedirectToSomethingThatIsNotHttpIsRefused() async throws {
        let target = tempFolder("secret").appending(path: "secret.iro")
        try DownloadFixture.iro().write(to: target)
        for location in [target.absoluteString, "ftp://127.0.0.1/a.iro", "iros://Url/https$x.test/a.iro", "data:text/plain,hello"] {
            let server = try LocalWebServer { _ in .redirect(location) }
            defer { server.stop() }
            let data = tempFolder("data")
            let d = downloads(data, retry: .none)
            let mod = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"])
            await d.start(mod)
            #expect(await DownloadFixture.until { if case .failed = await d.download(mod.id)?.phase { return true } else { return false } }, "\(location)")
            #expect(ModLibrary.load(in: data).isEmpty, "\(location)")
        }
    }

    @Test func checksSpaceFirstAndTwoAtATime() async throws {
        let file = try DownloadFixture.iro()
        let gate = Gate()
        let server = try LocalWebServer { _ in gate.wait(); return .file(file, etag: "\"e\"") }
        defer { server.stop(); gate.release() }
        let data = tempFolder("data")
        let tight = downloads(data, free: { _ in 1000 })
        let big = DownloadFixture.mod("cccccccc-0000-0000-0000-00000000000a", links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"], sizeKB: 50_000)
        await tight.start(big)
        #expect(await DownloadFixture.until { if case .failed(.noSpace) = await tight.download(big.id)?.phase { return true } else { return false } })
        #expect(server.requests.isEmpty, "nothing was asked for")

        let d = downloads(data2(), max: 2)
        var ids: [String] = []
        for n in 1...3 {
            let m = DownloadFixture.mod("cccccccc-0000-0000-0000-0000000000b\(n)", name: "M\(n)", links: ["iros://Url/http$127.0.0.1:\(server.port)/\(n).iro"])
            ids.append(m.id)
            await d.start(m)
        }
        #expect(await DownloadFixture.until { await d.downloads.filter { $0.phase == .downloading }.count == 2 })
        #expect(await d.downloads.filter { $0.phase == .waiting }.count == 1)
        gate.release()
        #expect(await DownloadFixture.until { await d.downloads.isEmpty })
    }

    func data2() -> URL { tempFolder("data") }

    @Test func tryAgainUsesTheLinksAndVersionTheCatalogHasNow() async throws {
        let file = try DownloadFixture.iro(version: "1.1")
        let server = try LocalWebServer { r in r.path.hasPrefix("/old") ? .plain(status: 404) : .file(file, etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data)
        let old = DownloadFixture.mod(version: "1.0", links: ["iros://Url/http$127.0.0.1:\(server.port)/old.iro"])
        await d.start(old)
        #expect(await DownloadFixture.until { if case .failed = await d.download(old.id)?.phase { true } else { false } })
        let now = DownloadFixture.mod(version: "1.1", links: ["iros://Url/http$127.0.0.1:\(server.port)/new.iro"])
        await d.resume(old.id, catalog: now)
        #expect(await DownloadFixture.until { await d.download(old.id) == nil })
        #expect(ModLibrary.load(in: data).first?.record.catalogVersion == "1.1")
        #expect(leftovers(data).isEmpty)
    }

    @Test func aCatalogIDThatIsNotPlainIsLeftOut() {
        let xml = "<Catalog><Mods><Mod><ID>../..</ID><Name>Bad</Name></Mod><Mod><ID>###</ID><Name>Worse</Name></Mod><Mod><ID>AB-1</ID><Name>Good</Name></Mod></Mods></Catalog>"
        #expect(ModCatalog.parse(Data(xml.utf8), source: "qhimm")?.mods.map(\.id) == ["ab-1"])
    }

    @Test func aFileThatIsNotAModNeverJoinsTheLibrary() async throws {
        let server = try LocalWebServer { _ in .file(Data((0..<5000).map { UInt8($0 % 251) }), etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let d = downloads(data)
        let mod = DownloadFixture.mod(links: ["iros://Url/http$127.0.0.1:\(server.port)/junk.7z"])
        await d.start(mod)
        #expect(await DownloadFixture.until { if case .failed(.add) = await d.download(mod.id)?.phase { return true } else { return false } })
        #expect(ModLibrary.load(in: data).isEmpty)
    }

    @Test func anUpdateWaitsForTheGameThenReplacesTheModInPlace() async throws {
        let v1 = try DownloadFixture.iro(version: "1.5")
        let v2 = try DownloadFixture.iro(version: "1.6")
        let server = try LocalWebServer { _ in .file(v2, etag: "\"e\"") }
        defer { server.stop() }
        let data = tempFolder("data")
        let files = tempFolder("old")
        try v1.write(to: files.appending(path: "old.iro"))
        let first = try await ModAdder.add(files.appending(path: "old.iro"), to: data, catalog: ModAdder.CatalogRef(id: "cccccccc-0000-0000-0000-000000000001", version: "1.5"))
        let oldID = try #require(first.added.first?.record.id)
        let running = Box(true)
        let d = downloads(data, swap: { !running.value })
        let mod = DownloadFixture.mod(version: "1.6", links: ["iros://Url/http$127.0.0.1:\(server.port)/a.iro"])
        await d.start(mod, kind: .update)
        #expect(await DownloadFixture.until { await d.download(mod.id)?.phase == .waitingForGame })
        #expect(ModLibrary.load(in: data).first?.record.version == "1.5", "the old version stays until the swap")
        running.value = false
        await d.gameEnded()
        #expect(await DownloadFixture.until { await d.download(mod.id) == nil })
        let library = ModLibrary.load(in: data)
        #expect(library.count == 1 && library[0].record.version == "1.6" && library[0].record.id == oldID && library[0].record.catalogVersion == "1.6")
        #expect(leftovers(data).isEmpty)
    }
}
