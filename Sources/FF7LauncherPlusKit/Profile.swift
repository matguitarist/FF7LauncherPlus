import Foundation

/// A set of mods and settings with its own saves.
public struct Profile: Codable, Sendable, Hashable, Identifiable {
    /// The language the game runs in.
    public enum GameLanguage: String, Codable, Sendable, CaseIterable {
        case en, fr, de, es
    }

    /// The picture's shape. The raw value is FFNx's `aspect_ratio` and the engine's `FF7_ASPECT`: 0 4:3, 2 16:9, 3 16:10,
    /// 4 21:9 (1, stretched, is left out on purpose).
    public enum Shape: Int, Codable, Sendable, CaseIterable {
        case fourThree = 0
        case sixteenNine = 2
        case sixteenTen = 3
        case twentyOneNine = 4
    }

    /// FFNx's `ff7_fps_limiter`.
    public enum FrameRate: Int, Codable, Sendable, CaseIterable {
        /// The game's own pacing, with its known bugs.
        case original = 0
        /// A mix that fixes the pacing bugs and keeps the original rate.
        case standard = 1
        /// Battles at 30, everything else as the original.
        case battles30 = 2
        /// Everything at 60.
        case sixty = 3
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

    /// What GJ Materia's own launcher starts with for each volume.
    public static let defaultVolume = 100
    public static let volumeRange = 0...100
    /// 0 is Automatic; the others are multiples of 640 by 480.
    public static let resolutionScaleRange = 0...4

    public var id: UUID
    public var name: String
    public var gameLanguage: GameLanguage
    public var mods: [ModEntry]
    public var lastPlayed: Date?
    /// Seconds played with this profile.
    public var playTime: Double
    /// Starts the game in full screen.
    public var fullScreen: Bool
    public var shape: Shape
    /// 0 is Automatic.
    public var resolutionScale: Int
    public var frameRate: FrameRate
    /// 0 to 100.
    public var musicVolume: Int
    public var effectsVolume: Int
    /// The keyboard keys (S-020); the standard ones write no file.
    public var keyMap: KeyMap
    public var rumble: Rumble

    public init(id: UUID = UUID(), name: String, gameLanguage: GameLanguage = .en, mods: [ModEntry] = [],
                lastPlayed: Date? = nil, playTime: Double = 0, fullScreen: Bool = false, shape: Shape = .sixteenNine,
                resolutionScale: Int = 0, frameRate: FrameRate = .sixty,
                musicVolume: Int = Profile.defaultVolume, effectsVolume: Int = Profile.defaultVolume,
                keyMap: KeyMap = .standard, rumble: Rumble = .off) {
        self.id = id
        self.name = name
        self.gameLanguage = gameLanguage
        self.mods = mods
        self.lastPlayed = lastPlayed
        self.playTime = playTime
        self.fullScreen = fullScreen
        self.shape = shape
        self.resolutionScale = resolutionScale
        self.frameRate = frameRate
        self.musicVolume = musicVolume
        self.effectsVolume = effectsVolume
        self.keyMap = keyMap
        self.rumble = rumble
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, gameLanguage, mods, lastPlayed, playTime, fullScreen, shape, resolutionScale, frameRate, musicVolume, effectsVolume, keyMap, rumble
    }

    /// A profile saved before a field existed still decodes, with that field's default. A number out of its range
    /// (a hand-edited file) is brought into it.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        gameLanguage = try values.decode(GameLanguage.self, forKey: .gameLanguage)
        mods = try values.decode([ModEntry].self, forKey: .mods)
        lastPlayed = try values.decodeIfPresent(Date.self, forKey: .lastPlayed)
        playTime = try values.decode(Double.self, forKey: .playTime)
        fullScreen = try values.decodeIfPresent(Bool.self, forKey: .fullScreen) ?? false
        shape = (try? values.decodeIfPresent(Int.self, forKey: .shape)).flatMap { $0 }.flatMap(Shape.init(rawValue:)) ?? .sixteenNine
        resolutionScale = Self.clamp((try? values.decodeIfPresent(Int.self, forKey: .resolutionScale)).flatMap { $0 } ?? 0, Self.resolutionScaleRange)
        frameRate = (try? values.decodeIfPresent(Int.self, forKey: .frameRate)).flatMap { $0 }.flatMap(FrameRate.init(rawValue:)) ?? .sixty
        musicVolume = Self.clamp((try? values.decodeIfPresent(Int.self, forKey: .musicVolume)).flatMap { $0 } ?? Self.defaultVolume, Self.volumeRange)
        effectsVolume = Self.clamp((try? values.decodeIfPresent(Int.self, forKey: .effectsVolume)).flatMap { $0 } ?? Self.defaultVolume, Self.volumeRange)
        keyMap = (try? values.decodeIfPresent(KeyMap.self, forKey: .keyMap)).flatMap { $0 } ?? .standard
        rumble = (try? values.decodeIfPresent(Int.self, forKey: .rumble)).flatMap { $0 }.flatMap(Rumble.init(rawValue:)) ?? .off
    }

    public static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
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
