import FF7Mods
import Foundation

/// Made-up catalog entries for snapshots and the self-test (nothing from 7th Heaven's real catalogs).
public enum CatalogFixture {
    public static let pictureAddress = "https://example.test/pictures/"

    public static func mods() -> [CatalogMod] {
        func make(_ n: Int, _ name: String, author: String, category: String, version: String, size: Int, date: String, links: [String], notes: String = "") -> CatalogMod {
            CatalogMod(id: "cccccccc-0000-0000-0000-00000000000\(n)", name: name, author: author, category: category,
                       description: "A made-up catalog entry for snapshots.\nIt changes nothing in the game.", page: "https://example.test/thread/\(n)",
                       version: version, releaseDate: date, releaseNotes: notes, previewURL: pictureAddress + "\(n).png", links: links, sizeKB: size,
                       tags: [category, "Made up"], source: n % 2 == 0 ? "sega" : "qhimm")
        }
        return [
            make(1, "Aurora Textures", author: "Sample Author", category: "Textures", version: "1.6", size: 24_000, date: "2024-05-01",
                 links: ["iros://Url/https$files.example.test/aurora.iro"], notes: "1.6: sharper menus.\n1.5: first release."),
            make(2, "Pocket Models", author: "Another Author", category: "Models", version: "2.0", size: 150_000, date: "2023-02-10", links: ["iros://GDrive/abcDEF123"]),
            make(3, "Soft Fonts", author: "Sample Author", category: "User Interface", version: "0.9", size: 900, date: "2022-08-20", links: ["iros://Url/https$files.example.test/fonts.7z"]),
            make(4, "Jobs Demo", author: "Third Author", category: "Gameplay", version: "1.0", size: 3_200, date: "2021-11-11", links: ["iros://Url/https$files.example.test/jobs.zip"]),
            make(5, "Quiet Music", author: "Another Author", category: "Music", version: "3.1.2", size: 480_000, date: "2024-09-09", links: ["iros://ExternalUrl/https$example.test/page"]),
        ]
    }

    /// The pictures of the entries, drawn.
    public static func pictures() -> [(address: String, data: Data)] {
        mods().enumerated().map { index, mod in
            (mod.previewURL, ModFixture.png(color: (0.2 + 0.12 * Double(index), 0.5, 0.7 - 0.1 * Double(index))))
        }
    }
}
