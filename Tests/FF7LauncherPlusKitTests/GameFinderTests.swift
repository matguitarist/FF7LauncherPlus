import Foundation
import SteamKit
import Testing
@testable import FF7LauncherPlusKit

@Suite("GameFinder")
struct GameFinderTests {
    let home: URL
    let steamRoot: URL
    let bottles: URL
    static let gameDir = "FINAL FANTASY VII Steam Edition"

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "ff7-find-\(UUID().uuidString)", directoryHint: .isDirectory)
        steamRoot = Steam.defaultRoot(home: home)
        bottles = home.appending(path: "Library/Application Support/CrossOver/Bottles", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    private var finder: GameFinder { GameFinder(home: home) }

    /// A bottle, with its Steam in `Program Files (x86)/Steam` unless told otherwise.
    @discardableResult
    private func bottle(_ name: String, steam: String? = "Program Files (x86)/Steam", install: Bool = true, stateFlags: Int = 4) throws -> URL {
        let bottle = bottles.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bottle.appending(path: "dosdevices"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bottle.appending(path: "drive_c"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bottle.appending(path: "dosdevices/c:").path, withDestinationPath: "../drive_c")
        guard let steam else { return bottle }
        let fixture = try SteamFixture(root: bottle.appending(path: "drive_c/" + steam))
        if install {
            let folder = try fixture.install(appID: GameFinder.appID, name: "FINAL FANTASY VII", installDir: Self.gameDir, stateFlags: stateFlags, macApp: false)
            try FF7Fixture.install(at: folder)
        }
        return bottle
    }

    @Test("Finds the game in the Mac's Steam")
    func macSteam() throws {
        let fixture = try SteamFixture(root: steamRoot)
        let folder = try fixture.install(appID: GameFinder.appID, name: "FINAL FANTASY VII", installDir: Self.gameDir, macApp: false)
        try FF7Fixture.install(at: folder)
        let found = finder.find()
        #expect(found.count == 1)
        #expect(found.first?.found == .steam)
        #expect(found.first?.folder.standardizedFileURL.path == folder.standardizedFileURL.path)
        #expect(try GameCheck.check(#require(found.first).folder).isUsable)
    }

    @Test("Finds it in a bottle's Steam, in either Program Files folder")
    func bottlesWithSteam() throws {
        try bottle("Steam")
        try bottle("Other", steam: "Program Files/Steam")
        try bottle("Empty", steam: nil)
        try bottle("NoGame", install: false)
        let found = finder.find()
        #expect(found.map(\.found) == [.crossover(bottle: "Other"), .crossover(bottle: "Steam")])
        for candidate in found { #expect(GameCheck.check(candidate.folder).isUsable) }
    }

    @Test("Follows a library on another drive letter through dosdevices")
    func secondDrive() throws {
        let bottle = try bottle("Games", install: false)
        let drive = home.appending(path: "Volumes/Fast", directoryHint: .isDirectory)
        let steamFolder = bottle.appending(path: "drive_c/Program Files (x86)/Steam")
        let fixture = try SteamFixture(root: steamFolder)
        let folder = try fixture.install(appID: GameFinder.appID, name: "FINAL FANTASY VII", installDir: Self.gameDir, in: drive.appending(path: "SteamLibrary"), macApp: false)
        try FF7Fixture.install(at: folder)
        try FileManager.default.createSymbolicLink(atPath: bottle.appending(path: "dosdevices/d:").path, withDestinationPath: drive.path)
        // Steam in the bottle writes Windows paths.
        let vdf = """
        "libraryfolders"
        {
        \t"0"
        \t{
        \t\t"path"\t\t"C:\\\\Program Files (x86)\\\\Steam"
        \t}
        \t"1"
        \t{
        \t\t"path"\t\t"D:\\\\SteamLibrary"
        \t\t"apps"
        \t\t{
        \t\t\t"3837340"\t\t"0"
        \t\t}
        \t}
        }
        """
        try Data(vdf.utf8).write(to: steamFolder.appending(path: "steamapps/libraryfolders.vdf"))
        let found = finder.find()
        #expect(found.count == 1)
        #expect(found.first?.folder.standardizedFileURL.path == folder.standardizedFileURL.path)
        #expect(found.first?.found == .crossover(bottle: "Games"))
    }

    @Test("Skips an install that is still downloading, and finds nothing in an empty home")
    func downloadingAndNothing() throws {
        #expect(finder.find().isEmpty)
        try bottle("Steam", stateFlags: 1026)
        #expect(finder.find().isEmpty)
    }

    @Test("Maps Windows paths into a bottle")
    func windowsPaths() throws {
        let bottle = try bottle("Map", steam: nil)
        let drive = home.appending(path: "Disk", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: bottle.appending(path: "dosdevices/e:").path, withDestinationPath: drive.path)
        try FileManager.default.createSymbolicLink(atPath: bottle.appending(path: "dosdevices/f:").path, withDestinationPath: "../drive_c/Games")
        #expect(GameFinder.windowsPath("C:\\Program Files (x86)\\Steam", bottle: bottle)?.path == bottle.appending(path: "drive_c/Program Files (x86)/Steam").path)
        #expect(GameFinder.windowsPath("c:\\", bottle: bottle)?.path == bottle.appending(path: "drive_c").path)
        #expect(GameFinder.windowsPath("E:\\Lib\\Steam", bottle: bottle)?.path == drive.appending(path: "Lib/Steam").path)
        #expect(GameFinder.windowsPath("F:\\X", bottle: bottle)?.standardizedFileURL.path == bottle.appending(path: "drive_c/Games/X").standardizedFileURL.path)
        #expect(GameFinder.windowsPath("Q:\\Nope", bottle: bottle) == nil)
        #expect(GameFinder.windowsPath("Program Files", bottle: bottle) == nil)
        #expect(GameFinder.windowsPath("", bottle: bottle) == nil)
    }
}
