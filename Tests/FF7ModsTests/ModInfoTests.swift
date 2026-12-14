import Foundation
import Testing
@testable import FF7Mods

@Suite("ModInfo")
struct ModInfoTests {
    static let xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <modinfo>
      <id> 2B49D831-6556-41DF-9DDB-D1A6E937F548 </id>
      <Name>Q&A Mod &amp; More</Name>
      <Version>2,970</Version>
      <ConfigOption><Name>Enhanced</Name><ID>Enhanced</ID><Type>List</Type><Default>1</Default>
        <Option Value="0" Name="Off"/><Option Value="1" Name="On" PreviewFile="p\\on.png"/><Option Value="2" Name="Alt"/></ConfigOption>
      <ConfigOption><Name>Fonts</Name><ID>fonts</ID><Type>Bool</Type><Default>0</Default></ConfigOption>
      <ModFolder Folder="Main" ActiveWhen="enhanced = 1" />
      <ModFolder Folder="Fonts"><ActiveWhen><And><Option>enhanced = 1</Option><Not><Option>fonts = 0</Option></Not></And></ActiveWhen></ModFolder>
      stray text
      <Compatibility>
        <Require ModID="AAAAAAAA-0000-0000-0000-000000000001" MinVersion="1,3" MaxVersion="2.0">Base</Require>
        <Forbid ModID="AAAAAAAA-0000-0000-0000-000000000002" Versions="1.5,2">Old</Forbid>
        <Setting><MyID>fonts</MyID><MyValue>1</MyValue><ModID>aaaaaaaa-0000-0000-0000-000000000003</ModID><TheirID>X</TheirID><Require>0</Require></Setting>
      </Compatibility>
      <FFNxConfig><hext_patching_path enhanced="2">null</hext_patching_path><internal_resolution_scale esuiscale="1">4</internal_resolution_scale></FFNxConfig>
      <OrderConstraints> text <Before>AAAAAAAA-0000-0000-0000-000000000004</Before> junk <After>aaaaaaaa-0000-0000-0000-000000000005</After></OrderConstraints>
      <LoadLibrary>x.dll</LoadLibrary>
    </modinfo>
    """

    @Test("reads names, options, folders, compatibility, FFNx, order and Windows code, in any case, with a bare ampersand")
    func reads() throws {
        let info = try #require(ModInfo.parse(Data(Self.xml.utf8)))
        #expect(info.name == "Q&A Mod & More")
        #expect(info.version == "2.970")
        #expect(info.guid == "2b49d831-6556-41df-9ddb-d1a6e937f548")
        #expect(info.options.count == 2)
        #expect(info.options[0].kind == .list && info.options[0].values[1].previewFile == "p\\on.png")
        #expect(info.options[1].kind == .bool && info.options[1].choices.map(\.value) == [0, 1])
        #expect(info.folders.count == 2)
        #expect(info.requires.first?.minVersion == "1.3")
        #expect(info.forbids.first?.versions == ["1.5", "2"])
        #expect(info.settings.first?.require == 0)
        #expect(info.ffnx.map(\.key) == ["hext_patching_path", "internal_resolution_scale"])
        #expect(info.ffnx[0].when.first?.option == "enhanced" && info.ffnx[0].when.first?.value == 2)
        #expect(info.before == ["aaaaaaaa-0000-0000-0000-000000000004"] && info.after == ["aaaaaaaa-0000-0000-0000-000000000005"])
        #expect(info.needsWindowsCode)
    }

    @Test("a byte order mark, UTF-16, Windows-1252 and damaged XML are read; entities and non-mods are refused")
    func encodings() throws {
        let body = "<ModInfo><Name>Caf\u{E9}</Name><ID>x</ID></ModInfo>"
        #expect(ModInfo.parse(Data([0xEF, 0xBB, 0xBF] + Array(body.utf8)))?.name == "Caf\u{E9}")
        #expect(ModInfo.parse(Data([0xFF, 0xFE] + body.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }))?.name == "Caf\u{E9}")
        #expect(ModInfo.parse(Data("<ModInfo><Name>Caf".utf8 + [0xE9] + "</Name></ModInfo>".utf8))?.name == "Caf\u{E9}")
        let damaged = ModInfo.parse(Data("<ModInfo><Name>Kept</Name><ModFolder Folder=\"a\"></ModInfo>".utf8))
        #expect(damaged?.name == "Kept" && damaged?.isPartial == true)
        #expect(ModInfo.parse(Data("<!DOCTYPE x [<!ENTITY a \"b\">]><ModInfo><Name>&a;</Name></ModInfo>".utf8)) == nil)
        #expect(ModInfo.parse(Data("<html></html>".utf8)) == nil)
        #expect(ModInfo.parse(Data()) == nil)
    }

    @Test("fuzz: mod.xml with bytes cut and changed never crashes")
    func fuzz() {
        let original = Data(Self.xml.utf8)
        for length in stride(from: 0, to: original.count, by: 3) { _ = ModInfo.parse(original.prefix(length)) }
        var generator = SystemRandomNumberGenerator()
        for position in stride(from: 0, to: original.count, by: 2) {
            var copy = original
            copy[position] = UInt8.random(in: 0...255, using: &generator)
            _ = ModInfo.parse(copy)
        }
        var deep = Data()
        for _ in 0..<5000 { deep += Data("<a>".utf8) }
        _ = ModInfo.parse(deep)
    }

    @Test("versions compare part by part, as 7th Heaven does")
    func versions() {
        #expect(ModInfo.compareVersions("1.10", "1.9") == 1)
        #expect(ModInfo.compareVersions("2", "2.0.0") == 0)
        #expect(ModInfo.compareVersions("1.3", "x") == nil)
        let ref = ModInfo.Reference(modID: "a", text: "", versions: [], minVersion: "1.3", maxVersion: "2.0")
        #expect(ref.appliesTo(version: "1.3") && ref.appliesTo(version: "2.0") && !ref.appliesTo(version: "2.1") && !ref.appliesTo(version: "1.2"))
        #expect(ModInfo.Reference(modID: "a", text: "", versions: ["1.5"]).appliesTo(version: "1.50") == true)
        #expect(ModInfo.Reference(modID: "a", text: "", versions: []).appliesTo(version: "9"))
    }

    @Test("conditions: and, or, not, comparisons as 7th Heaven writes them, and ffnx_ values")
    func conditions() throws {
        let info = try #require(ModInfo.parse(Data(Self.xml.utf8)))
        func active(_ i: Int, _ options: [String: Int]) -> Bool { info.folders[i].condition?.isActive(.init(options: options)) ?? true }
        #expect(active(0, ["enhanced": 1]) && !active(0, ["enhanced": 2]))
        #expect(active(1, ["enhanced": 1, "fonts": 1]) && !active(1, ["enhanced": 1, "fonts": 0]))
        #expect(ModCondition.option("x < 3").isActive(.init(options: ["x": 5])))
        #expect(!ModCondition.option("x < 3").isActive(.init(options: ["x": 2])))
        #expect(!ModCondition.option("missing = 1").isActive(.init(options: [:])))
        #expect(ModCondition.option("ffnx_aspect_ratio = 0").isActive(.init(options: [:])))
        #expect(ModCondition.language("EN").isActive(.init(options: [:], language: "en")))
    }
}
