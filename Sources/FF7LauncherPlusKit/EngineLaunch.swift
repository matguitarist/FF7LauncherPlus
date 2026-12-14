import CryptoKit
import FF7Mods
import Foundation
import ProcessKit

/// Everything about running the engine: the only place that knows its variables and its folder layout.
///
///     <data>/Profiles/<profile id>/
///         game/       ff7_en.exe, data (a link into your copy), FFNx.toml, FFNx.*.toml, shaders/, save/
///         mods/       profile.xml, 7thHeaven.var, fixes/ (the font fix, a mod)
///         savestates/  icloud/  ff7.log  ff7.prev.log  running.json
///
/// The engine's variables are test hooks of GJ Materia, not a promise (docs/research/engine.md). Nothing in the
/// player's copy of FF7 is ever written, and nothing is ever written through the `data` link.
public enum EngineLaunch {
    public enum Failure: Error, Equatable, Sendable {
        /// The game's app or its program isn't where the build left it.
        case engineMissing
        /// Your copy's folder or its game file can't be read: the drive may be unplugged.
        case installMissing(String)
        /// Your copy's `data` folder can't be found: the drive may be unplugged.
        case dataMissing(String)
        /// Your copy's exe isn't the one the game was built from.
        case copyChanged
        /// `game/data` is a real folder or file in the profile, not our link.
        case dataIsNotALink(String)
        case write(String)

        /// For the log, in English.
        public var summary: String {
            switch self {
            case .engineMissing: "The game's program is missing"
            case .installMissing(let path): "Your copy of FF7 can't be read: \(path)"
            case .dataMissing(let path): "Your copy's data folder can't be found: \(path)"
            case .copyChanged: "Your copy's exe is not the one the game was built from"
            case .dataIsNotALink(let path): "\(path) is not a link, and was left alone"
            case .write(let text): "Could not prepare the profile: \(text)"
            }
        }
    }

    /// What Play needs to start the game.
    public struct Prepared: Sendable {
        public var home: URL
        public var game: URL
        public var executable: URL
        public var environment: [String: String]
        public var log: URL
        /// Mods left out of the list, and why, in English, for the log.
        public var notes: [String] = []
    }

    /// Variables a test run may add. Nothing else in FF7_* ever reaches the game.
    public static let testVariables: Set<String> = ["FF7_QUICKBOOT", "FF7_PERF", "FF7_TEST_INPUT"]

    public static func home(for profile: Profile, in data: URL) -> URL {
        data.appending(path: "Profiles/\(profile.id.uuidString)", directoryHint: .isDirectory)
    }

    public static func log(in home: URL) -> URL { home.appending(path: "ff7.log") }
    public static func previousLog(in home: URL) -> URL { home.appending(path: "ff7.prev.log") }

    /// The folders of your copy the game needs.
    static func exeURL(_ source: GameSource) -> URL {
        URL(fileURLWithPath: source.folderPath, isDirectory: true).appending(path: GameCheck.exePath)
    }

    public static func dataURL(_ source: GameSource) -> URL {
        URL(fileURLWithPath: source.folderPath, isDirectory: true).appending(path: GameCheck.dataPath, directoryHint: .isDirectory)
    }

