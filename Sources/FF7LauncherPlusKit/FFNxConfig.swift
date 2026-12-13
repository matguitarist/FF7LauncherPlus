import Foundation

/// Key-level edits of FFNx's `FFNx.toml`: a "key = value" line gets its value changed, everything else (comments, blank
/// lines, other keys, line endings) is left byte for byte. A key that isn't there is added.
public enum FFNxConfig {
    /// `toml` with these keys set. A key is matched on lines that aren't comments; a trailing "# comment" after an
    /// unquoted value is kept. A key that is absent is added before the first [table] header, or at the end.
    public static func set(_ toml: String, _ edits: [(key: String, value: String)]) -> String {
        var lines = toml.components(separatedBy: "\n")
        for (key, value) in edits {
            var found = false
            for index in lines.indices {
                if let replaced = replace(lines[index], key: key, value: value) {
                    lines[index] = replaced
                    found = true
                }
            }
            if found { continue }
            let newline = toml.contains("\r\n") ? "\r" : ""
            let line = "\(key) = \(value)\(newline)"
            if let header = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }) {
                lines.insert(line, at: header)
            } else if lines.last == "" {
                lines.insert(line, at: lines.count - 1)
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The line with its value replaced, or nil when it isn't a "key = value" line for this key.
    private static func replace(_ line: String, key: String, value: String) -> String? {
        let carriage = line.hasSuffix("\r") ? "\r" : ""
        let body = carriage.isEmpty ? line : String(line.dropLast())
        let trimmed = body.drop { $0 == " " || $0 == "\t" }
        guard !trimmed.hasPrefix("#"), let equals = trimmed.firstIndex(of: "="),
              trimmed[..<equals].trimmingCharacters(in: .whitespaces) == key else { return nil }
        let indent = body.prefix(body.count - trimmed.count)
        let rest = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        var comment = ""
        if !rest.hasPrefix("\""), !rest.hasPrefix("'"), let hash = rest.firstIndex(of: "#") {
            comment = " " + rest[hash...]
        }
        return "\(indent)\(key) = \(value)\(comment)\(carriage)"
    }

    /// The game_language value for a language.
    public static func gameLanguage(_ language: Profile.GameLanguage) -> Int {
        switch language {
        case .en: 1
        case .fr: 2
        case .de: 3
        case .es: 4
        }
    }
}
