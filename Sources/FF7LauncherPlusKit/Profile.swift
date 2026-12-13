import Foundation

/// A set of mods and settings with its own saves.
public struct Profile: Codable, Sendable, Hashable, Identifiable {
    /// The language the game runs in.
    public enum GameLanguage: String, Codable, Sendable, CaseIterable {
        case en, fr, de, es
    }

    /// One mod in a profile: on or off, with the values of its options. Its place in the array is its load order.
    public struct ModEntry: Codable, Sendable, Hashable {
        public var modID: String
        public var isOn: Bool
        public var optionValues: [String: Int]

        public init(modID: String, isOn: Bool = true, optionValues: [String: Int] = [:]) {
            self.modID = modID
            self.isOn = isOn
            self.optionValues = optionValues
        }
    }

    public var id: UUID
    public var name: String
    public var gameLanguage: GameLanguage
    public var mods: [ModEntry]
    public var lastPlayed: Date?
    /// Seconds played with this profile.
    public var playTime: Double

    public init(id: UUID = UUID(), name: String, gameLanguage: GameLanguage = .en, mods: [ModEntry] = [],
                lastPlayed: Date? = nil, playTime: Double = 0) {
        self.id = id
        self.name = name
        self.gameLanguage = gameLanguage
        self.mods = mods
        self.lastPlayed = lastPlayed
        self.playTime = playTime
    }
}
