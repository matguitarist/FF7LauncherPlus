import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("KeyMap")
struct KeyMapTests {
    @Test("The standard keys are the engine's, and write no file")
    func standard() {
        let map = KeyMap()
        #expect(map.isStandard && map.fileText == nil)
        #expect(map.keys(of: .ok) == [36, 76, 40] && map.keys(of: .r3) == [15] && map.keys(of: .up) == [126])
        var seen: Set<Int> = []
        for button in KeyMap.Button.allCases { for key in map.keys(of: button) { #expect(seen.insert(key).inserted) } }
    }

    @Test("A key belongs to one button only: assigning moves it, and says from where")
    func assignMoves() {
        var map = KeyMap()
        #expect(map.assign(40, to: .cancel, adding: true) == .set(movedFrom: .ok))
        #expect(map.keys(of: .ok) == [36, 76] && map.keys(of: .cancel) == [51, 38, 40])
        #expect(map.assign(40, to: .cancel, adding: true) == .set(movedFrom: nil))
        #expect(map.keys(of: .cancel) == [51, 38, 40])
        #expect(map.assign(0, to: .ok) == .set(movedFrom: nil))
        #expect(map.keys(of: .ok) == [0])
        for button in KeyMap.Button.allCases { for other in KeyMap.Button.allCases where other != button {
            #expect(Set(map.keys(of: button)).isDisjoint(with: map.keys(of: other)))
        } }
        #expect(!map.isStandard && map.fileText != nil)
    }

    @Test("Esc, F1 and a code out of range are refused")
    func reserved() {
        var map = KeyMap()
        #expect(map.assign(53, to: .ok) == .unusable && map.assign(122, to: .ok) == .unusable)
        #expect(map.assign(128, to: .ok) == .unusable && map.assign(-1, to: .ok) == .unusable)
        #expect(map.isStandard)
    }

    @Test("Reset puts a button's keys, or all of them, back")
    func reset() {
        var map = KeyMap()
        map.assign(36, to: .start)
        map.assign(0, to: .ok)
        map.reset(.ok)
        #expect(map.keys(of: .start) == [])
        #expect(Set(map.keys(of: .ok)) == [36, 76, 40])
        map.reset()
        #expect(map == .standard)
    }

    @Test("The file has all 16 buttons, a button with no key by its name alone, and reads back")
    func fileRoundTrip() throws {
        var map = KeyMap()
        map.assign(40, to: .cancel, adding: true)
        map.assign(0, to: .l1)
        map.assign(6, to: .r1)
        map.assign(6, to: .l1)  // r1 has no key now
        let text = try #require(map.fileText)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 16 && lines.first == "up 126" && lines.contains("r1"))
        #expect(lines.contains("cancel 51 38 40"))
        #expect(KeyMap.parse(text) == map)
    }

    @Test("Parsing is tolerant like the engine's")
    func parse() throws {
        #expect(KeyMap.parse("") == nil && KeyMap.parse("nonsense 1 2\n\n") == nil)
        let map = try #require(KeyMap.parse("junk 5\nok 36 x 40\n  cancel\t51 999 -3 51 38\nstart 36\n"))
        #expect(map.keys(of: .cancel) == [51, 38])
        #expect(map.keys(of: .start) == [36])
        #expect(map.owner(of: 36) == .start)
        #expect(map.keys(of: .up) == [])   // a file with any valid line replaces every default
        #expect(map.keys(of: .ok) == [])
    }

    @Test("Saved in a profile: damaged values are the standard keys or are left out, and nothing throws")
    func codable() throws {
        var map = KeyMap()
        map.assign(0, to: .ok)
        let data = try JSONEncoder().encode(map)
        #expect(try JSONDecoder().decode(KeyMap.self, from: data) == map)
        for json in ["7", "\"x\"", "[1]", "{}", "{\"zzz\":[1]}", "{\"ok\":\"no\"}"] {
            #expect(try JSONDecoder().decode(KeyMap.self, from: Data(json.utf8)) == .standard)
        }
        let odd = try JSONDecoder().decode(KeyMap.self, from: Data("{\"ok\":[5,53,500,6],\"cancel\":[6,7],\"zzz\":[1]}".utf8))
        #expect(odd.keys(of: .ok) == [5, 6] && odd.keys(of: .cancel) == [7] && odd.keys(of: .up) == [])
    }

    @Test("A profile from before this story opens with the standard keys and rumble off; a duplicate keeps its keys")
    func profile() throws {
        let old = """
        {"id":"7D1E8F52-2C0B-4C7B-9D5A-0F6C1E2A3B4C","name":"Old","gameLanguage":"en","mods":[],"playTime":0}
        """
        let profile = try JSONDecoder().decode(Profile.self, from: Data(old.utf8))
        #expect(profile.keyMap == .standard && profile.rumble == .off)
        let bad = """
        {"id":"7D1E8F52-2C0B-4C7B-9D5A-0F6C1E2A3B4C","name":"Bad","gameLanguage":"en","mods":[],"playTime":0,"keyMap":12,"rumble":"loud"}
        """
        let damaged = try JSONDecoder().decode(Profile.self, from: Data(bad.utf8))
        #expect(damaged.keyMap == .standard && damaged.rumble == .off)
        var changed = profile
        changed.keyMap.assign(0, to: .ok)
        changed.rumble = .strong
        #expect(try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(changed)) == changed)
        let dir = FileManager.default.temporaryDirectory.appending(path: "keymap-dup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = try ProfileLibrary.duplicate(changed, existing: [changed], suffix: "Copy", in: dir)
        #expect(copy.keyMap == changed.keyMap && copy.rumble == .strong && copy.id != changed.id)
    }

    @Test("boosters.txt: only the rumble line is set")
    func boosters() {
        #expect(EngineLaunch.boostersText(nil, rumble: .off) == "rumble=0\n")
        #expect(EngineLaunch.boostersText("speed=3\nrumble=1\nbattle=on\nrumble=2\n", rumble: .strong) == "speed=3\nrumble=2\nbattle=on\n")
        #expect(EngineLaunch.boostersText("speed=3\n", rumble: .light) == "speed=3\nrumble=1\n")
    }
}
