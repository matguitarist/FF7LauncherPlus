import CryptoKit
import Foundation

/// A fake copy of FF7 for tests, self-tests and snapshots: the right folders and a synthetic exe that has only the
/// header fields we check. It holds no game data and no Square Enix files.
public enum FF7Fixture {
    public enum Variant: Sendable {
        /// The 2026 Steam release.
        case valid
        /// An older release: an exe and a `data` folder, no `ff7_1.02`.
        case oldRelease
        /// The right exe, with the movies and the English kernel folders missing.
        case missingData
        /// An exe with another entry point.
        case wrongExe
    }

    /// A synthetic exe. The defaults are the 1.02 values.
    public static func exe(machine: UInt16 = 0x14C, is32Bit: Bool = true, imageBase: UInt64 = 0x400000,
                           entryRVA: UInt32 = 0xB6E0, importName: String? = "AF3DN.P", size: Int = 4096) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(size, 0x400))
        func put(_ at: Int, _ value: UInt64, _ count: Int) {
            for index in 0..<count { bytes[at + index] = UInt8((value >> (8 * UInt64(index))) & 0xFF) }
        }
        bytes[0] = 0x4D
        bytes[1] = 0x5A
        put(0x3C, 0x80, 4)
        put(0x80, 0x4550, 4)
        put(0x84, UInt64(machine), 2)
        put(0x94, is32Bit ? 0xE0 : 0xF0, 2)
        let optional = 0x98
        put(optional, is32Bit ? 0x10B : 0x20B, 2)
        put(optional + 16, UInt64(entryRVA), 4)
        if is32Bit {
            put(optional + 28, imageBase, 4)
        } else {
            put(optional + 24, imageBase, 8)
        }
        if let importName {
            for (index, byte) in importName.utf8.enumerated() { bytes[0x300 + index] = byte }
        }
        return Data(bytes)
    }

    /// The SHA-1 of some bytes, as the check writes it.
    public static func sha1(of data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Makes the copy in `folder` (the one a Steam library calls `steamapps/common/<name>`).
    @discardableResult
    public static func install(at folder: URL, variant: Variant = .valid,
                               languages: [Profile.GameLanguage] = [.en, .fr]) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if variant == .oldRelease {
            try exe().write(to: folder.appending(path: "FF7.exe"))
            try fm.createDirectory(at: folder.appending(path: "data/battle"), withIntermediateDirectories: true)
            return folder
        }
        let resources = folder.appending(path: "ff7/resources/ff7_1.02", directoryHint: .isDirectory)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try (variant == .wrongExe ? exe(entryRVA: 0x1000) : exe()).write(to: resources.appending(path: "ff7_en"))
        let data = folder.appending(path: GameCheck.dataPath, directoryHint: .isDirectory)
        for name in GameCheck.requiredData {
            if variant == .missingData, name == "movies" || name == "lang-en/kernel" { continue }
            try fm.createDirectory(at: data.appending(path: name), withIntermediateDirectories: true)
        }
        for language in languages where language != .en {
            try fm.createDirectory(at: data.appending(path: "lang-\(language.rawValue)"), withIntermediateDirectories: true)
        }
        return folder
    }
}
