import Foundation

/// Where the data folder is (S-024). The setting lives outside the data folder, in the app's preferences (a path and a
/// bookmark that still finds the folder when a drive is renamed), so a missing drive is known before anything is written.
/// A test run gives its own `UserDefaults` suite and a standard folder in /tmp, never the real ones.
public struct DataLocation: @unchecked Sendable {
    /// The folder the data goes in, inside the folder the player chooses.
    public static let folderName = "FF7LauncherPlus"
    static let pathKey = "dataFolderPath"
    static let bookmarkKey = "dataFolderBookmark"
    static let stagingKey = "dataMoveStaging"

    public enum State: Equatable, Sendable {
        /// Nothing chosen: the app's own folder.
        case standard(URL)
        /// The folder the player moved the data to; it is there.
        case chosen(URL)
        /// The chosen folder isn't there (a drive that isn't connected, a folder deleted). Nothing is created for it.
        case missing(path: String, drive: String?)

        /// The folder in use, nil while it is missing.
        public var url: URL? {
            switch self {
            case .standard(let url), .chosen(let url): url
            case .missing: nil
            }
        }

        public var isMissing: Bool { if case .missing = self { true } else { false } }
    }

    public let defaults: UserDefaults
    /// The default place: `~/Library/Application Support/FF7LauncherPlus`, or the test data in /tmp.
    public let standard: URL

    public init(defaults: UserDefaults, standard: URL) {
        self.defaults = defaults
        self.standard = standard
    }

    /// The chosen folder's path, nil when the standard folder is used.
    public var chosenPath: String? { defaults.string(forKey: Self.pathKey) }

    /// The name of the drive a path is on (`/Volumes/Games/...` is "Games"), nil for a path on the startup disk.
    public static func drive(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 2 && parts[0] == "Volumes" ? String(parts[1]) : nil
    }

    /// Where the data is now. A chosen folder that isn't at its path is looked for by its bookmark (the drive may have
    /// been renamed) without mounting anything; if it isn't found, it is missing and nothing is made in its place.
    public func resolve() -> State {
        guard let path = chosenPath else { return .standard(standard) }
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
            return .chosen(URL(fileURLWithPath: path, isDirectory: true))
        }
        if let bookmark = defaults.data(forKey: Self.bookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
               fm.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                try? choose(url)
                return .chosen(url)
            }
        }
        return .missing(path: path, drive: Self.drive(of: path))
    }

    /// Keeps `folder` (the data folder itself) as the place of the data.
    public func choose(_ folder: URL) throws {
        let bookmark = try folder.bookmarkData(options: [.minimalBookmark])
        defaults.set(folder.path, forKey: Self.pathKey)
        defaults.set(bookmark, forKey: Self.bookmarkKey)
    }

    /// Back to the app's own folder.
    public func useStandard() {
        defaults.removeObject(forKey: Self.pathKey)
        defaults.removeObject(forKey: Self.bookmarkKey)
    }

    /// A move's staging folder, written down before the copy starts so that a quit in the middle leaves it known:
    /// the next launch removes it.
    public var stagingInProgress: URL? {
        get { defaults.string(forKey: Self.stagingKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        nonmutating set {
            if let newValue { defaults.set(newValue.path, forKey: Self.stagingKey) } else { defaults.removeObject(forKey: Self.stagingKey) }
        }
    }

    /// Removes a staging folder a quit or a crash left, once. Only a folder with our staging name is ever removed.
    public func removeLeftoverStaging() {
        guard let staging = stagingInProgress else { return }
        if staging.lastPathComponent.hasPrefix(DataMove.stagingPrefix), FileManager.default.fileExists(atPath: staging.path) {
            try? SafeRemove.tree(staging)
        }
        stagingInProgress = nil
    }
}
