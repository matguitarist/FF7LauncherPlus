import Foundation

/// What the mods that are on ask of FFNx's settings (their <FFNxConfig>), turned into key edits for FFNx.toml.
public enum ModFFNx {
    /// One mod, with the option values it runs with.
    public struct Source: Sendable {
        public var name: String
        public var info: ModInfo
        public var values: [String: Int]

        public init(name: String, info: ModInfo, values: [String: Int]) {
            self.name = name
            self.info = info
            self.values = values
        }
    }

    public struct Edit: Sendable, Equatable {
        public var key: String
        /// The TOML text of the value.
        public var value: String
        public var mod: String
    }

    public struct Skipped: Sendable, Equatable {
        public enum Reason: Sendable, Equatable { case blocked, notInTemplate, wrongType, condition }
        public var key: String
        public var mod: String
        public var reason: Reason
    }

    /// Keys a mod may never set: the window is the Mac side's job.
    public static let blockedKeys: Set<String> = ["fullscreen"]

    /// The edits of mods given from the highest to the lowest: lowest first, so the top mod's value wins. `protected` are the
    /// keys the player set explicitly (they are skipped). Only keys the template has are set, each in the template's own type.
    public static func edits(sources: [Source], template: String, protected: Set<String>) -> (edits: [Edit], skipped: [Skipped]) {
        let known = templateValues(template)
        var chosen: [String: Edit] = [:]
        var order: [String] = []
        var skipped: [Skipped] = []
        for source in sources.reversed() {
            for entry in source.info.ffnx {
                let key = entry.key
                if !entry.when.allSatisfy({ (source.values[$0.option.lowercased()] ?? 0) == $0.value }) {
                    skipped.append(Skipped(key: key, mod: source.name, reason: .condition))
                    continue
                }
                if blockedKeys.contains(key) || protected.contains(key) { skipped.append(Skipped(key: key, mod: source.name, reason: .blocked)); continue }
                guard let current = known[key] else { skipped.append(Skipped(key: key, mod: source.name, reason: .notInTemplate)); continue }
                guard let value = format(entry.value, like: current, key: key) else {
                    skipped.append(Skipped(key: key, mod: source.name, reason: current.hasPrefix("\"") ? .blocked : .wrongType))
                    continue
                }
                if chosen[key] == nil { order.append(key) }
                chosen[key] = Edit(key: key, value: value, mod: source.name)
            }
        }
        return (order.compactMap { chosen[$0] }, skipped)
    }

    /// The value text of every "key = value" line of the template, outside comments.
    static func templateValues(_ toml: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in toml.components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.hasPrefix("#"), !text.hasPrefix("["), let equals = text.firstIndex(of: "=") else { continue }
            let key = text[..<equals].trimmingCharacters(in: .whitespaces)
            var value = text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !value.hasPrefix("\""), let hash = value.firstIndex(of: "#") { value = value[..<hash].trimmingCharacters(in: .whitespaces) }
            if values[key] == nil { values[key] = value }
        }
        return values
    }

    /// The TOML text for a mod's value, in the type the template's value has; nil when it doesn't fit or is unsafe.
    /// "null" in a string setting is the text null, as GJ Materia's launcher writes it (it points FFNx's hext folder nowhere).
    static func format(_ raw: String, like current: String, key: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.hasPrefix("\"") || current.hasPrefix("'") {
            guard isSafeText(value, key: key) else { return nil }
            return quote(value)
        }
        if current == "true" || current == "false" {
            let lower = value.lowercased()
            return lower == "true" || lower == "false" ? lower : nil
        }
        if current.hasPrefix("[") {
            if value.hasPrefix("[") { return value.contains("\n") ? nil : value }
            let items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if items.allSatisfy({ Double($0) != nil }) { return "[" + items.joined(separator: ", ") + "]" }
            guard items.allSatisfy({ isSafeText($0, key: key) }) else { return nil }
            return "[" + items.map(quote).joined(separator: ", ") + "]"
        }
        guard let number = Double(value), number.isFinite, !value.contains("\n") else { return nil }
        return value
    }

    static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Text that may become a string setting: one line, and a path stays inside the mod or game folder.
    static func isSafeText(_ text: String, key: String) -> Bool {
        _ = key
        if text.contains("\n") || text.contains("\r") || text.unicodeScalars.contains(where: { $0.value < 0x20 }) { return false }
        if text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("\\") || text.contains("..") { return false }
        if text.count >= 2, text[text.index(after: text.startIndex)] == ":" { return false }
        return true
    }
}
