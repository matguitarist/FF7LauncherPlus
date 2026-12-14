import Foundation

/// Mods that need Windows code (a DLL or a plugin the game would load): found from a mod.xml and a list of file names.
/// We only say what we found; "not found" is never "works".
public enum WindowsCode {
    static let extensions: Set<String> = ["dll", "asi"]

    /// What shows Windows code: the mod.xml's LoadLibrary, LoadAssembly, LoadPlugin and LoadPrograms, and any .dll or .asi file.
    public static func evidence(info: ModInfo?, fileNames: [String]) -> [String] {
        var found = info?.windowsCode ?? []
        for name in fileNames {
            let ext = (name as NSString).pathExtension.lowercased()
            if extensions.contains(ext), found.count < 8 { found.append(name.replacingOccurrences(of: "\\", with: "/")) }
        }
        return found
    }
}
