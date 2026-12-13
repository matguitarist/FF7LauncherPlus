import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("FF7LauncherPlusKit models")
struct ModelTests {
    @Test("GameSource survives a round trip through JSON")
    func gameSourceRoundTrip() throws {
        let sources = [
            GameSource(folderPath: "/Users/me/Steam/ff7", bookmarkData: Data([1, 2, 3]), found: .steam,
                       exeSHA1: "da39a3ee5e6b4b0d3255bfef95601890afd80709", checked: Date(timeIntervalSince1970: 1_800_000_000)),
            GameSource(folderPath: "/bottle/ff7", found: .crossover(bottle: "Steam")),
            GameSource(folderPath: "/chosen", found: .chosen),
        ]
        for source in sources {
            let data = try JSONEncoder().encode(source)
            #expect(try JSONDecoder().decode(GameSource.self, from: data) == source)
        }
    }

    @Test("Profile survives a round trip through JSON")
    func profileRoundTrip() throws {
        let profile = Profile(
            name: "Chibi run", gameLanguage: .fr,
            mods: [.init(modID: "chibi", isOn: true, optionValues: ["size": 2]), .init(modID: "ui", isOn: false)],
            lastPlayed: Date(timeIntervalSince1970: 1_800_000_000), playTime: 3600)
        let data = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(Profile.self, from: data) == profile)
    }

    @Test("A Profile without its optional fields decodes")
    func profileWithoutOptionals() throws {
        let json = """
        {"id":"7D1E8F52-2C0B-4C7B-9D5A-0F6C1E2A3B4C","name":"Plain","gameLanguage":"de","mods":[],"playTime":12.5}
        """
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(profile.name == "Plain")
        #expect(profile.gameLanguage == .de)
        #expect(profile.lastPlayed == nil)
        #expect(profile.playTime == 12.5)
    }
}
