import Foundation
import Testing
@testable import FF7Mods

@Suite("ModOrder")
struct ModOrderTests {

    // MARK: Order

    func item(_ id: String, _ guid: String, on: Bool = true, before: [String] = [], after: [String] = [], version: String = "1.0",
              requires: [ModInfo.Reference] = [], forbids: [ModInfo.Reference] = []) -> ModOrder.Item {
        var info = ModInfo()
        info.id = guid
        info.version = version
        info.before = before
        info.after = after
        info.requires = requires
        info.forbids = forbids
        return ModOrder.Item(id: id, name: id, isOn: on, info: info)
    }

    @Test("the game's reordering is reproduced, and Fix Order makes it do nothing")
    func engineOrder() {
        // A must be above C; D must be below A.
        let list = [item("B", "b"), item("C", "c"), item("A", "a", before: ["c"]), item("D", "d", after: ["a"])]
        let engine = ModOrder.engineOrder(list)
        #expect(engine.ids == ["B", "A", "C", "D"])
        #expect(engine.moves.count == 1)
        guard case .sorted(let fixed) = ModOrder.fix(list) else { Issue.record("cycle"); return }
        #expect(fixed == ["B", "A", "C", "D"])
        let sorted = fixed.map { id in list.first { $0.id == id }! }
        #expect(ModOrder.engineOrder(sorted).moves.isEmpty)
        #expect(ModOrder.fix(sorted) == .sorted(fixed))
        // Mods that are off are not loaded, so the game doesn't move them.
        #expect(ModOrder.engineOrder([item("C", "c"), item("A", "a", on: false, before: ["c"])]).ids == ["C"])
    }

    @Test("a cycle is reported, never looped")
    func cycle() {
        let list = [item("A", "a", before: ["b"]), item("B", "b", before: ["a"]), item("C", "c")]
        #expect(ModOrder.fix(list) == .cycle(["A", "B"]))
    }

    @Test("needs, conflicts and order are listed for mods that are on")
    func problems() {
        let need = ModInfo.Reference(modID: "base", text: "Base mod", versions: [], minVersion: "1.3")
        let forbid = ModInfo.Reference(modID: "old", text: "", versions: [])
        let list = [
            item("A", "a", before: ["c"], requires: [need], forbids: [forbid]),
            item("C", "c"),
            item("Old", "old"),
            item("Base", "base", version: "1.0"),
            item("Off", "off", on: false, requires: [need]),
        ]
        let problems = ModOrder.problems(list)
        #expect(problems["A"] == [.needs(name: "Base", versions: "1.3+"), .conflicts(name: "Old")])
        #expect(problems["Off"] == nil)
        let reversed = [list[1], list[0]] + list[2...]
        #expect(ModOrder.problems(reversed)["A"]?.contains(.mustBeAbove(name: "C")) == true)
        let missing = ModOrder.problems([item("A", "a", requires: [need])])
        #expect(missing["A"] == [.needs(name: "Base mod", versions: "")])
    }

    // MARK: Options and FFNx

}
