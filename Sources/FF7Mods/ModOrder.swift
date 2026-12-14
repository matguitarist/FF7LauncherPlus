import Foundation

/// What the load order and a mod's compatibility entries say, as 7th Heaven and the game read them.
/// A list is in load order: the first mod wins.
public enum ModOrder {
    /// A mod of a list, as far as order and compatibility care.
    public struct Item: Sendable, Equatable {
        public var id: String
        public var name: String
        public var isOn: Bool
        public var info: ModInfo?

        public init(id: String, name: String, isOn: Bool, info: ModInfo?) {
            self.id = id
            self.name = name
            self.isOn = isOn
            self.info = info
        }

        var guid: String? { info?.id.trimmingCharacters(in: .whitespaces).lowercased().nonEmpty }
    }

    public enum Problem: Sendable, Equatable {
        /// <Require>: the other mod isn't in the library or isn't on (`name` is its name, or the author's words).
        case needs(name: String, versions: String)
        /// <Forbid>: the other mod is on.
        case conflicts(name: String)
        /// <Before>: this mod must be above that one.
        case mustBeAbove(name: String)
        /// <After>: this mod must be below that one.
        case mustBeBelow(name: String)
    }

    // MARK: The game's own reordering

    /// What the game does with a list when it starts (GJ Materia's mods.cpp, 7th Heaven's AutoSortBasedOnCategory): each mod in
    /// turn is moved below its After mods, then above its Before mods, when it isn't already. Only mods that are on are loaded.
    /// Returns the ids in the order the game ends up with, and the moves it made.
    public static func engineOrder(_ items: [Item]) -> (ids: [String], moves: [(who: String, other: String, below: Bool)]) {
        var pending = items.filter(\.isOn)
        var moves: [(String, String, Bool)] = []
        func index(ofGUID guid: String) -> Int? { pending.firstIndex { $0.guid == guid } }
        for who in items.filter(\.isOn) {
            guard let info = who.info else { continue }
            func move(_ other: String, below: Bool) {
                guard let o = index(ofGUID: other), let me = pending.firstIndex(where: { $0.id == who.id }), o != me,
                      !(below ? o < me : o > me) else { return }
                let item = pending.remove(at: me)
                let to = index(ofGUID: other)!
                pending.insert(item, at: below ? to + 1 : to)
                moves.append((who.id, pending[below ? to : to + 1].id, below))
            }
            for id in info.after { move(id, below: true) }
            for id in info.before { move(id, below: false) }
        }
        return (pending.map(\.id), moves)
    }

    // MARK: Problems

    /// The problems of each mod that is on, by id. Nothing blocks: Play counts them.
    public static func problems(_ items: [Item], library: [Item]? = nil) -> [String: [Problem]] {
        let everything = library ?? items
        func byGUID(_ guid: String) -> Item? { everything.first { $0.guid == guid } }
        var result: [String: [Problem]] = [:]
        let on = items.filter(\.isOn)
        for item in on {
            guard let info = item.info else { continue }
            var list: [Problem] = []
            for need in info.requires {
                let other = byGUID(need.modID)
                let present = on.first { $0.guid == need.modID }
                if let present, need.appliesTo(version: present.info?.version ?? "") || need.versions.isEmpty && need.minVersion == nil && need.maxVersion == nil {
                    continue
                }
                list.append(.needs(name: other?.name ?? (need.text.isEmpty ? need.modID : need.text), versions: present == nil ? "" : need.versionText))
            }
            for forbid in info.forbids {
                guard let other = on.first(where: { $0.guid == forbid.modID }), other.id != item.id,
                      forbid.appliesTo(version: other.info?.version ?? "") else { continue }
                list.append(.conflicts(name: other.name))
            }
            let position = items.firstIndex { $0.id == item.id } ?? 0
            for id in info.before {
                if let other = on.first(where: { $0.guid == id }), let at = items.firstIndex(where: { $0.id == other.id }), at < position {
                    list.append(.mustBeAbove(name: other.name))
                }
            }
            for id in info.after {
                if let other = on.first(where: { $0.guid == id }), let at = items.firstIndex(where: { $0.id == other.id }), at > position {
                    list.append(.mustBeBelow(name: other.name))
                }
            }
            if !list.isEmpty { result[item.id] = list }
        }
        return result
    }

    // MARK: Fix Order

    public enum Fix: Equatable, Sendable {
        /// The ids in their new order (the same as before when nothing was wrong).
        case sorted([String])
        /// The rules loop: these mods can't all be satisfied. The order is left alone.
        case cycle([String])
    }

    /// A stable sort that meets every Before and After between the mods of the list (on or off): a mod keeps its place
    /// unless a rule says otherwise. Reports the mods of a cycle instead of looping.
    public static func fix(_ items: [Item]) -> Fix {
        let count = items.count
        var outgoing = [[Int]](repeating: [], count: count)
        var incoming = [Int](repeating: 0, count: count)
        func index(_ guid: String) -> Int? { items.firstIndex { $0.guid == guid } }
        func edge(_ from: Int, _ to: Int) {
            guard from != to, !outgoing[from].contains(to) else { return }
            outgoing[from].append(to)
            incoming[to] += 1
        }
        for (i, item) in items.enumerated() {
            for id in item.info?.before ?? [] { if let o = index(id) { edge(i, o) } }
            for id in item.info?.after ?? [] { if let o = index(id) { edge(o, i) } }
        }
        var placed = [Bool](repeating: false, count: count)
        var order: [Int] = []
        while order.count < count {
            guard let next = (0..<count).first(where: { !placed[$0] && incoming[$0] == 0 }) else {
                return .cycle((0..<count).filter { !placed[$0] }.map { items[$0].name })
            }
            placed[next] = true
            order.append(next)
            for to in outgoing[next] { incoming[to] -= 1 }
        }
        return .sorted(order.map { items[$0].id })
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
