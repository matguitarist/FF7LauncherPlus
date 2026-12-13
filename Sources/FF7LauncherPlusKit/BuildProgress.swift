import Foundation

/// The steps the player sees, in order. Weighted by the times measured in `docs/research/engine.md`: the app's own
/// build on an M4 Mac with nothing else running took 12 min 42 s (libraries 62 s, toolkits 131 s, translating 54 s, FFmpeg 39 s,
/// shaders 192 s, compiling 275 s); the first trial, with another build running, took 18 min.
public enum BuildStep: Int, CaseIterable, Sendable, Comparable, Codable {
    /// Our tools: CMake, Ninja, Python.
    case tools
    /// The engine at its pinned commit, and our first patches.
    case sources
    /// `tools/fetch_deps_mac.sh`.
    case libraries
    /// `tools/setup_mac.sh`, our patch in FFNx.
    case toolkits
    /// build_mac.sh 1 to 3: the tools check and the game's files.
    case gameFiles
    /// build_mac.sh 4.
    case translating
    /// build_mac.sh 5.
    case movies
    /// build_mac.sh 6.
    case shaders
    /// build_mac.sh 7.
    case compiling
    /// build_mac.sh 8, then our check of the result.
    case checking
    /// Copying the game into the data folder.
    case saving

    public static func < (a: BuildStep, b: BuildStep) -> Bool { a.rawValue < b.rawValue }

    /// How long it takes on a fast Mac, in seconds.
    public var expectedSeconds: Double {
        switch self {
        case .tools: 60
        case .sources: 10
        case .libraries: 65
        case .toolkits: 135
        case .gameFiles: 10
        case .translating: 60
        case .movies: 45
        case .shaders: 195
        case .compiling: 285
        case .checking: 5
        case .saving: 10
        }
    }

    public static var totalSeconds: Double { allCases.map(\.expectedSeconds).reduce(0, +) }
}

/// Where the bar is, from the step and the time spent in it. Inside a step it moves with the clock but stops at
/// 95% of the step, so a slow step waits for its end instead of passing it.
public enum BuildEstimate {
    public static let stepCeiling = 0.95

    /// 0 to 1.
    public static func fraction(step: BuildStep, elapsed: TimeInterval) -> Double {
        let before = BuildStep.allCases.filter { $0 < step }.map(\.expectedSeconds).reduce(0, +)
        return (before + inside(step, elapsed: elapsed)) / BuildStep.totalSeconds
    }

    /// Seconds of the step done so far, never more than 95% of it.
    public static func inside(_ step: BuildStep, elapsed: TimeInterval) -> Double {
        min(max(elapsed, 0), step.expectedSeconds * stepCeiling)
    }

    public static func secondsLeft(step: BuildStep, elapsed: TimeInterval) -> Double {
        BuildStep.totalSeconds * (1 - fraction(step: step, elapsed: elapsed))
    }
}

/// What the tools print.
public enum BuildOutput {
    /// The line without its colors and cursor codes (build_mac.sh bolds its headings).
    public static func plain(_ line: String) -> String {
        var result = ""
        var iterator = line.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            if scalar == "\u{1B}" {
                // ESC [ parameters letter
                guard let next = iterator.next(), next == "[" else { continue }
                while let code = iterator.next() {
                    if (0x40...0x7E).contains(code.value) { break }
                }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The number of a build_mac.sh heading, "== 4/8 translating the game's code (the lift)" gives 4.
    public static func stage(of line: String) -> Int? {
        let text = plain(line)
        guard text.hasPrefix("== ") else { return nil }
        let rest = text.dropFirst(3)
        let parts = rest.prefix { !$0.isWhitespace }.split(separator: "/")
        guard parts.count == 2, parts[1] == "8", let n = Int(parts[0]), (1...8).contains(n) else { return nil }
        return n
    }

    /// The step a build_mac.sh heading starts. Stages 2 and 3 belong to `gameFiles`, which stage 1 started.
    public static func step(of line: String) -> BuildStep? {
        switch stage(of: line) {
        case 1: .gameFiles
        case 4: .translating
        case 5: .movies
        case 6: .shaders
        case 7: .compiling
        case 8: .checking
        default: nil
        }
    }
}
