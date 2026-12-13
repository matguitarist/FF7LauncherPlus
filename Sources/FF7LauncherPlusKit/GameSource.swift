import Foundation

/// The player's copy of FF7: a folder we read in place and never change.
public struct GameSource: Codable, Sendable, Hashable, Identifiable {
    /// Where the copy was found.
    public enum Found: Codable, Sendable, Hashable {
        case steam
        /// In a CrossOver bottle, by its name.
        case crossover(bottle: String)
        /// The player chose the folder.
        case chosen
    }

    public var id: UUID
    public var folderPath: String
    /// A security-scoped bookmark to the folder, so it still opens after a move or a restart.
    public var bookmarkData: Data?
    public var found: Found
    /// SHA-1 of the game's exe, once checked.
    public var exeSHA1: String?
    public var checked: Date?
    /// The game languages in the copy.
    public var languages: [Profile.GameLanguage]

    public init(id: UUID = UUID(), folderPath: String, bookmarkData: Data? = nil, found: Found,
                exeSHA1: String? = nil, checked: Date? = nil, languages: [Profile.GameLanguage] = []) {
        self.id = id
        self.folderPath = folderPath
        self.bookmarkData = bookmarkData
        self.found = found
        self.exeSHA1 = exeSHA1
        self.checked = checked
        self.languages = languages
    }
}
