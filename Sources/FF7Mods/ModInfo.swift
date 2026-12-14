import Foundation

/// A mod's description: its mod.xml, as 7th Heaven's AppWrapper/Profile.cs reads it.
public struct ModInfo: Sendable, Equatable {
    public struct Value: Sendable, Equatable, Hashable {
        public var value: Int
        public var name: String
        public var previewFile: String?
    }

    public struct Option: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable { case bool, list }
        /// As the author wrote it. Values are kept under `key`.
        public var id: String
        public var name: String
        public var description: String
        public var kind: Kind
        public var defaultValue: Int
        /// The List choices; a Bool has none and takes 0 and 1.
        public var values: [Value]
        public var previewFile: String?

        /// How profile.xml and the engine key it: lower case.
        public var key: String { id.lowercased() }
        /// Names starting with "===" are headings in 7th Heaven's list.
        public var isHeading: Bool { name.hasPrefix("===") }

        /// The values the option can take.
        public var choices: [Value] {
            kind == .list && !values.isEmpty ? values : [Value(value: 0, name: "Off"), Value(value: 1, name: "On")]
        }
    }

    public struct Folder: Sendable, Equatable {
        public var path: String
        public var condition: ModCondition?
        /// A <Conditional> folder: also checked while the game runs.
        public var isConditional: Bool
    }

    public struct FFNxEntry: Sendable, Equatable {
        public var key: String
        public var value: String
        /// Attributes: the option must hold this value for the entry to apply (option key lower case).
        public var when: [(option: String, value: Int)]

        public static func == (a: Self, b: Self) -> Bool {
            a.key == b.key && a.value == b.value && a.when.elementsEqual(b.when) { $0.option == $1.option && $0.value == $1.value }
        }
    }

    /// A <Require> or <Forbid> of another mod, with the versions it is about.
    public struct Reference: Sendable, Equatable {
        public var modID: String
        public var text: String
        public var versions: [String]
        public var minVersion: String?
        public var maxVersion: String?
    }

    /// <Compatibility><Setting>: while my option has this value, another mod's option must (or must not) have one.
    public struct Setting: Sendable, Equatable {
        public var myID: String
        public var myValue: Int
        public var modID: String
        public var theirID: String
        public var require: Int?
        public var forbid: [Int]
    }

    public var id = ""
    public var name = ""
    public var author = ""
    public var version = ""
    public var releaseDate = ""
    public var category = ""
    public var description = ""
    public var releaseNotes = ""
    public var link = ""
    public var previewFile = ""
    public var options: [Option] = []
    public var folders: [Folder] = []
    public var ffnx: [FFNxEntry] = []
    public var requires: [Reference] = []
    public var forbids: [Reference] = []
    public var settings: [Setting] = []
    /// Mod IDs (lower case) this mod must be above (Before) or below (After).
    public var before: [String] = []
    public var after: [String] = []
    /// Windows code the mod loads: "LoadLibrary: x.dll". The game can't run it.
    public var windowsCode: [String] = []
    /// The XML was damaged and only part of it was read.
    public var isPartial = false

    public init() {}

    public var needsWindowsCode: Bool { !windowsCode.isEmpty }

    /// The library id this mod takes when it is added: its mod.xml ID in lower case when that is a GUID.
    public var guid: String? {
        let text = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return UUID(uuidString: text) != nil ? text : nil
    }

    /// The option with this key, lower case.
    public func option(_ key: String) -> Option? { options.first { $0.key == key.lowercased() } }

    /// Every option's value: the default, then what the player chose (keys lower case; a value the option doesn't offer is ignored).
    public func values(chosen: [String: Int]) -> [String: Int] {
        var values: [String: Int] = [:]
        for option in options { values[option.key] = option.defaultValue }
        for (key, value) in chosen.map({ ($0.key.lowercased(), $0.value) }) where values[key] != nil { values[key] = value }
        return values
    }

    // MARK: Reading

    /// Reads a mod.xml. `nil` when it isn't a mod description at all.
    public static func parse(_ data: Data) -> ModInfo? {
        let result = XMLTree.parse(data)
        guard let root = result.root, root.name.caseInsensitiveCompare("ModInfo") == .orderedSame else { return nil }
        var info = ModInfo()
        info.isPartial = result.hadError
        info.id = root.value("ID")
        info.name = root.value("Name")
        info.author = root.value("Author")
        info.version = root.value("Version").replacingOccurrences(of: ",", with: ".")
        info.releaseDate = root.value("ReleaseDate")
        info.category = root.value("Category")
        info.description = root.value("Description")
        info.releaseNotes = root.value("ReleaseNotes")
        info.link = root.value("Link")
        info.previewFile = root.value("PreviewFile")
        for node in root.children {
            switch node.name.lowercased() {
            case "configoption":
                info.options.append(option(node))
            case "modfolder":
                info.folders.append(Folder(path: node.attribute("Folder") ?? "", condition: ModCondition.of(node), isConditional: false))
            case "conditional":
                info.folders.append(Folder(path: node.attribute("Folder") ?? "", condition: ModCondition.of(node), isConditional: true))
            case "ffnxconfig":
                for entry in node.children { info.ffnx.append(ffnx(entry)) }
            case "compatibility":
                for item in node.children {
                    switch item.name.lowercased() {
                    case "require": if let r = reference(item) { info.requires.append(r) }
                    case "forbid": if let r = reference(item) { info.forbids.append(r) }
                    case "setting": if let s = setting(item) { info.settings.append(s) }
                    default: break
                    }
                }
            case "orderconstraints":
                // Stray text between entries is ignored: only the elements count.
                for item in node.children {
                    let id = item.trimmedText.lowercased()
                    guard !id.isEmpty else { continue }
                    switch item.name.lowercased() {
                    case "before": info.before.append(id)
                    case "after": info.after.append(id)
                    default: break
                    }
                }
            case "loadlibrary", "loadassembly", "loadplugin", "loadprograms":
                info.windowsCode.append("\(node.name): \(node.trimmedText)")
            default:
                break
            }
        }
        return info
    }

    private static func option(_ node: XMLNode) -> Option {
        let type = node.value("Type").lowercased()
        let values = node.all("Option").map {
            Value(value: Int($0.attribute("Value") ?? "") ?? 0, name: $0.attribute("Name") ?? "", previewFile: $0.attribute("PreviewFile").flatMap { $0.isEmpty ? nil : $0 })
        }
        let preview = node.attribute("PreviewFile") ?? { let v = node.value("PreviewFile"); return v.isEmpty ? nil : v }()
        return Option(id: node.value("ID"), name: node.value("Name"), description: node.value("Description"),
                      kind: type == "list" || (type != "bool" && !values.isEmpty) ? .list : .bool,
                      defaultValue: Int(node.value("Default")) ?? 0, values: values, previewFile: preview)
    }

    private static func ffnx(_ node: XMLNode) -> FFNxEntry {
        let items = node.children
        let value = items.isEmpty ? node.trimmedText : items.map(\.trimmedText).joined(separator: ",")
        // The attributes are conditions only when they are numbers, as 7th Heaven reads them.
        let when = node.attributes.compactMap { key, text in Int(text.trimmingCharacters(in: .whitespaces)).map { (option: key, value: $0) } }
            .sorted { $0.option < $1.option }
        return FFNxEntry(key: node.name, value: value, when: when)
    }

    private static func reference(_ node: XMLNode) -> Reference? {
        guard let id = node.attribute("ModID")?.trimmingCharacters(in: .whitespaces).lowercased(), !id.isEmpty else { return nil }
        func clean(_ text: String?) -> String? {
            let t = text?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".") ?? ""
            return t.isEmpty ? nil : t
        }
        let versions = (node.attribute("Versions") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Reference(modID: id, text: node.trimmedText, versions: versions, minVersion: clean(node.attribute("MinVersion")), maxVersion: clean(node.attribute("MaxVersion")))
    }

    private static func setting(_ node: XMLNode) -> Setting? {
        let modID = node.value("ModID").lowercased(), their = node.value("TheirID").lowercased()
        guard !modID.isEmpty, !their.isEmpty else { return nil }
        var require: Int?
        if let text = node.child("Require")?.trimmedText {
            guard let n = Int(text) else { return nil }
            require = n
        }
        var forbid: [Int] = []
        for item in node.all("Forbid") {
            guard let n = Int(item.trimmedText) else { return nil }
            forbid.append(n)
        }
        let mine = node.value("MyValue")
        guard mine.isEmpty || Int(mine) != nil else { return nil }
        return Setting(myID: node.value("MyID").lowercased(), myValue: Int(mine) ?? 0, modID: modID, theirID: their, require: require, forbid: forbid)
    }
}

