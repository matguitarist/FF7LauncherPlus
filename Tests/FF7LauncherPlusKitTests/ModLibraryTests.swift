import CryptoKit
import FF7Mods
import Foundation
import ProcessKit
import Testing
@testable import FF7LauncherPlusKit

/// Small archives made in code: an .iro (stored files) and a zip (stored entries, any names, even bad ones).
enum Fixtures {
    static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)] }
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }

    static func iro(_ files: [(String, String)], version: UInt32 = 0x10002) -> Data {
        var body: [UInt8] = []
        var directory = le32(UInt32(files.count))
        for (name, text) in files {
            let offset = UInt64(16 + body.count)
            let bytes = Array(text.utf8)
            body += bytes
            let encoded = name.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
            directory += le16(4 + encoded.count + 16) + le16(encoded.count) + encoded + le32(0) + le32(UInt32(offset & 0xFFFF_FFFF)) + le32(UInt32(offset >> 32)) + le32(UInt32(bytes.count))
        }
        return Data(Array("IROS".utf8) + le32(version) + le32(0) + le32(UInt32(16 + body.count)) + body + directory)
    }

    static func crc(_ bytes: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }; table[i] = c }
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// A zip of stored entries; a name ending in "/" is a folder.
    static func zip(_ entries: [(String, Data)]) -> Data {
        var out: [UInt8] = [], central: [UInt8] = []
        for (name, data) in entries {
            let n = Array(name.utf8), bytes = [UInt8](data), crc = crc(bytes)
            let offset = out.count
            out += le32(0x04034B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21) + le32(crc) + le32(UInt32(bytes.count)) + le32(UInt32(bytes.count)) + le16(n.count) + le16(0) + n + bytes
            central += le32(0x02014B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21) + le32(crc) + le32(UInt32(bytes.count)) + le32(UInt32(bytes.count))
                + le16(n.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(name.hasSuffix("/") ? 0x10 : 0) + le32(UInt32(offset)) + n
        }
        let start = out.count
        out += central + le32(0x06054B50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count) + le32(UInt32(central.count)) + le32(UInt32(start)) + le16(0)
        return Data(out)
    }

    static func modXML(id: String? = "11111111-2222-3333-4444-555555555555", name: String = "Test Mod", version: String = "1.0", extra: String = "") -> String {
        "<ModInfo>\(id.map { "<ID>\($0)</ID>" } ?? "")<Name>\(name)</Name><Author>Me</Author><Version>\(version)</Version>\(extra)</ModInfo>"
    }
}

@Suite("ModLibrary")
struct ModLibraryTests {
    struct Space {
        var root: URL
        var data: URL
        var downloads: URL
    }

    func space() throws -> Space {
        let root = FileManager.default.temporaryDirectory.appending(path: "ff7-mods-\(UUID().uuidString)", directoryHint: .isDirectory)
        let downloads = root.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        return Space(root: root, data: root.appending(path: "data", directoryHint: .isDirectory), downloads: downloads)
    }

    func hash(_ url: URL) -> String { SHA256.hash(data: (try? Data(contentsOf: url)) ?? Data()).map { String(format: "%02x", $0) }.joined() }

