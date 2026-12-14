import Foundation
import Testing
@testable import FF7Mods

@Suite("ModOptions")
struct ModOptionsTests {
    @Test("another mod's settings set an option, and an option another turns off is found")
    func options() throws {
        var a = ModInfo(), b = ModInfo()
        a.id = "a"
        a.options = [.init(id: "fonts", name: "Fonts", description: "", kind: .bool, defaultValue: 1, values: [])]
        a.settings = [.init(myID: "fonts", myValue: 1, modID: "b", theirID: "x", require: 0, forbid: [])]
        b.id = "b"
        b.options = [.init(id: "X", name: "X", description: "", kind: .bool, defaultValue: 1, values: [])]
        #expect(ModOptions.effective([.init(info: a, chosen: [:]), .init(info: b, chosen: [:])])[1]["x"] == 0)
        #expect(ModOptions.effective([.init(info: a, chosen: ["fonts": 0]), .init(info: b, chosen: [:])])[1]["x"] == 1)

        let info = try #require(ModInfo.parse(Data(ModInfoTests.xml.utf8)))
        let fonts = try #require(info.option("fonts")), enhanced = try #require(info.option("enhanced"))
        #expect(ModOptions.turnedOffBy(fonts, in: info, values: info.values(chosen: ["enhanced": 2]))?.key == "enhanced")
        #expect(ModOptions.turnedOffBy(fonts, in: info, values: info.values(chosen: ["enhanced": 1])) == nil)
        #expect(ModOptions.turnedOffBy(enhanced, in: info, values: info.values(chosen: [:])) == nil)
    }

    @Test("FFNx settings: lowest mod first, conditions, types, blocked keys and paths, null as GJ Materia writes it")
    func ffnx() throws {
        let template = """
        # comment
        fullscreen = false
        hext_patching_path = "hext"
        internal_resolution_scale = 0 # scale
        ff7_fps_limiter = 3
        enable_vsync = true
        mod_path = "mods/Textures"
        aspect_ratio = 0
        """
        var top = ModInfo(), low = ModInfo()
        top.ffnx = [.init(key: "hext_patching_path", value: "null", when: [(option: "enhanced", value: 2)]),
                    .init(key: "internal_resolution_scale", value: "4", when: [(option: "esuiscale", value: 1)]),
                    .init(key: "fullscreen", value: "true", when: []), .init(key: "enable_vsync", value: "maybe", when: []),
                    .init(key: "mod_path", value: "../../etc", when: []), .init(key: "aspect_ratio", value: "2", when: []),
                    .init(key: "not_a_key", value: "1", when: [])]
        low.ffnx = [.init(key: "mod_path", value: "mods/Other", when: []), .init(key: "hext_patching_path", value: "low", when: [])]
        let result = ModFFNx.edits(sources: [.init(name: "top", info: top, values: ["enhanced": 2, "esuiscale": 1]),
                                             .init(name: "low", info: low, values: [:])],
                                   template: template, protected: ["aspect_ratio", "ff7_fps_limiter"])
        let byKey = Dictionary(uniqueKeysWithValues: result.edits.map { ($0.key, $0.value) })
        #expect(byKey["hext_patching_path"] == "\"null\"")
        #expect(byKey["internal_resolution_scale"] == "4")
        #expect(byKey["mod_path"] == "\"mods/Other\"")
        #expect(byKey["fullscreen"] == nil && byKey["aspect_ratio"] == nil && byKey["enable_vsync"] == nil && byKey["not_a_key"] == nil)
        let off = ModFFNx.edits(sources: [.init(name: "top", info: top, values: ["enhanced": 1, "esuiscale": 0])], template: template, protected: [])
        #expect(off.edits.contains { $0.key == "hext_patching_path" } == false)
    }
}