    /// What is wrong with your copy before anything is written (an unplugged drive), or nil.
    public static func problem(with source: GameSource) -> Failure? {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: source.folderPath, isDirectory: &isFolder), isFolder.boolValue,
              fm.isReadableFile(atPath: exeURL(source).path) else { return .installMissing(source.folderPath) }
        guard fm.fileExists(atPath: dataURL(source).path, isDirectory: &isFolder), isFolder.boolValue else {
            return .dataMissing(dataURL(source).path)
        }
        return nil
    }

    public static func sha1(of file: URL) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The language the game runs in: the profile's, when your copy has it.
    public static func language(of profile: Profile, in source: GameSource) -> Profile.GameLanguage {
        source.languages.isEmpty || source.languages.contains(profile.gameLanguage) ? profile.gameLanguage : .en
    }

    /// The keys we set in the engine's own template; the rest of it stays as it is.
    static func ffnxEdits(profile: Profile, language: Profile.GameLanguage) -> [(key: String, value: String)] {
        [
            ("fullscreen", "false"),  // The window is the Mac side's job (FF7_FULLSCREEN).
            ("show_version", "false"),
            ("show_renderer_backend", "false"),
            ("show_fps", "false"),
            ("ff7_fps_limiter", String(profile.frameRate.rawValue)),
            ("aspect_ratio", String(profile.shape.rawValue)),
            // Every shape but 4:3 needs the picture uncropped, as GJ Materia's own launcher does.
            ("enable_uncrop", profile.shape == .fourThree ? "false" : "true"),
            ("internal_resolution_scale", String(Profile.clamp(profile.resolutionScale, Profile.resolutionScaleRange))),
            ("enable_vsync", "true"),
            // The template documents 0 to 100, and -1 for "find it out" (it reads a file Steam's game keeps).
            ("external_music_volume", String(Profile.clamp(profile.musicVolume, Profile.volumeRange))),
            ("external_sfx_volume", String(Profile.clamp(profile.effectsVolume, Profile.volumeRange))),
            ("enable_steam_achievements", "false"),
            ("game_language", String(FFNxConfig.gameLanguage(language))),
        ]
    }

    /// The environment of the game: ours and a few of the system's, never what the launcher was started with.
    public static func environment(home: URL, game: URL, fullScreen: Bool, shape: Profile.Shape = .sixteenNine, test: [String: String] = [:],
                                   system: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment: [String: String] = [
            "FF7_GAME_DIR": game.path,
            "FF7_HOME": home.path,
            "FF7_ICLOUD_DRIVE": home.appending(path: "icloud").path,
            "FF7_NO_LAUNCHER": "1",
            "FF7_ASPECT": String(shape.rawValue),
            "HOME": system["HOME"] ?? NSHomeDirectory(),
            "TMPDIR": system["TMPDIR"] ?? NSTemporaryDirectory(),
            "LANG": system["LANG"] ?? "en_US.UTF-8",
            "USER": system["USER"] ?? NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        if fullScreen { environment["FF7_FULLSCREEN"] = "1" }
        for (key, value) in test where testVariables.contains(key) { environment[key] = value }
        return environment
    }

    /// Makes the profile's folders ready: see the type's comment. Safe to repeat; `save/` and `savestates/` are never
    /// touched, and what is already right isn't written again.
    public static func prepare(engineApp: URL, engine: EngineInfo, source: GameSource, profile: Profile, data: URL,
                               test: [String: String] = [:], library: [LibraryMod]? = nil) throws(Failure) -> Prepared {
        let fm = FileManager.default
        let executable = engineApp.appending(path: "Contents/MacOS/GJ Materia")
        guard fm.isExecutableFile(atPath: executable.path) else { throw .engineMissing }
        if let problem = problem(with: source) { throw problem }
        guard let sha = sha1(of: exeURL(source)) else { throw .installMissing(exeURL(source).path) }
        guard sha == engine.exeSHA1 else { throw .copyChanged }

        let home = home(for: profile, in: data)
        let game = home.appending(path: "game", directoryHint: .isDirectory)
        let mods = home.appending(path: "mods", directoryHint: .isDirectory)
        let resources = engineApp.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        let language = language(of: profile, in: source)
        let plan = ModList.plan(profile.mods, library: library ?? ModLibrary.load(in: data))
        var ffnxNotes: [String] = []
        do {
            for folder in [game, game.appending(path: "save"), mods, home.appending(path: "savestates"), home.appending(path: "icloud")] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try placeExe(from: exeURL(source), sha: sha, in: game)
            try linkData(to: dataURL(source), in: game)
            try placeResources(from: resources.appending(path: "ffnx", directoryHint: .isDirectory), engine: engine, in: game)
            ffnxNotes = try writeConfig(template: resources.appending(path: "ffnx/FFNx.toml"), profile: profile, language: language, in: game, mods: plan.items)
            let variables = resources.appending(path: "7thHeaven.var")
            if fm.fileExists(atPath: variables.path) { try copyIfDifferent(variables, to: mods.appending(path: "7thHeaven.var")) }
            try writeFontFix(source: source, in: mods)
            let list = Data(ModList.xml(language: language, items: plan.items).utf8)
            if fm.contents(atPath: mods.appending(path: "profile.xml").path) != list {
                try list.write(to: mods.appending(path: "profile.xml"), options: .atomic)
            }
            try writeControls(profile: profile, in: home)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .write(error.localizedDescription)
        }
        return Prepared(home: home, game: game, executable: executable,
                        environment: environment(home: home, game: game, fullScreen: profile.fullScreen, shape: profile.shape, test: test),
                        log: log(in: home), notes: plan.notes + ffnxNotes)
    }

    // MARK: Steps

    /// The engine's own files for the controls, beside the game folder (S-020).
    static let keymapFile = "keymap.txt"
    static let boostersFile = "boosters.txt"

    /// `keymap.txt` when the keys aren't the standard ones, removed when they are; `boosters.txt` with only its `rumble=` line
    /// set (the other lines stay as they are).
    static func writeControls(profile: Profile, in home: URL) throws {
        let fm = FileManager.default
        let keymap = home.appending(path: keymapFile)
        if let text = profile.keyMap.fileText {
            if (try? String(contentsOf: keymap, encoding: .utf8)) != text { try Data(text.utf8).write(to: keymap, options: .atomic) }
        } else if fm.fileExists(atPath: keymap.path) {
            try fm.removeItem(at: keymap)
        }
        let boosters = home.appending(path: boostersFile)
        let current = try? String(contentsOf: boosters, encoding: .utf8)
        let text = boostersText(current, rumble: profile.rumble)
        if current != text { try Data(text.utf8).write(to: boosters, options: .atomic) }
    }

    /// The file's text with its `rumble=` line set to the level: replaced where it is, else added at the end.
    static func boostersText(_ existing: String?, rumble: Profile.Rumble) -> String {
        let line = "rumble=\(rumble.rawValue)"
        var lines = (existing ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        var placed = false
        lines = lines.compactMap { each in
            let key = each.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
            guard key == "rumble" else { return each }
            if placed { return nil }
            placed = true
            return line
        }
        if !placed { lines.append(line) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `ff7_en.exe`: a copy of your copy's, made again when it differs.
    private static func placeExe(from source: URL, sha: String, in game: URL) throws {
        let fm = FileManager.default
        let destination = game.appending(path: "ff7_en.exe")
        if sha1(of: destination) == sha { return }
        let staged = game.appending(path: ".ff7_en.exe.copying")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: source, to: staged)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: staged.path)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: staged, to: destination)
    }

    /// `game/data`: a symbolic link to your copy's data, replaced when it points elsewhere. A real folder is never removed.
    private static func linkData(to target: URL, in game: URL) throws {
        let fm = FileManager.default
        let link = game.appending(path: "data")
        if let type = try? fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType {
            guard type == .typeSymbolicLink else { throw Failure.dataIsNotALink(link.path) }
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path { return }
            // removeItem on a link removes the link, never what it points at.
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
    }

    /// `FFNx.*.toml` and `shaders/`: copied again when the engine's recipe version or build date changed.
    private static func placeResources(from folder: URL, engine: EngineInfo, in game: URL) throws {
        let fm = FileManager.default
        let stampFile = game.appending(path: ".engine-stamp")
        let stamp = "\(engine.recipeVersion)\n\(engine.built.timeIntervalSince1970)"
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("FFNx.") && $0.hasSuffix(".toml") && $0 != "FFNx.toml" }
        let current = (try? String(contentsOf: stampFile, encoding: .utf8)) == stamp
            && fm.fileExists(atPath: game.appending(path: "shaders").path)
            && names.allSatisfy { fm.fileExists(atPath: game.appending(path: $0).path) }
        if current { return }
        for name in names {
            let destination = game.appending(path: name)
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: folder.appending(path: name), to: destination)
        }
        let shaders = folder.appending(path: "shaders", directoryHint: .isDirectory)
        if fm.fileExists(atPath: shaders.path) {
            try SafeRemove.tree(game.appending(path: "shaders"))
            try fm.copyItem(at: shaders, to: game.appending(path: "shaders"))
        }
        try Data(stamp.utf8).write(to: stampFile, options: .atomic)
    }

    /// `FFNx.toml`: the engine's template with our keys set.
    /// Then what the mods that are on ask of FFNx (S-012), lowest mod first so the top one wins, only while their option
    /// condition holds, and never over what the player set (`protectedKeys`) or the window (`fullscreen`). Returns what was left out.
    private static func writeConfig(template: URL, profile: Profile, language: Profile.GameLanguage, in game: URL,
                                    mods: [ModList.Item] = []) throws -> [String] {
        guard let text = try? String(contentsOf: template, encoding: .utf8) else { throw Failure.engineMissing }
        var config = FFNxConfig.set(text, ffnxEdits(profile: profile, language: language))
        var notes: [String] = []
        let (edits, skipped) = modEdits(mods, in: config, profile: profile)
        if !edits.isEmpty { config = FFNxConfig.set(config, edits.map { ($0.key, $0.value) }) }
        for edit in edits { notes.append("FFNx: “\(edit.mod)” sets \(edit.key) = \(edit.value)") }
        for item in skipped where item.reason != .condition {
            notes.append("FFNx: left out \(item.key) from “\(item.mod)” (\(item.reason == .blocked ? "not allowed" : item.reason == .notInTemplate ? "not a setting of this engine" : "the value doesn't fit"))")
        }
        let destination = game.appending(path: "FFNx.toml")
        if (try? String(contentsOf: destination, encoding: .utf8)) != config {
            try Data(config.utf8).write(to: destination, options: .atomic)
        }
        return notes
    }

    /// The keys the player set explicitly: a mod never changes them. The resolution counts only when it isn't Automatic.
    static func protectedKeys(for profile: Profile) -> Set<String> {
        var keys: Set<String> = ["ff7_fps_limiter", "aspect_ratio", "enable_uncrop", "external_music_volume", "external_sfx_volume", "game_language"]
        if profile.resolutionScale != 0 { keys.insert("internal_resolution_scale") }
        return keys
    }

    /// The FFNx edits of the mods in the plan (top first), with their option values as the game works them out.
    static func modEdits(_ mods: [ModList.Item], in config: String, profile: Profile) -> (edits: [ModFFNx.Edit], skipped: [ModFFNx.Skipped]) {
        let withInfo = mods.filter { $0.mod.info != nil }
        guard !withInfo.isEmpty else { return ([], []) }
        let values = ModOptions.effective(withInfo.map { ModOptions.Entry(info: $0.mod.info!, chosen: $0.chosen) })
        let sources = withInfo.enumerated().map { ModFFNx.Source(name: $0.element.mod.name, info: $0.element.mod.info!, values: values[$0.offset]) }
        return ModFFNx.edits(sources: sources, template: config, protected: protectedKeys(for: profile))
    }

    private static func copyIfDifferent(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if let old = fm.contents(atPath: destination.path), old == fm.contents(atPath: source.path) { return }
        try? fm.removeItem(at: destination)
        try fm.copyItem(at: source, to: destination)
    }

    /// `mods/fixes/data/lang-*/kernel/window.bin`, made from your copy's file (which is only read). A language whose
    /// file is missing, damaged or already right gets no fixed file.
    private static func writeFontFix(source: GameSource, in mods: URL) throws {
        let fm = FileManager.default
        for language in Profile.GameLanguage.allCases {
            let relative = "lang-\(language.rawValue)/kernel/window.bin"
            let destination = mods.appending(path: "\(fixesFolder)/data/\(relative)")
            let original = try? Data(contentsOf: dataURL(source).appending(path: relative))
            guard let original, let fixed = FontFix.fix(original) else {
                try? fm.removeItem(at: destination)
                continue
            }
            if fm.contents(atPath: destination.path) == fixed { continue }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fixed.write(to: destination, options: .atomic)
        }
    }

    /// The font fix's folder, a mod of its own beside the player's, relative to `mods/`.
    public static let fixesFolder = "fixes"

    // MARK: Running

    /// Starts the game and writes its record. It runs on its own: quitting the launcher leaves it running.
    public static func start(_ prepared: Prepared, profile: Profile,
                             onEnd: @escaping @Sendable (Shell.Output) -> Void) throws -> RunRecord {
        let options = Shell.Options(directory: prepared.game, environment: prepared.environment, inheritsEnvironment: false,
                                    stdout: .discard, stderr: .discard)
        let command = try Shell.start(prepared.executable.path, [], options: options, onEnd: onEnd)
        guard let identity = ProcessIdentity.read(pid: command.pid) else {
            // It ended before we could look at it; the end callback tells the story.
            let record = RunRecord(identity: ProcessIdentity(pid: command.pid, executable: prepared.executable.path, started: 0), profileID: profile.id)
            return record
        }
        let record = RunRecord(identity: identity, profileID: profile.id)
        try? record.save(in: prepared.home)
        return record
    }

    /// The games still running from this data folder, found by their records. A record whose process is gone, or is
    /// now another program (a recycled process id), is not one.
    public static func runningGames(in data: URL) -> [(home: URL, record: RunRecord)] {
        let fm = FileManager.default
        let profiles = data.appending(path: "Profiles", directoryHint: .isDirectory)
        var found: [(URL, RunRecord)] = []
        for name in (try? fm.contentsOfDirectory(atPath: profiles.path)) ?? [] {
            let home = profiles.appending(path: name, directoryHint: .isDirectory)
            guard let record = RunRecord.load(in: home) else { continue }
            if record.identity.isRunning { found.append((home, record)) }
        }
        return found
    }
}

