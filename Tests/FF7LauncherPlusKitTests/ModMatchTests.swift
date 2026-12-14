import FF7Mods
import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite struct ModMatchTests {
    func make(_ name: String, id: String?, version: String = "1.0", file: String? = nil, in folder: URL) throws -> URL {
        var spec = ModFixture.Spec(id: id, name: name)
        spec.version = version
        return try ModFixture.write(spec, fileName: file, in: folder)
    }

    @Test func aModWithoutAGUIDIsMatchedOnlyByItsOriginalFileName() async throws {
        let data = tempFolder("data"), files = tempFolder("files")
        let first = try make("Plain", id: nil, file: "plain-1", in: files)
        _ = try await ModAdder.add(first, to: data)
        // the same name in another file is another mod
        let other = try make("Plain", id: nil, version: "2.0", file: "other", in: tempFolder("files2"))
        let added = try await ModAdder.add(other, to: data)
        #expect(added.added.first?.updated == false && ModLibrary.load(in: data).count == 2)
        // the same file name is the same mod
        let again = try make("Renamed Inside", id: nil, version: "3.0", file: "plain-1", in: tempFolder("files3"))
        let updated = try await ModAdder.add(again, to: data)
        #expect(updated.added.first?.updated == true && ModLibrary.load(in: data).count == 2)
        #expect(ModLibrary.load(in: data).contains { $0.record.version == "3.0" })
        // a mod with no GUID doesn't take over a mod that has one, by file name
        let guid = try make("With GUID", id: "eeeeeeee-0000-0000-0000-000000000001", file: "plain-1", in: tempFolder("files4"))
        let third = try await ModAdder.add(guid, to: data)
        #expect(third.added.first?.updated == false && ModLibrary.load(in: data).count == 3)
    }

    @Test func aCatalogIDFindsTheModEvenWhenItsModXMLIDDiffers() async throws {
        let data = tempFolder("data")
        let ref = ModAdder.CatalogRef(id: "CCCCCCCC-0000-0000-0000-00000000000F", version: "1.0")
        let first = try await ModAdder.add(make("Catalog", id: "aaaaaaaa-0000-0000-0000-000000000001", in: tempFolder("f1")), to: data, catalog: ref)
        let id = try #require(first.added.first?.record.id)
        #expect(first.added.first?.record.catalogID == "cccccccc-0000-0000-0000-00000000000f")
        let next = try await ModAdder.add(make("Catalog", id: "bbbbbbbb-0000-0000-0000-000000000002", version: "1.1", in: tempFolder("f2")), to: data,
                                          catalog: ModAdder.CatalogRef(id: "cccccccc-0000-0000-0000-00000000000f", version: "1.1"))
        #expect(next.added.first?.updated == true && next.added.first?.record.id == id && ModLibrary.load(in: data).count == 1)
        #expect(ModLibrary.load(in: data).first?.record.catalogVersion == "1.1")
    }
}
