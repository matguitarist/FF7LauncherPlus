import CryptoKit
import Foundation

/// How the game is built (S-003, S-004): the pinned engine, the tools, and our patches in the order they apply.
/// Changing any pin, tool or patch changes `fingerprint`; a test holds the expected value, so `version` has to be
/// bumped in the same commit (`docs/research/engine.md`, `engine/README.md`).
public struct BuildRecipe: Sendable, Equatable {
    /// Which tree a patch applies to.
    public enum Target: String, Sendable, Equatable {
        /// The GJ Materia clone.
        case clone
        /// `external/FFNx`, which `tools/setup_mac.sh` resets.
        case ffnx
    }

    /// When a patch applies.
    public enum Stage: String, Sendable, Equatable {
        case afterClone
        /// After `tools/setup_mac.sh`, which resets the clone it patches.
        case afterSetup
    }

    public struct Patch: Sendable, Equatable {
        public var name: String
        /// The file in the patches folder.
        public var file: String
        public var target: Target
        public var stage: Stage

        public init(name: String, file: String, target: Target, stage: Stage) {
            self.name = name
            self.file = file
            self.target = target
            self.stage = stage
        }
    }

    /// A tool downloaded as an archive and unpacked into `Tools/`.
    public struct Tool: Sendable, Equatable {
        public var name: String
        public var version: String
        public var url: URL
        public var sha256: String
        /// The executable inside the unpacked archive.
        public var executable: String

        public init(name: String, version: String, url: URL, sha256: String, executable: String) {
            self.name = name
            self.version = version
            self.url = url
            self.sha256 = sha256
            self.executable = executable
        }

        public var folderName: String { "\(name)-\(version)" }
    }

    /// A Python wheel, installed into our own venv from the checked file, never from an index.
    public struct Wheel: Sendable, Equatable {
        public var name: String
        public var version: String
        public var url: URL
        public var sha256: String

        public init(name: String, version: String, url: URL, sha256: String) {
            self.name = name
            self.version = version
            self.url = url
            self.sha256 = sha256
        }

        public var fileName: String { url.lastPathComponent }
    }

    /// A short "what changed" for the player, shown when a game from an older recipe can be rebuilt (S-021).
    /// Not part of the fingerprint. Each recipe that changes the game says what is better in it.
    public struct ChangeNote: Sendable, Equatable {
        public var en: String
        public var fr: String

        public init(en: String, fr: String) {
            self.en = en
            self.fr = fr
        }

        /// The text for a language code ("fr", "fr-CA"); English for any other.
        public func text(for language: String) -> String { language.lowercased().hasPrefix("fr") ? fr : en }
    }

    /// Changes whenever the recipe does. Names the folder of the built game.
    public var version: String
    public var repository: URL
    /// GJ Materia, pinned.
    public var commit: String
    /// `nfsu2-recompiled`, pinned by patch 00 (it follows `main` upstream).
    public var nfsu2Commit: String
    public var patches: [Patch]
    public var cmake: Tool
    public var ninja: Tool
    public var capstone: Wheel
    public var whatChanged: ChangeNote

    public init(version: String, repository: URL, commit: String, nfsu2Commit: String, patches: [Patch],
                whatChanged: ChangeNote = ChangeNote(en: "", fr: ""),
                cmake: Tool = BuildRecipe.current.cmake, ninja: Tool = BuildRecipe.current.ninja,
                capstone: Wheel = BuildRecipe.current.capstone) {
        self.version = version
        self.repository = repository
        self.commit = commit
        self.nfsu2Commit = nfsu2Commit
        self.patches = patches
        self.whatChanged = whatChanged
        self.cmake = cmake
        self.ninja = ninja
        self.capstone = capstone
    }

    public static let current = BuildRecipe(
        version: "2026.12.12.1",
        repository: URL(string: "https://github.com/goodjoeth/gj-materia.git")!,
        commit: "7e530059e5adec02449da6e5c3ff330a68998675",
        nfsu2Commit: "71d6c7f8ce08b7797ad09ab1071a3b6073756bc6",
        patches: [
            Patch(name: "00-pin-nfsu2", file: "00-pin-nfsu2.patch", target: .clone, stage: .afterClone),
            Patch(name: "01-snowboard-thiscall", file: "01-snowboard-thiscall.patch", target: .clone, stage: .afterClone),
            Patch(name: "03-fullscreen", file: "03-fullscreen.patch", target: .clone, stage: .afterClone),
            Patch(name: "02-ffnx-snowboard-hook", file: "02-ffnx-snowboard-hook.patch", target: .ffnx, stage: .afterSetup),
        ],
        whatChanged: ChangeNote(
            en: "The Icicle Inn snowboard run no longer crashes, and the game starts in full screen when you ask for it.",
            fr: "La course de snowboard d’Icicle Inn ne plante plus, et le jeu démarre en plein écran quand vous le demandez."),
        cmake: Tool(
            name: "cmake", version: "4.5.1",
            url: URL(string: "https://github.com/Kitware/CMake/releases/download/v4.5.1/cmake-4.5.1-macos-universal.tar.gz")!,
            sha256: "e1fb288543e4eb2a410e385ecebc64323bda51f0205782f2b094ccd5d572ca2d",
            executable: "cmake-4.5.1-macos-universal/CMake.app/Contents/bin/cmake"),
        ninja: Tool(
            name: "ninja", version: "1.13.2",
            url: URL(string: "https://github.com/ninja-build/ninja/releases/download/v1.13.2/ninja-mac.zip")!,
            sha256: "c99048673aa765960a99cf10c6ddb9f1fad506099ff0a0e137ad8960a88f321b",
            executable: "ninja"),
        capstone: Wheel(
            name: "capstone", version: "5.0.7",
            url: URL(string: "https://files.pythonhosted.org/packages/8f/43/29cd1dbdb2b55bf339bca36444809503b8311dcc04898726a7e35b47ac86/capstone-5.0.7-py3-none-macosx_11_0_arm64.whl")!,
            sha256: "acb89f5bf6f625745a104a3a44819d3acea173228055c1eadc60d2282ae490bb"))

    /// Compares two recipe versions (dotted numbers such as 2026.12.12.1) number by number, never as text:
    /// 2026.12.9 is older than 2026.12.12, and 2026.12.12 equals 2026.12.12.0.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func numbers(_ text: String) -> [Int] { text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0.filter(\.isNumber)) ?? 0 } }
        let left = numbers(a), right = numbers(b)
        for index in 0..<max(left.count, right.count) {
            let x = index < left.count ? left[index] : 0, y = index < right.count ? right[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// True when `version` is an older recipe than `other`.
    public static func isOlder(_ version: String, than other: String) -> Bool { compare(version, other) == .orderedAscending }

    /// SHA-256 over the pins, the tools' hashes and the patches' contents (read from `patchesFolder`), in order.
    /// The version is not part of it: a test ties the two together.
    public func fingerprint(patchesFolder: URL) throws -> String {
        var lines = ["repository=\(repository.absoluteString)", "commit=\(commit)", "nfsu2=\(nfsu2Commit)",
                     "\(cmake.name)=\(cmake.version) \(cmake.url.absoluteString) \(cmake.sha256)",
                     "\(ninja.name)=\(ninja.version) \(ninja.url.absoluteString) \(ninja.sha256)",
                     "\(capstone.name)=\(capstone.version) \(capstone.url.absoluteString) \(capstone.sha256)"]
        for patch in patches {
            let data = try Data(contentsOf: patchesFolder.appending(path: patch.file))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            lines.append("patch \(patch.name) \(patch.target.rawValue) \(patch.stage.rawValue) \(hash)")
        }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
