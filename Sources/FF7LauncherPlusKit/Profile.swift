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
    /// Starts the game in full screen. Off by default; the setting itself comes with S-007.
    public var fullScreen: Bool

    public init(id: UUID = UUID(), name: String, gameLanguage: GameLanguage = .en, mods: [ModEntry] = [],
                lastPlayed: Date? = nil, playTime: Double = 0, fullScreen: Bool = false) {
        self.id = id
        self.name = name
        self.gameLanguage = gameLanguage
        self.mods = mods
        self.lastPlayed = lastPlayed
        self.playTime = playTime
        self.fullScreen = fullScreen
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, gameLanguage, mods, lastPlayed, playTime, fullScreen
    }

    /// A profile saved before a field existed still decodes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        gameLanguage = try values.decode(GameLanguage.self, forKey: .gameLanguage)
        mods = try values.decode([ModEntry].self, forKey: .mods)
        lastPlayed = try values.decodeIfPresent(Date.self, forKey: .lastPlayed)
        playTime = try values.decode(Double.self, forKey: .playTime)
        fullScreen = try values.decodeIfPresent(Bool.self, forKey: .fullScreen) ?? false
    }
}

/// What the launcher remembers besides the profiles themselves.
public struct LauncherState: Codable, Sendable, Equatable {
    /// The profile Play uses.
    public var selectedProfile: UUID?

    public init(selectedProfile: UUID? = nil) {
        self.selectedProfile = selectedProfile
    }
}
