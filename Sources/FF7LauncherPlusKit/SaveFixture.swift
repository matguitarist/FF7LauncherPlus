import Foundation

/// Made-up save files for tests, snapshots and the self-test (S-022). Never a real save, never from the pack.
public enum SaveFixture {
    public struct Spec: Sendable {
        public var number: Int?
        public var name: String?
        public var saves: Int
        public var level: Int
        public var seconds: Int
        public var place: String
        public var damaged: [Int] = []

        public init(number: Int?, name: String? = nil, saves: Int, level: Int, seconds: Int, place: String, damaged: [Int] = []) {
            self.number = number
            self.name = name
            self.saves = saves
            self.level = level
            self.seconds = seconds
            self.place = place
            self.damaged = damaged
        }

        public var fileName: String { name ?? number.map(SaveImport.fileName) ?? "save.ff7" }

        public var data: Data {
            let list = (0..<saves).map { SaveFile.Made(level: max(1, level - $0), seconds: max(0, seconds - $0 * 540), place: $0 == 0 ? place : "Nibelheim") }
            return SaveFile.made(list, damaged: damaged)
        }
    }

    /// A pack as people share them: game 1 and 2 full, one with two damaged saves, one with nothing usable, one by another name.
    public static let pack: [Spec] = [
        Spec(number: 0, saves: 15, level: 43, seconds: 21 * 3600 + 14 * 60, place: "Icicle Inn"),
        Spec(number: 1, saves: 12, level: 27, seconds: 9 * 3600 + 2 * 60, place: "Kalm"),
        Spec(number: 2, saves: 15, level: 36, seconds: 15 * 3600 + 40 * 60, place: "Gold Saucer", damaged: [3, 9]),
        Spec(number: 3, saves: 7, level: 12, seconds: 3 * 3600 + 5 * 60, place: "Midgar"),
        Spec(number: 4, saves: 0, level: 1, seconds: 0, place: "", damaged: [0, 1]),
        Spec(number: 5, saves: 15, level: 50, seconds: 33 * 3600 + 9 * 60, place: "Corel Prison"),
        Spec(number: nil, name: "Old game.ff7", saves: 4, level: 20, seconds: 5 * 3600, place: "Fort Condor"),
    ]

    /// Writes the specs as files in `folder` (made if needed) and returns their URLs.
    @discardableResult
    public static func write(_ specs: [Spec] = pack, in folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try specs.map { spec in
            let url = folder.appending(path: spec.fileName)
            try spec.data.write(to: url)
            return url
        }
    }
}
