import Foundation
import Testing
@testable import FF7Mods

/// Made-up entries in the structure of 7th Heaven's real catalogs (qhimm.xml, sega.xml).
enum CatalogSample {
    static func mod(id: String, name: String, version: String = "1.0", links: [String] = ["iros://Url/https$example.test/a.7z"], category: String = "Textures",
                    size: Int = 2048, date: String = "2024-01-02", extra: String = "") -> String {
        """
        <Mod>
          <ID>\(id)</ID>
          <Author>Some Author</Author>
          <Link>https://example.test/thread</Link>
          <LatestVersion>
            \(links.map { "<Link>\($0)</Link>" }.joined(separator: "\n"))
            <Version>\(version)</Version>
            <ReleaseDate>\(date)</ReleaseDate>
            <PreviewImage>https://example.test/\(name).png</PreviewImage>
            <ReleaseNotes>Fixed &amp;#xD;
        things</ReleaseNotes>
            <DownloadSize>\(size)</DownloadSize>
          </LatestVersion>
          <Name>\(name)</Name>
          <Category>\(category)</Category>
          <Description>About \(name) &amp; more</Description>
          <Tags><string>Tag One</string><string>Café</string></Tags>
          \(extra)
        </Mod>
        """
    }

    static func catalog(_ name: String, _ mods: [String]) -> Data {
        Data("""
        <?xml version="1.0"?>
        <Catalog Name="\(name)" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
          <Mods>
        \(mods.joined(separator: "\n"))
          </Mods>
        </Catalog>
        """.utf8)
    }
}

@Suite struct CatalogTests {
    @Test func readsTheRealStructure() throws {
        let data = CatalogSample.catalog("Qhimm Catalog", [
            CatalogSample.mod(id: "AAAAAAAA-0000-0000-0000-000000000001", name: "Alpha", links: ["iros://Url/http$sega.example.test/x.7z", "iros://GDrive/abc123"]),
            CatalogSample.mod(id: "aaaaaaaa-0000-0000-0000-000000000002", name: "Beta", version: "2.968", extra: "<MetaVersion>1.04</MetaVersion><GameLanguage>ANY</GameLanguage>"),
        ])
        let parsed = try #require(ModCatalog.parse(data, source: "qhimm"))
        #expect(parsed.name == "Qhimm Catalog" && parsed.mods.count == 2)
        let alpha = parsed.mods[0]
        #expect(alpha.id == "aaaaaaaa-0000-0000-0000-000000000001" && alpha.links.count == 2 && alpha.links[1] == "iros://GDrive/abc123")
        #expect(alpha.sizeKB == 2048 && alpha.sizeBytes == 2_097_152 && alpha.tags == ["Tag One", "Café"] && alpha.source == "qhimm")
        #expect(alpha.description == "About Alpha & more" && alpha.releaseNotes.hasPrefix("Fixed"))
        #expect(parsed.mods[1].version == "2.968")
    }

    @Test func refusesWhatIsNotAGoodCatalog() throws {
        let good = CatalogSample.catalog("X", [CatalogSample.mod(id: "id-1", name: "A"), CatalogSample.mod(id: "id-2", name: "B")])
        #expect(ModCatalog.parse(good, source: "x") != nil)
        // cut short at any point after the start
        for cut in [good.count - 1, good.count - 30, good.count / 2] { #expect(ModCatalog.parse(good.prefix(cut), source: "x") == nil) }
        #expect(ModCatalog.parse(Data("<html><body>Not found</body></html>".utf8), source: "x") == nil)
        #expect(ModCatalog.parse(CatalogSample.catalog("X", []), source: "x") == nil)
        #expect(ModCatalog.parse(Data(), source: "x") == nil)
        // an entry without a name or an ID is left out
        let odd = CatalogSample.catalog("X", [CatalogSample.mod(id: "", name: "No ID"), CatalogSample.mod(id: "id-3", name: ""), CatalogSample.mod(id: "id-4", name: "Fine")])
        #expect(ModCatalog.parse(odd, source: "x")?.mods.map(\.name) == ["Fine"])
    }

    @Test func theNewerVersionWinsWhenAModIsInBothCatalogs() throws {
        let q = try #require(ModCatalog.parse(CatalogSample.catalog("Q", [CatalogSample.mod(id: "same", name: "Shared", version: "1.596"), CatalogSample.mod(id: "only-q", name: "Zed")]), source: "qhimm"))
        let s = try #require(ModCatalog.parse(CatalogSample.catalog("S", [CatalogSample.mod(id: "same", name: "Shared", version: "1.6"), CatalogSample.mod(id: "only-s", name: "Able")]), source: "sega"))
        let merged = ModCatalog.merge([q.mods, s.mods])
        #expect(merged.map(\.name) == ["Able", "Shared", "Zed"])
        #expect(merged.first { $0.id == "same" }?.source == "sega")
        let other = ModCatalog.merge([s.mods, q.mods])
        #expect(other.first { $0.id == "same" }?.version == "1.6")
    }

    @Test func searchesAndSorts() throws {
        let parsed = try #require(ModCatalog.parse(CatalogSample.catalog("Q", [
            CatalogSample.mod(id: "a", name: "Alpha Textures", category: "Textures", size: 10, date: "2020-01-01"),
            CatalogSample.mod(id: "b", name: "Beta Music", category: "Music", size: 900, date: "2023-01-01"),
            CatalogSample.mod(id: "c", name: "Gamma", category: "Music", size: 50, date: "2022-01-01"),
        ]), source: "q"))
        #expect(ModCatalog.categories(of: parsed.mods) == ["Music", "Textures"])
        #expect(ModCatalog.filter(parsed.mods, query: "cafe", category: nil, sort: .name).count == 3)
        #expect(ModCatalog.filter(parsed.mods, query: "alpha tex", category: nil, sort: .name).map(\.id) == ["a"])
        #expect(ModCatalog.filter(parsed.mods, query: "", category: "Music", sort: .size).map(\.id) == ["b", "c"])
        #expect(ModCatalog.filter(parsed.mods, query: "", category: nil, sort: .newest).map(\.id) == ["b", "c", "a"])
        #expect(ModCatalog.filter(parsed.mods, query: "zzz", category: nil, sort: .name).isEmpty)
    }
}

@Suite struct ModVersionTests {
    @Test func comparesAsSeventhHeavenDoes() {
        #expect(ModVersion.compare("1.596", "1.6") == -1)
        #expect(ModVersion.compare("1.6", "1.596") == 1)
        #expect(ModVersion.compare("1.50", "1.5") == 0)
        #expect(ModVersion.compare("2", "1.99") == 1)
        #expect(ModVersion.compare("1.2.10", "1.2.9") == 1)
        #expect(ModVersion.compare("1.2.0", "1.2") == 0)
        #expect(ModVersion.compare("1.2.1", "1.3") == -1)
        #expect(ModVersion.compare("1,5", "1.4") == 1)
    }

    @Test func unreadableMeansNoUpdate() {
        for bad in ["", "abc", "v2", "1.x", "1..2", "beta 3", ".5"] {
            #expect(ModVersion.compare(bad, "1.0") == nil)
            #expect(!ModVersion.isNewer(bad, than: "1.0"))
            #expect(!ModVersion.isNewer("2.0", than: bad))
        }
        #expect(ModVersion.isNewer("1.6", than: "1.596"))
        #expect(!ModVersion.isNewer("1.596", than: "1.6"))
        #expect(!ModVersion.isNewer("1.0", than: "1.0"))
    }
}