extension ModInfo {
    /// Compares two versions as 7th Heaven does, part by part: 1.10 comes after 1.9, a missing part is 0. `nil` when one isn't numbers and dots.
    public static func compareVersions(_ a: String, _ b: String) -> Int? {
        func parts(_ text: String) -> [Int]? {
            let pieces = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ".", omittingEmptySubsequences: false)
            guard !pieces.isEmpty else { return nil }
            var out: [Int] = []
            for piece in pieces {
                guard !piece.isEmpty, piece.allSatisfy(\.isASCII), piece.allSatisfy(\.isNumber), let n = Int(piece) else { return nil }
                out.append(n)
            }
            return out
        }
        guard let x = parts(a), let y = parts(b) else { return nil }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }
}

extension ModInfo.Reference {
    /// Whether this entry is about that version of the other mod. An entry with no version rules is about every version.
    public func appliesTo(version: String) -> Bool {
        let hasRange = (minVersion.map { ModInfo.compareVersions($0, $0) != nil } ?? false) || (maxVersion.map { ModInfo.compareVersions($0, $0) != nil } ?? false)
        if versions.isEmpty && !hasRange { return true }
        // The list is of decimals in 7th Heaven (1.5 is 1.50); ranges compare part by part.
        if versions.contains(where: { listed in
            if let a = Decimal(string: listed, locale: Locale(identifier: "en_US_POSIX")), let b = Decimal(string: version, locale: Locale(identifier: "en_US_POSIX")) { return a == b }
            return ModInfo.compareVersions(listed, version) == 0
        }) { return true }
        guard hasRange else { return false }
        if let min = minVersion, ModInfo.compareVersions(min, min) != nil {
            guard let c = ModInfo.compareVersions(version, min), c >= 0 else { return false }
        }
        if let max = maxVersion, ModInfo.compareVersions(max, max) != nil {
            guard let c = ModInfo.compareVersions(version, max), c <= 0 else { return false }
        }
        return true
    }

    /// "Name 1.3 to 2.0" for a message.
    public var versionText: String {
        var parts = versions
        if let lo = minVersion, let hi = maxVersion { parts.append("\(lo) to \(hi)") } else if let lo = minVersion { parts.append("\(lo)+") } else if let hi = maxVersion { parts.append("up to \(hi)") }
        return parts.joined(separator: ", ")
    }
}
