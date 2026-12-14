import Foundation

/// Versions of catalog mods, compared as 7th Heaven does (its versions are decimal numbers: 1.596 is older than 1.6).
/// A version with several dots is compared number by number. A version that is neither is unreadable.
public enum ModVersion {
    /// The parts of a version when it is only digits and dots; nil when it isn't.
    static func decimal(_ text: String) -> Decimal? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, t.count <= 30, t.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), t.filter({ $0 == "." }).count <= 1,
              t.first != ".", t.last != "." else { return nil }
        return Decimal(string: t, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func dotted(_ text: String) -> [Int]? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let pieces = t.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count >= 2, pieces.count <= 8 else { return nil }
        var out: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.count <= 9, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
            out.append(n)
        }
        return out
    }

    /// -1, 0 or 1; nil when either version can't be read (then no update is offered).
    public static func compare(_ a: String, _ b: String) -> Int? {
        if let x = decimal(a), let y = decimal(b) { return x < y ? -1 : (x == y ? 0 : 1) }
        let x = dotted(a) ?? decimal(a).map { _ in [] as [Int] }, y = dotted(b) ?? decimal(b).map { _ in [] as [Int] }
        guard x != nil, y != nil else { return nil }
        // One side has several dots: compare number by number, a decimal as its two parts ("1.6" is 1, 6).
        func parts(_ text: String) -> [Int]? {
            if let d = dotted(text) { return d }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            let pieces = t.split(separator: ".", omittingEmptySubsequences: false)
            guard !pieces.isEmpty, pieces.count <= 2, pieces.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            return pieces.compactMap { Int($0) }
        }
        guard let p = parts(a), let q = parts(b) else { return nil }
        for i in 0..<max(p.count, q.count) {
            let l = i < p.count ? p[i] : 0, r = i < q.count ? q[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    /// Whether `candidate` is newer than `installed`. False when either can't be read.
    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, installed) == 1
    }
}
