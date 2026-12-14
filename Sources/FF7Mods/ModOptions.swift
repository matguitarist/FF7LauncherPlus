import Foundation

/// A mod's options with their values, as the game works them out.
public enum ModOptions {
    /// One mod of a profile for this: its description and what the player chose (keys lower case).
    public struct Entry: Sendable {
        public var info: ModInfo
        public var chosen: [String: Int]

        public init(info: ModInfo, chosen: [String: Int]) {
            self.info = info
            self.chosen = chosen
        }
    }

    /// Every mod's option values after the mods' <Compatibility><Setting> rules, as GJ Materia applies them at start (and 7th Heaven
    /// at launch): another mod's option is set to the Require, or off a Forbid value. The rules are applied in passes until the values settle.
    public static func effective(_ entries: [Entry]) -> [[String: Int]] {
        func index(_ guid: String) -> Int? { entries.firstIndex { $0.info.id.trimmingCharacters(in: .whitespaces).lowercased() == guid } }
        let original = entries.map { $0.chosen.reduce(into: [String: Int]()) { $0[$1.key.lowercased()] = $1.value } }
        var values = original
        for _ in 0..<8 {
            struct Need { var require: [Int] = []; var forbid: [Int] = [] }
            var keyed: [[String]: Need] = [:]
            for (a, entry) in entries.enumerated() {
                let mine = entry.info.values(chosen: values[a])
                for setting in entry.info.settings {
                    if !setting.myID.isEmpty { guard mine[setting.myID] == setting.myValue else { continue } }
                    guard let b = index(setting.modID) else { continue }
                    let key = [String(b), setting.theirID]
                    var need = keyed[key] ?? Need()
                    if let r = setting.require { need.require.append(r) }
                    need.forbid += setting.forbid
                    keyed[key] = need
                }
            }
            var next = original
            for (key, need) in keyed {
                let target = Int(key[0])!
                guard let option = entries[target].info.option(key[1]) else { continue }
                let allowed = option.choices.map(\.value)
                let current = entries[target].info.values(chosen: next[target])[key[1]] ?? option.defaultValue
                var want = current
                if let first = need.require.first {
                    want = first
                    if need.require.contains(where: { $0 != first }) || need.forbid.contains(first) || !allowed.contains(first) { continue }
                } else if need.forbid.contains(current) {
                    guard let ok = allowed.first(where: { !need.forbid.contains($0) }) else { continue }
                    want = ok
                }
                next[target][key[1]] = want
            }
            if next == values { break }
            values = next
        }
        return entries.enumerated().map { $0.element.info.values(chosen: values[$0.offset]) }
    }

    /// The option that keeps this one from mattering: every folder this option decides is off whatever it is set to, and
    /// changing another option would turn one on. `nil` when this option works now (or decides nothing).
    public static func turnedOffBy(_ option: ModInfo.Option, in info: ModInfo, values: [String: Int], language: String = "en") -> ModInfo.Option? {
        let conditions = info.folders.compactMap(\.condition).filter { $0.optionIDs.contains(option.key) }
        guard !conditions.isEmpty else { return nil }
        func anyActive(_ values: [String: Int]) -> Bool {
            let context = ModCondition.Context(options: values, language: language)
            return conditions.contains { $0.isActive(context) }
        }
        for choice in option.choices {
            var v = values
            v[option.key] = choice.value
            if anyActive(v) { return nil }
        }
        var counts: [String: Int] = [:]
        for id in conditions.flatMap(\.optionIDs) where id != option.key { counts[id, default: 0] += 1 }
        for other in info.options.filter({ counts[$0.key] != nil }).sorted(by: { counts[$0.key]! > counts[$1.key]! }) {
            for theirs in other.choices {
                for mine in option.choices {
                    var v = values
                    v[other.key] = theirs.value
                    v[option.key] = mine.value
                    if anyActive(v) { return other }
                }
            }
        }
        return nil
    }
}