    @Test("An .iro joins the library by its mod.xml ID; the player's file is cloned, never changed or moved")
    func addIro() async throws {
        let s = try space()
        let file = s.downloads.appending(path: "Test Mod.iro")
        try Fixtures.iro([("mod.xml", Fixtures.modXML(extra: "<Description>Hi</Description>")), ("data/a.txt", "x")]).write(to: file)
        let before = (hash(file), try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let outcome = try await ModAdder.add(file, to: s.data)
        #expect(outcome.added.count == 1 && outcome.added[0].updated == false)
        let record = outcome.added[0].record
        #expect(record.id == "11111111-2222-3333-4444-555555555555" && record.guidBased && record.name == "Test Mod" && record.author == "Me" && record.version == "1.0")
        #expect(record.catalogID == "11111111-2222-3333-4444-555555555555" && record.originalName.hasPrefix("Test Mod.iro"))
        let library = ModLibrary.load(in: s.data)
        #expect(library.count == 1 && library[0].exists && library[0].contentURL.lastPathComponent == "mod.iro")
        #expect(library[0].info?.description == "Hi")
        #expect(FileManager.default.fileExists(atPath: file.path) && hash(file) == before.0)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before.1)
        let left = try FileManager.default.contentsOfDirectory(atPath: ModLibrary.folder(in: s.data).path)
        #expect(left == [record.id])
    }

    @Test("The same mod again updates it in place: same id and folder, same date added")
    func updates() async throws {
        let s = try space()
        let first = s.downloads.appending(path: "a.iro"), second = s.downloads.appending(path: "b.iro")
        try Fixtures.iro([("mod.xml", Fixtures.modXML(version: "1.0"))]).write(to: first)
        try Fixtures.iro([("mod.xml", Fixtures.modXML(version: "1.1")), ("data/new.txt", "n")]).write(to: second)
        let one = try await ModAdder.add(first, to: s.data).added[0]
        try await Task.sleep(for: .milliseconds(1100))
        let two = try await ModAdder.add(second, to: s.data).added[0]
        #expect(two.updated && two.record.id == one.record.id && two.record.added == one.record.added)
        let library = ModLibrary.load(in: s.data)
        #expect(library.count == 1 && library[0].record.version == "1.1")
        #expect(ModContent(library[0].place).contains("data/new.txt"))
        // A profile that lists the mod keeps its entry, order and options: the id didn't change.
        let profile = Profile(name: "p", mods: [.init(modID: "other"), .init(modID: one.record.id, isOn: false, optionValues: ["x": 2])])
        #expect(profile.mods[1].modID == library[0].id)
    }

    @Test("A mod with no mod.xml takes its name from the file; a made-up id is found again by its file")
    func noModXML() async throws {
        let s = try space()
        let file = s.downloads.appending(path: "Plain Thing.iro")
        try Fixtures.iro([("data/a.txt", "x")]).write(to: file)
        let one = try await ModAdder.add(file, to: s.data).added[0]
        #expect(one.record.name == "Plain Thing" && !one.record.hasModXML && !one.record.guidBased && UUID(uuidString: one.record.id) != nil)
        let two = try await ModAdder.add(file, to: s.data).added[0]
        #expect(two.updated && two.record.id == one.record.id)
        #expect(ModLibrary.load(in: s.data).count == 1)
    }

    @Test("A folder, with mod.xml at its root or one level down, and a plain 7th Heaven folder")
    func folders() async throws {
        let s = try space()
        let fm = FileManager.default
        let nested = s.downloads.appending(path: "Wrapper/Inner")
        try fm.createDirectory(at: nested.appending(path: "data"), withIntermediateDirectories: true)
        try Fixtures.modXML(name: "Nested").write(to: nested.appending(path: "mod.xml"), atomically: true, encoding: .utf8)
        try "x".write(to: nested.appending(path: "data/a.txt"), atomically: true, encoding: .utf8)
        let added = try await ModAdder.add(s.downloads.appending(path: "Wrapper"), to: s.data).added
        #expect(added.count == 1 && added[0].record.name == "Nested" && added[0].record.content == "content")
        #expect(fm.fileExists(atPath: ModLibrary.load(in: s.data)[0].contentURL.appending(path: "mod.xml").path))
        let plain = s.downloads.appending(path: "Plain Mod")
        try fm.createDirectory(at: plain.appending(path: "data/lang-en"), withIntermediateDirectories: true)
        try "x".write(to: plain.appending(path: "data/lang-en/a.txt"), atomically: true, encoding: .utf8)
        let one = try await ModAdder.add(plain, to: s.data).added[0]
        #expect(one.record.name == "Plain Mod" && !one.record.hasModXML)
        #expect(fm.fileExists(atPath: ModLibrary.load(in: s.data).first { $0.id == one.record.id }!.contentURL.appending(path: "data/lang-en/a.txt").path))
        // Links inside a folder are not kept.
        let linked = s.downloads.appending(path: "Linked")
        try fm.createDirectory(at: linked, withIntermediateDirectories: true)
        try Fixtures.modXML(id: nil, name: "Linked").write(to: linked.appending(path: "mod.xml"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: linked.appending(path: "out").path, withDestinationPath: "/etc")
        let two = try await ModAdder.add(linked, to: s.data).added[0]
        let content = ModLibrary.load(in: s.data).first { $0.id == two.record.id }!.contentURL
        #expect(!fm.fileExists(atPath: content.appending(path: "out").path) && (try? fm.destinationOfSymbolicLink(atPath: content.appending(path: "out").path)) == nil)
    }

    @Test("A zip with two .iro files makes two mods; one holding a folder with mod.xml makes one")
    func archives() async throws {
        let s = try space()
        // Made by ditto on real files with an extended attribute, as the Finder does: the zip holds __MACOSX/Pack/._One.iro (AppleDouble).
        let pack = s.root.appending(path: "src/Pack", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        try Fixtures.iro([("mod.xml", Fixtures.modXML(id: "aaaaaaaa-0000-0000-0000-000000000001", name: "One"))]).write(to: pack.appending(path: "One.iro"))
        try Fixtures.iro([("mod.xml", Fixtures.modXML(id: "aaaaaaaa-0000-0000-0000-000000000002", name: "Two"))]).write(to: pack.appending(path: "Two.iro"))
        let tag = Process()
        tag.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        tag.arguments = ["-w", "com.apple.test", "x", pack.appending(path: "One.iro").path]
        try tag.run(); tag.waitUntilExit()
        let zip = s.downloads.appending(path: "Two.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", "--sequesterRsrc", pack.path, zip.path]
        try ditto.run(); ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        let outcome = try await ModAdder.add(zip, to: s.data)
        #expect(Set(outcome.added.map(\.record.name)) == ["One", "Two"])
        let folder = s.downloads.appending(path: "Folder.zip")
        try Fixtures.zip([("Mod/mod.xml", Data(Fixtures.modXML(name: "InZip").utf8)), ("Mod/data/a.txt", Data("a".utf8))]).write(to: folder)
        #expect(try await ModAdder.add(folder, to: s.data).added.map(\.record.name) == ["InZip"])
    }

    @Test("An archive that tries to write outside its folder is refused and nothing is left")
    func unsafe() async throws {
        let s = try space()
        let zip = s.downloads.appending(path: "Evil.zip")
        try Fixtures.zip([("../escape.txt", Data("x".utf8)), ("Mod/mod.xml", Data(Fixtures.modXML().utf8))]).write(to: zip)
        await #expect(throws: ModAddFailure.self) { _ = try await ModAdder.add(zip, to: s.data) }
        #expect(!FileManager.default.fileExists(atPath: s.data.appending(path: "escape.txt").path))
        #expect(!FileManager.default.fileExists(atPath: s.root.appending(path: "escape.txt").path))
        #expect(ModLibrary.load(in: s.data).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ModLibrary.folder(in: s.data).path)) ?? []).isEmpty)
    }

    @Test("A file that isn't a mod says why; a cancel leaves nothing; not enough room is said before copying")
    func refusals() async throws {
        let s = try space()
        let junk = s.downloads.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: junk)
        do { _ = try await ModAdder.add(junk, to: s.data); Issue.record("added") } catch { #expect(error == .notAMod(.unknownFile)) }
        let broken = s.downloads.appending(path: "Broken.iro")
        try Data("IROS".utf8 + [0, 0, 1, 0, 0, 0, 0, 0, 255, 255, 255, 127]).write(to: broken)
        do { _ = try await ModAdder.add(broken, to: s.data); Issue.record("added") } catch { if case .notAMod(.unreadableIro) = error {} else { Issue.record("\(error)") } }
        let empty = s.downloads.appending(path: "Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        do { _ = try await ModAdder.add(empty, to: s.data); Issue.record("added") } catch { #expect(error == .notAMod(.nothingInside)) }
        do { _ = try await ModAdder.add(s.downloads.appending(path: "none.iro"), to: s.data); Issue.record("added") } catch { if case .missing = error {} else { Issue.record("\(error)") } }
        let good = s.downloads.appending(path: "Good.iro")
        try Fixtures.iro([("mod.xml", Fixtures.modXML())]).write(to: good)
        let flag = Shell.CancelFlag()
        flag.cancel()
        do { _ = try await ModAdder.add(good, to: s.data, cancel: flag); Issue.record("added") } catch { #expect(error == .canceled) }
        #expect(ModLibrary.load(in: s.data).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ModLibrary.folder(in: s.data).path)) ?? []).isEmpty)
        #expect(throws: ModAddFailure.self) { try ModAdder.requireSpace(for: Int64.max / 4, in: s.root, cloneFrom: nil) }
    }

    @Test("A mod that loads Windows code is added and marked; an unreadable mod.xml is still a mod")
    func windows() async throws {
        let s = try space()
        let file = s.downloads.appending(path: "Jobs.iro")
        try Fixtures.iro([("mod.xml", Fixtures.modXML(extra: "<LoadLibrary>Jobs.dll</LoadLibrary>")), ("Jobs.dll", "MZ")]).write(to: file)
        let added = try await ModAdder.add(file, to: s.data).added[0]
        let mod = try #require(ModLibrary.load(in: s.data).first { $0.id == added.record.id })
        #expect(mod.needsWindowsCode)
        let plan = ModList.plan([.init(modID: mod.id)], library: [mod])
        #expect(plan.items.isEmpty && plan.notes.count == 1 && plan.notes[0].contains("Windows"))
    }

    @Test("Remove moves the mod's folder to the Trash")
    func remove() async throws {
        let s = try space()
        let file = s.downloads.appending(path: "A.iro")
        try Fixtures.iro([("mod.xml", Fixtures.modXML())]).write(to: file)
        _ = try await ModAdder.add(file, to: s.data)
        let bin = s.root.appending(path: "Trash")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try ModLibrary.remove(ModLibrary.load(in: s.data)[0]) { try FileManager.default.moveItem(at: $0, to: bin.appending(path: $0.lastPathComponent)) }
        #expect(ModLibrary.load(in: s.data).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).count == 1)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("profile.xml lists the mods that are on by absolute path, then the font fix; the rest are left out and said")
    func profileXML() async throws {
        let s = try space()
        var mods: [LibraryMod] = []
        for (n, name) in ["One", "Two", "Three"].enumerated() {
            let file = s.downloads.appending(path: "\(name).iro")
            try Fixtures.iro([("mod.xml", Fixtures.modXML(id: "aaaaaaaa-0000-0000-0000-00000000000\(n)", name: name))]).write(to: file)
            _ = try await ModAdder.add(file, to: s.data)
        }
        mods = ModLibrary.load(in: s.data)
        let one = mods.first { $0.name == "One" }!, two = mods.first { $0.name == "Two" }!, three = mods.first { $0.name == "Three" }!
        try FileManager.default.removeItem(at: three.contentURL)
        let entries: [Profile.ModEntry] = [.init(modID: two.id, optionValues: ["B": 1, "a": 2]), .init(modID: one.id, isOn: false), .init(modID: three.id), .init(modID: "gone")]
        let plan = ModList.plan(entries, library: ModLibrary.load(in: s.data))
        #expect(plan.items.map(\.mod.name) == ["Two"])
        #expect(plan.notes.count == 2)
        let xml = ModList.xml(language: .en, items: plan.items)
        #expect(xml.contains("<Mod Path=\"\(two.contentURL.path)\">"))
        #expect(xml.contains("<Option ID=\"a\" Value=\"2\" />") && xml.contains("<Option ID=\"b\" Value=\"1\" />"))
        #expect(xml.hasSuffix("  <Mod Path=\"fixes\" />\n</Profile>\n"))
        #expect(!xml.contains("One") && !xml.contains(one.contentURL.path))
        #expect(ModList.xml(language: .en, items: []).hasSuffix("  <Mod Path=\"fixes\" />\n</Profile>\n"))
    }

    @Test("The list becomes profile.xml in the game's order, higher first; rules and conflicts are known before Play")
    func order() async throws {
        let s = try space()
        let ids = ["aaaaaaaa-0000-0000-0000-00000000000\(1)", "aaaaaaaa-0000-0000-0000-00000000000\(2)", "aaaaaaaa-0000-0000-0000-00000000000\(3)"]
        // Top wants to be above Base; Odd forbids Base.
        let rules = ["Base": "", "Top": "<OrderConstraints><Before>\(ids[0])</Before></OrderConstraints>",
                     "Odd": "<Compatibility><Forbid ModID='\(ids[0])'>Base</Forbid></Compatibility>"]
        for (n, name) in ["Base", "Top", "Odd"].enumerated() {
            let file = s.downloads.appending(path: "\(name).iro")
            try Fixtures.iro([("mod.xml", Fixtures.modXML(id: ids[n], name: name, extra: rules[name]!))]).write(to: file)
            _ = try await ModAdder.add(file, to: s.data)
        }
        let library = ModLibrary.load(in: s.data)
        let base = library.first { $0.name == "Base" }!, top = library.first { $0.name == "Top" }!, odd = library.first { $0.name == "Odd" }!
        let entries: [Profile.ModEntry] = [.init(modID: base.id), .init(modID: odd.id), .init(modID: top.id)]
        // Before Play: what the list says
        let items = entries.map { entry in library.first { $0.id == entry.modID }.map { ModOrder.Item(id: $0.id, name: $0.name, isOn: true, info: $0.info) }! }
        let problems = ModOrder.problems(items)
        #expect(problems[top.id]?.contains(.mustBeAbove(name: "Base")) == true)
        #expect(problems[odd.id]?.contains(.conflicts(name: "Base")) == true)
        // At Play: written the way the game would reorder it, Top above Base, with a note
        let plan = ModList.plan(entries, library: library)
        #expect(plan.items.map(\.mod.name) == ["Top", "Base", "Odd"])
        #expect(plan.notes.contains { $0.contains("Top") && $0.contains("above") && $0.contains("Base") })
        let xml = ModList.xml(language: .en, items: plan.items)
        let order = ["Top", "Base", "Odd"].compactMap { name in library.first { $0.name == name }.flatMap { xml.range(of: $0.contentURL.path)?.lowerBound } }
        #expect(order == order.sorted() && order.count == 3)
        // An already right list is written as it is
        let fine = ModList.plan([.init(modID: top.id), .init(modID: base.id)], library: library)
        #expect(fine.items.map(\.mod.name) == ["Top", "Base"] && fine.notes.isEmpty)
    }

    @Test("An option's preview picture is read from the mod's own files, shrunk, and a bad picture gives nothing")
    func optionPicture() async throws {
        let s = try space()
        var spec = ModFixture.Spec(id: "aaaaaaaa-0000-0000-0000-0000000000aa", name: "Pic")
        spec.images = ["Style-Original.PNG"]
        spec.extra = "<ConfigOption><Name>Style</Name><ID>Style</ID><Type>List</Type><Default>1</Default><Option Value=\"1\" Name=\"Original\" PreviewFile=\"style-original.png\"/></ConfigOption>"
        let url = try ModFixture.write(spec, in: s.downloads)
        let added = try await ModAdder.add(url, to: s.data)
        let mod = try #require(ModLibrary.load(in: s.data).first { $0.id == added.added[0].record.id })
        #expect(mod.info?.options.first?.choices.first?.previewFile == "style-original.png")
        let picture = try #require(ModPreview.image(named: "style-original.png", in: ModContent(mod.place), maxPixel: 100))
        #expect(max(picture.width, picture.height) <= 100 && picture.width > 0)
        #expect(ModPreview.image(named: "mod.xml", in: ModContent(mod.place), maxPixel: 100) == nil)
        #expect(ModPreview.image(named: "../x.png", in: ModContent(mod.place), maxPixel: 100) == nil)
        #expect(ModPreview.image(Data(count: 100), maxPixel: 100) == nil)
    }

    @Test("Names in profile.xml are escaped and forbidden characters left out")
    func escaping() {
        #expect(ModList.escape("a&b <\"c\"> 'd'") == "a&amp;b &lt;&quot;c&quot;&gt; &apos;d&apos;")
        #expect(ModList.escape("bell\u{7}\u{1}end\tx") == "bellend x")
        var record = ModRecord(id: "x\"y<&>", name: "n", author: "", version: "", catalogID: nil, added: Date(), originalName: "o", content: "mod.iro", hasModXML: false, guidBased: false)
        record.id = "i"
        let mod = LibraryMod(record: record, folder: URL(fileURLWithPath: "/tmp/a&b \"c\"/<d>"), info: nil)
        let xml = ModList.xml(language: .fr, items: [.init(mod: mod, chosen: ["x\"y": 2, "A": 1])])
        #expect(xml == """
        <?xml version="1.0" encoding="utf-8"?>
        <Profile Language="fr">
          <Mod Path="/tmp/a&amp;b &quot;c&quot;/&lt;d&gt;/mod.iro">
            <Option ID="a" Value="1" />
            <Option ID="x&quot;y" Value="2" />
          </Mod>
          <Mod Path="fixes" />
        </Profile>

        """)
        #expect(XMLParser(data: Data(xml.utf8)).parse())
    }

    /// The real mods, only when FF7_TEST_MODS is set.
    @Test("the real mods: Nino's .7z files, Enhanced Stock UI, an .iro and one that needs a DLL",
          .enabled(if: ProcessInfo.processInfo.environment["FF7_TEST_MODS"] != nil))
    func real() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FF7_TEST_MODS"]!)
        let s = try space()
        for name in ["NinoChibi.7z", "NinoBattle.7z", "EnhancedStockUI.7z", "GameplayTweaks.iro", "FFVIIJobSystem.iro"] {
            let file = folder.appending(path: name)
            let before = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber, try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
            let outcome = try await ModAdder.add(file, to: s.data)
            #expect(!outcome.added.isEmpty, "\(name)")
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before.1)
        }
        let library = ModLibrary.load(in: s.data)
        #expect(library.count == 5)
        for mod in library { #expect(mod.exists && mod.info != nil, "\(mod.name)") }
        #expect(library.filter(\.needsWindowsCode).map(\.name) == ["FFVII Job System"])
        #expect(library.contains { $0.name.contains("Enhanced Stock UI") && !$0.info!.options.isEmpty && FileManager.default.fileExists(atPath: $0.previewURL.path) })
    }
}