/// `mods/profile.xml`: the player's mods that are on, in load order, each by the absolute path of its content, then the font fix.
public enum ModList {
    /// A mod the game will load, and the option values the player chose for it in this profile.
    public struct Item: Sendable {
        public var mod: LibraryMod
        public var chosen: [String: Int]
    }

    public struct Plan: Sendable {
        public var items: [Item] = []
        /// What was left out and why, in English, for the log.
        public var notes: [String] = []
    }

    /// The mods of a profile that the game can load: on, in the library, with their files there, and without Windows code.
    /// What can't be loaded is left out and said in `notes`, never an error: one missing mod doesn't stop the game.
    public static func plan(_ entries: [Profile.ModEntry], library: [LibraryMod]) -> Plan {
        var plan = Plan()
        let known = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        for entry in entries where entry.isOn && entry.modID != EngineLaunch.fixesFolder && !entry.modID.isEmpty && seen.insert(entry.modID).inserted {
            guard let mod = known[entry.modID] else { plan.notes.append("Left out \(entry.modID): it is not in the library"); continue }
            guard mod.exists else { plan.notes.append("Left out “\(mod.name)”: its files are gone"); continue }
            guard !mod.needsWindowsCode else { plan.notes.append("Left out “\(mod.name)”: it needs Windows code"); continue }
            plan.items.append(Item(mod: mod, chosen: entry.optionValues))
        }
        // The game reorders the list itself when it starts; writing it already in that order makes what the player sees what wins.
        let order = ModOrder.engineOrder(plan.items.map { ModOrder.Item(id: $0.mod.id, name: $0.mod.name, isOn: true, info: $0.mod.info) })
        if !order.moves.isEmpty {
            let byID = Dictionary(plan.items.map { ($0.mod.id, $0) }, uniquingKeysWith: { first, _ in first })
            plan.items = order.ids.compactMap { byID[$0] }
            for move in order.moves {
                plan.notes.append("Moved “\(byID[move.who]?.mod.name ?? move.who)” \(move.below ? "below" : "above") “\(byID[move.other]?.mod.name ?? move.other)”, as its order rules say")
            }
        }
        return plan
    }

    public static func xml(language: Profile.GameLanguage, items: [Item]) -> String {
        var text = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<Profile Language=\"\(escape(language.rawValue))\">\n"
        for item in items {
            text += "  <Mod Path=\"\(escape(item.mod.contentURL.path))\""
            let options = item.chosen.map { ($0.key.lowercased(), $0.value) }.sorted { $0.0 < $1.0 }
            if options.isEmpty {
                text += " />\n"
                continue
            }
            text += ">\n"
            for (id, value) in options {
                text += "    <Option ID=\"\(escape(id))\" Value=\"\(value)\" />\n"
            }
            text += "  </Mod>\n"
        }
        text += "  <Mod Path=\"\(EngineLaunch.fixesFolder)\" />\n</Profile>\n"
        return text
    }

    /// XML attribute text: the five special characters escaped, and the characters XML 1.0 forbids left out.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            case "\t", "\n", "\r": out += " "
            default:
                let value = scalar.value
                if value >= 0x20, value != 0xFFFE, value != 0xFFFF, !(0xFDD0...0xFDEF).contains(value) { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }
}
