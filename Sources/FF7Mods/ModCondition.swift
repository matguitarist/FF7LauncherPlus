import Foundation

/// 7th Heaven's ActiveWhen: which of a mod's folders (and FFNx settings) apply, from its option values and the game language.
public indirect enum ModCondition: Sendable, Equatable {
    case and([ModCondition])
    case or([ModCondition])
    case not(ModCondition?)
    /// "optionid op number", op one of = != < > <= >=.
    case option(String)
    case language(String)

    /// What a condition reads: option values by lower-case ID, the game language ("en"), and FFNx's own numbers by
    /// "ffnx_<key>" (a missing one counts as 0, as in 7th Heaven).
    public struct Context: Sendable {
        public var options: [String: Int]
        public var language: String
        public var ffnx: [String: Int]

        public init(options: [String: Int], language: String = "en", ffnx: [String: Int] = [:]) {
            self.options = options
            self.language = language
            self.ffnx = ffnx
        }
    }

    public func isActive(_ context: Context) -> Bool {
        switch self {
        case .and(let items): items.allSatisfy { $0.isActive(context) }
        case .or(let items): items.contains { $0.isActive(context) }
        case .not(let item): item.map { !$0.isActive(context) } ?? false
        case .language(let language): language.lowercased() == context.language.lowercased()
        case .option(let spec): Self.specHolds(spec, context)
        }
    }

    /// The option IDs this condition reads, lower case, in order of appearance.
    public var optionIDs: [String] {
        switch self {
        case .and(let items), .or(let items): items.flatMap(\.optionIDs)
        case .not(let item): item?.optionIDs ?? []
        case .language: []
        case .option(let spec): Self.parse(spec).map { [$0.id] } ?? []
        }
    }

    static func parse(_ spec: String) -> (id: String, op: String, value: Int)? {
        let text = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: "!=|<=|>=|=|<|>", options: .regularExpression) else { return nil }
        let id = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
        let number = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, let value = Int(number) else { return nil }
        return (id, String(text[range]), value)
    }

    /// 7th Heaven compares the written number against the option: "x < 3" holds when 3 < x (ProfileItem.IsConfigActive).
    static func specHolds(_ spec: String, _ context: Context) -> Bool {
        if spec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard let (id, op, literal) = parse(spec) else { return false }
        let current: Int
        if let value = context.options[id] {
            current = value
        } else if id.hasPrefix("ffnx_") {
            current = context.ffnx[id] ?? 0
        } else {
            return false
        }
        switch op {
        case "=": return literal == current
        case "!=": return literal != current
        case "<": return literal < current
        case ">": return literal > current
        case "<=": return literal <= current
        case ">=": return literal >= current
        default: return false
        }
    }

    // MARK: Reading

    static func read(_ node: XMLNode) -> ModCondition {
        switch node.name.lowercased() {
        case "and": return .and(node.children.map(read))
        case "or": return .or(node.children.map(read))
        case "not": return .not(node.children.first.map(read))
        case "gamelanguage": return .language(node.trimmedText)
        default: return .option(node.trimmedText)
        }
    }

    /// A folder's condition: a nested <ActiveWhen> (its first element), else the ActiveWhen attribute, else nil (always).
    static func of(_ node: XMLNode) -> ModCondition? {
        if let nested = node.child("ActiveWhen") {
            return nested.children.first.map(read)
        }
        if let attribute = node.attribute("ActiveWhen") { return .option(attribute) }
        return nil
    }
}
