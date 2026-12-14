import Foundation

/// The keyboard keys of a profile: which macOS key codes press which of the game's buttons.
///
/// A key is a place on the keyboard (a macOS virtual key code, 0 to 127), not a letter: its name depends on the
/// player's layout, and the app says it (`KeyNames`). A key belongs to one button only. The engine's own file is
/// written by `EngineLaunch`, which is the only type that knows its name; this type only knows its lines.
public struct KeyMap: Codable, Sendable, Hashable {
    /// The game's buttons, in the order of the engine's own list. The raw value is the name in its file.
    public enum Button: String, Codable, Sendable, CaseIterable {
        case up, down, left, right, ok, cancel, menu, square, l1, r1, l2, r2, select, start, l3, r3

        /// Up, Down, Left and Right: the Move section.
        public var isDirection: Bool {
            switch self {
            case .up, .down, .left, .right: true
            default: false
            }
        }

        /// The keys the game starts with (the engine's own defaults).
        public var standardKeys: [Int] {
            switch self {
            case .up: [126]
            case .down: [125]
            case .left: [123]
            case .right: [124]
            case .ok: [36, 76, 40]
            case .cancel: [51, 38]
            case .menu: [49, 34]
            case .square: [56, 60, 32]
            case .l1: [12]
            case .r1: [13]
            case .l2: [18]
            case .r2: [19]
            case .select: [48]
            case .start: [35]
            case .l3: [37]
            case .r3: [15]
            }
        }
    }

    /// What happened to a key given to a button.
    public enum Assignment: Equatable, Sendable {
        /// The key is set; `movedFrom` is the other button that had it.
        case set(movedFrom: Button?)
        /// Esc and F1 belong to the app, and a key code is 0 to 127.
        case unusable
    }

    /// Esc (the app stops waiting with it) and F1 (the game's achievements panel).
    public static let reserved: Set<Int> = [53, 122]
    public static let keyRange = 0...127

    public static let standard = KeyMap()

    private var table: [Button: [Int]]

    /// The standard keys.
    public init() {
        table = Dictionary(uniqueKeysWithValues: Button.allCases.map { ($0, $0.standardKeys) })
    }

    public static func isUsable(_ key: Int) -> Bool {
        keyRange.contains(key) && !reserved.contains(key)
    }

    public func keys(of button: Button) -> [Int] { table[button] ?? [] }

    /// The button that has this key.
    public func owner(of key: Int) -> Button? {
        Button.allCases.first { keys(of: $0).contains(key) }
    }

    /// The same keys as the engine starts with, whatever their order.
    public var isStandard: Bool { Button.allCases.allSatisfy { isStandard($0) } }

    public func isStandard(_ button: Button) -> Bool {
        Set(keys(of: button)) == Set(button.standardKeys)
    }

    /// Gives the key to the button, taking it from the button that had it. `adding` keeps the button's other keys;
    /// without it the key replaces them.
    @discardableResult
    public mutating func assign(_ key: Int, to button: Button, adding: Bool = false) -> Assignment {
        guard Self.isUsable(key) else { return .unusable }
        let before = owner(of: key)
        for other in Button.allCases { table[other]?.removeAll { $0 == key } }
        if !adding { table[button] = [] }
        table[button, default: []].append(key)
        return .set(movedFrom: before == button ? nil : before)
    }

    /// Puts a button's standard keys back. A standard key another button took comes back too.
    public mutating func reset(_ button: Button) {
        table[button] = []
        for key in button.standardKeys { assign(key, to: button, adding: true) }
    }

    public mutating func reset() { self = .standard }

    // MARK: The engine's file

    /// The file's text, or nil when the keys are the standard ones: the engine has them without a file. When it has
    /// any line it replaces every default, so all 16 buttons are written, a button with no key by its name alone.
    public var fileText: String? {
        if isStandard { return nil }
        return Button.allCases.map { button in
            ([button.rawValue] + keys(of: button).map(String.init)).joined(separator: " ")
        }.joined(separator: "\n") + "\n"
    }

    /// Reads the engine's file as the engine does: one button a line, then its key codes up to the first word that isn't a
    /// number; a line with a name it doesn't know is skipped; a key out of 0 to 127 is left out; a key on two lines
    /// goes to the last. Nil when no line is valid (the engine then keeps its defaults).
    public static func parse(_ text: String) -> KeyMap? {
        var map = KeyMap()
        var lines = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = words.first, let button = Button(rawValue: String(first)) else { continue }
            if lines == 0 { for each in Button.allCases { map.table[each] = [] } }
            lines += 1
            var keys: [Int] = []
            for word in words.dropFirst() {
                guard let key = Int(word) else { break }
                if keyRange.contains(key), !keys.contains(key) { keys.append(key) }
            }
            for key in keys { for other in Button.allCases { map.table[other]?.removeAll { $0 == key } } }
            map.table[button] = keys
        }
        return lines == 0 ? nil : map
    }

    // MARK: Saving in the profile

    /// `{"ok": [36, 76], "up": [126], ...}`. A name we don't know and a key that can't be used are left out, a key on
    /// two buttons stays on the first; anything unreadable is the standard keys. It never throws.
    public init(from decoder: any Decoder) throws {
        self.init()
        guard let stored = try? decoder.singleValueContainer().decode([String: [Int]].self),
              stored.keys.contains(where: { Button(rawValue: $0) != nil }) else { return }
        var seen: Set<Int> = []
        for button in Button.allCases {
            var keys: [Int] = []
            for key in stored[button.rawValue] ?? [] where Self.isUsable(key) && seen.insert(key).inserted { keys.append(key) }
            table[button] = keys
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: Button.allCases.map { ($0.rawValue, keys(of: $0)) }))
    }

    public static func == (a: KeyMap, b: KeyMap) -> Bool {
        Button.allCases.allSatisfy { a.keys(of: $0) == b.keys(of: $0) }
    }

    public func hash(into hasher: inout Hasher) {
        for button in Button.allCases { hasher.combine(keys(of: button)) }
    }
}

extension Profile {
    /// The controller's rumble. The raw value is the engine's `rumble=` line in `boosters.txt`. The engine has it off
    /// when there is no line (`g_level` in rumble.cpp), so Off is the default and nothing changes for an old profile.
    public enum Rumble: Int, Codable, Sendable, CaseIterable {
        case off = 0
        case light = 1
        case strong = 2
    }
}
