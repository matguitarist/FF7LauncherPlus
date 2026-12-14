import Foundation

/// A mod of 7th Heaven's catalog: what its qhimm.xml or sega.xml says about its latest version.
public struct CatalogMod: Sendable, Equatable, Hashable, Identifiable, Codable {
    /// The mod's ID in lower case (a GUID). It is what a mod.xml's ID matches.
    public var id: String
    public var name: String
    public var author: String
    public var category: String
    public var description: String
    /// The mod's own web page (a forum thread, a repository), as written.
    public var page: String
    public var version: String
    public var releaseDate: String
    public var releaseNotes: String
    /// The picture's address as written; only https ones are ever fetched.
    public var previewURL: String
    /// Download links of the latest version, in the order to try: `iros://Url/…`, `iros://GDrive/…`, others.
    public var links: [String]
    /// The catalog says kilobytes.
    public var sizeKB: Int
    public var tags: [String]
    /// Which catalog it came from ("qhimm" or "sega").
    public var source: String

    public init(id: String, name: String, author: String = "", category: String = "", description: String = "", page: String = "", version: String = "",
                releaseDate: String = "", releaseNotes: String = "", previewURL: String = "", links: [String] = [], sizeKB: Int = 0, tags: [String] = [], source: String = "qhimm") {
        self.id = id; self.name = name; self.author = author; self.category = category; self.description = description; self.page = page
        self.version = version; self.releaseDate = releaseDate; self.releaseNotes = releaseNotes; self.previewURL = previewURL; self.links = links
        self.sizeKB = sizeKB; self.tags = tags; self.source = source
    }

    public var sizeBytes: Int64 { Int64(max(0, sizeKB)) * 1024 }
}

/// Reading the catalogs: no network here.
public enum ModCatalog {
    public struct Parsed: Sendable, Equatable {
        public var name: String
        public var mods: [CatalogMod]
    }

    /// The most bytes of a catalog we read.
    public static let byteLimit = 16 << 20

    /// A catalog: <Catalog><Mods><Mod>…. `nil` when it isn't one, was cut short or damaged, or lists no mod: such a reply is never kept.
    /// A mod with no name, or whose ID isn't plain letters, digits and dashes, is left out: the ID names its download folder.
    public static func parse(_ data: Data, source: String) -> Parsed? {
        guard data.count <= byteLimit else { return nil }
        let tree = XMLTree.parse(data)
        guard !tree.hadError, let root = tree.root, root.name.caseInsensitiveCompare("Catalog") == .orderedSame,
              let mods = root.child("Mods") else { return nil }
        var list: [CatalogMod] = []
        var seen: Set<String> = []
        for node in mods.all("Mod") {
            let id = node.value("ID").lowercased()
            let name = node.value("Name")
            let plainID = !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            guard plainID, !name.isEmpty, seen.insert(id).inserted else { continue }
            let latest = node.child("LatestVersion")
            list.append(CatalogMod(
                id: id, name: name, author: node.value("Author"), category: node.value("Category"), description: node.value("Description"),
                page: node.value("Link"), version: latest?.value("Version").replacingOccurrences(of: ",", with: ".") ?? "",
                releaseDate: latest?.value("ReleaseDate") ?? "", releaseNotes: latest?.value("ReleaseNotes") ?? "",
                previewURL: latest?.value("PreviewImage") ?? "",
                links: latest?.all("Link").map(\.trimmedText).filter { !$0.isEmpty } ?? [],
                sizeKB: Int(latest?.value("DownloadSize") ?? "") ?? 0,
                tags: node.child("Tags")?.all("string").map(\.trimmedText).filter { !$0.isEmpty } ?? [], source: source))
        }
        guard !list.isEmpty else { return nil }
        return Parsed(name: root.attribute("name") ?? source, mods: list)
    }

    /// Several catalogs as one list. A mod in two of them is listed once, with the newer version (the first catalog's when the
    /// versions are the same or can't be compared). By name.
    public static func merge(_ catalogs: [[CatalogMod]]) -> [CatalogMod] {
        var byID: [String: CatalogMod] = [:]
        for list in catalogs {
            for mod in list {
                if let have = byID[mod.id] {
                    if ModVersion.isNewer(mod.version, than: have.version) { byID[mod.id] = mod }
                } else {
                    byID[mod.id] = mod
                }
            }
        }
        return byID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func categories(of mods: [CatalogMod]) -> [String] {
        Array(Set(mods.map(\.category).filter { !$0.isEmpty })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public enum Sort: Sendable, Equatable { case name, newest, size }

    /// The mods that match the words (in the name, author, category, description or tags, any case, any accent) and the category, sorted.
    public static func filter(_ mods: [CatalogMod], query: String, category: String?, sort: Sort) -> [CatalogMod] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var out = mods.filter { mod in
            if let category, mod.category != category { return false }
            guard !words.isEmpty else { return true }
            let hay = ([mod.name, mod.author, mod.category, mod.description] + mod.tags).joined(separator: "\n")
            return words.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        switch sort {
        case .name: break
        case .newest: out.sort { ($0.releaseDate, $0.name) > ($1.releaseDate, $1.name) }
        case .size: out.sort { ($0.sizeKB, $1.name) > ($1.sizeKB, $0.name) }
        }
        return out
    }
}
