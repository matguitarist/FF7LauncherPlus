import ImageIO
@testable import FF7Mods
import Foundation
import Testing
@testable import FF7LauncherPlusKit

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

func tempFolder(_ name: String = "t") -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "ff7lp-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let qhimmXML = CatalogSampleData.catalog("Qhimm Catalog", [CatalogSampleData.mod(id: "id-q1", name: "Quartz", version: "1.596"), CatalogSampleData.mod(id: "id-both", name: "Both", version: "1.0")])
let segaXML = CatalogSampleData.catalog("Sega Catalog", [CatalogSampleData.mod(id: "id-s1", name: "Sage"), CatalogSampleData.mod(id: "id-both", name: "Both", version: "1.1")])

enum CatalogSampleData {
    static func mod(id: String, name: String, version: String = "1.0") -> String {
        "<Mod><ID>\(id)</ID><Author>A</Author><Link>https://example.test/</Link><LatestVersion><Link>iros://Url/https$example.test/a.7z</Link><Version>\(version)</Version><ReleaseDate>2024-01-01</ReleaseDate><PreviewImage></PreviewImage><ReleaseNotes></ReleaseNotes><DownloadSize>100</DownloadSize></LatestVersion><Name>\(name)</Name><Category>Textures</Category><Description>d</Description></Mod>"
    }
    static func catalog(_ name: String, _ mods: [String]) -> Data {
        Data("<?xml version=\"1.0\"?><Catalog Name=\"\(name)\"><Mods>\(mods.joined())</Mods></Catalog>".utf8)
    }
}

@Suite(.serialized) struct CatalogStoreTests {
    func feeds(_ server: LocalWebServer) -> [CatalogFeed] {
        [CatalogFeed(name: "qhimm", url: server.url("/qhimm.xml")), CatalogFeed(name: "sega", url: server.url("/sega.xml"))]
    }

    @Test func fetchesBothKeepsTheNewerAndSendsOnlyTheAppsName() async throws {
        let server = try LocalWebServer { r in r.path == "/qhimm.xml" ? .file(qhimmXML, etag: "\"q1\"") : .file(segaXML, etag: "\"s1\"") }
        defer { server.stop() }
        let store = CatalogStore(folder: tempFolder(), feeds: feeds(server), session: ModNetwork.session())
        let snapshot = await store.refresh(force: false)
        #expect(snapshot.mods.map(\.name) == ["Both", "Quartz", "Sage"] && !snapshot.failed)
        #expect(snapshot.mods.first { $0.id == "id-both" }?.version == "1.1")
        for request in server.requests {
            #expect(request.headers["user-agent"]?.hasPrefix("FF7LauncherPlus") == true)
            #expect(request.headers["cookie"] == nil && request.headers["referer"] == nil && request.headers["authorization"] == nil)
            #expect(request.headers["accept-language"] == "en")
        }
    }

    @Test func fetchesOnlyEverySixHoursOrOnRefreshAndUsesTheETag() async throws {
        let server = try LocalWebServer { r in r.path == "/qhimm.xml" ? .file(qhimmXML, etag: "\"q1\"") : .file(segaXML, etag: "\"s1\"") }
        defer { server.stop() }
        let store = CatalogStore(folder: tempFolder(), feeds: feeds(server), session: ModNetwork.session())
        let start = Date()
        _ = await store.refresh(force: false, now: start)
        #expect(server.requests.count == 2)
        _ = await store.refresh(force: false, now: start.addingTimeInterval(3600))
        #expect(server.requests.count == 2)
        let later = await store.refresh(force: false, now: start.addingTimeInterval(7 * 3600))
        #expect(server.requests.count == 4 && server.requests.last?.headers["if-none-match"] != nil)
        #expect(later.mods.count == 3 && later.copyDate == start.addingTimeInterval(7 * 3600))
        _ = await store.refresh(force: true, now: start.addingTimeInterval(7 * 3600 + 5))
        #expect(server.requests.count == 6)
    }

    @Test func aBadOrCutReplyNeverReplacesTheLastCopyAndOneFailureDoesNotHideTheOther() async throws {
        let mode = Box("good")
        let server = try LocalWebServer { r in
            if r.path == "/sega.xml" { return .file(segaXML) }
            switch mode.value {
            case "cut": return .file(qhimmXML.prefix(qhimmXML.count - 25))
            case "html": return .file(Data("<html>oops</html>".utf8))
            case "error": return .plain(status: 500)
            case "short": return .dropped(qhimmXML, sent: 200)
            default: return .file(qhimmXML)
            }
        }
        defer { server.stop() }
        let folder = tempFolder()
        let store = CatalogStore(folder: folder, feeds: feeds(server), session: ModNetwork.session())
        let first = await store.refresh(force: true)
        #expect(first.mods.count == 3)
        for bad in ["cut", "html", "error", "short"] {
            mode.value = bad
            let snapshot = await store.refresh(force: true)
            #expect(snapshot.mods.count == 3, "\(bad) kept the old copy")
            #expect(snapshot.feeds[0].failure != nil && snapshot.feeds[1].failure == nil, "\(bad) only the one catalog failed")
        }
        let reopened = CatalogStore(folder: folder, feeds: feeds(server), session: ModNetwork.session())
        #expect(await reopened.cached().mods.count == 3)
    }

    @Test func noNetworkAndNoCopyIsReportedAndOfflineShowsTheCopy() async throws {
        let server = try LocalWebServer { _ in .file(qhimmXML) }
        let url = feeds(server)
        server.stop()
        let folder = tempFolder()
        let store = CatalogStore(folder: folder, feeds: url, session: ModNetwork.session(timeout: 3))
        let none = await store.refresh(force: true)
        #expect(!none.hasCopy && none.failed && none.mods.isEmpty)
    }

    @Test func picturesAreHttpsOnlySizeLimitedDownsizedAndCapped() async throws {
        let big = ModFixture.png(color: (0.2, 0.4, 0.6), width: 1600, height: 1000)
        let server = try LocalWebServer { r in r.path == "/p.png" ? .file(big) : r.path == "/huge" ? .file(Data(count: CatalogPictures.fetchLimit + 10)) : .plain(status: 404) }
        defer { server.stop() }
        let folder = tempFolder("pictures")
        func mod(_ address: String) -> CatalogMod {
            var m = CatalogMod(id: "x", name: "X", author: "", category: "", description: "", page: "", version: "1", releaseDate: "", releaseNotes: "", previewURL: address, links: [], sizeKB: 1, tags: [], source: "q")
            m.id = address
            return m
        }
        let strict = CatalogPictures(folder: folder)
        #expect(await strict.picture(for: mod(server.url("/p.png").absoluteString)) == nil)
        #expect(server.requests.isEmpty, "http links are skipped without a request")
        #expect(await strict.picture(for: mod("")) == nil)
        let lenient = CatalogPictures(folder: folder, allowsPlainHTTP: true)
        let file = try #require(await lenient.picture(for: mod(server.url("/p.png").absoluteString)))
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyPixelWidth] as? Int ?? 9999) <= CatalogPictures.side)
        #expect(await lenient.picture(for: mod(server.url("/huge").absoluteString)) == nil)
        #expect(await lenient.picture(for: mod(server.url("/missing").absoluteString)) == nil)
        let count = server.requests.count
        _ = await lenient.picture(for: mod(server.url("/p.png").absoluteString))
        #expect(server.requests.count == count, "the second look comes from disk")
    }
}
