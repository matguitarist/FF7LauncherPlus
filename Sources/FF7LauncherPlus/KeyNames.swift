import AppKit
import Carbon.HIToolbox
import Foundation
import Observation

/// The names of keys, as the player's keyboard shows them. A key is a place on the keyboard (a macOS key code), so the
/// letter on it depends on the layout: code 12 is Q on a US keyboard and A on a French one. The letters come from the
/// current layout (the ASCII-capable one, so a Russian layout still gives Latin letters), read again when the layout
/// changes; Return, Space, Shift, the arrows and the keypad have names of their own, in the app's language.
@Observable
final class KeyNames {
    static let shared = KeyNames()

    /// The letter or sign on each key code for the current layout; changes when the layout does.
    private(set) var printable: [Int: String] = [:]
    private var observer: (any NSObjectProtocol)?

    init(watching: Bool = true) {
        reload()
        guard watching else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        var table: [Int: String] = [:]
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
            data.withUnsafeBytes { raw in
                guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
                for code in 0..<128 {
                    var dead: UInt32 = 0
                    var length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                                OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
                    guard status == noErr, length > 0 else { continue }
                    let text = String(utf16CodeUnits: characters, count: length).uppercased()
                    if text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) { table[code] = text }
                }
            }
        }
        printable = table
    }

    /// The key's name for the player's keyboard.
    func name(of code: Int) -> String {
        if let named = Self.named(code) { return named }
        // The keys with a name of their own are above; the keypad's digits and signs are not the main row's.
        return printable[code] ?? String(localized: "Key \(code)")
    }

    /// Names that don't depend on the layout. Nil for a key whose name is its letter or sign.
    static func named(_ code: Int) -> String? {
        switch code {
        case 126: "↑"
        case 125: "↓"
        case 123: "←"
        case 124: "→"
        case 36: String(localized: "Return")
        case 76: String(localized: "Enter (keypad)")
        case 51: String(localized: "Delete")
        case 117: String(localized: "Forward Delete")
        case 49: String(localized: "Space")
        case 48: String(localized: "Tab")
        case 53: String(localized: "Esc")
        case 56: String(localized: "Shift")
        case 60: String(localized: "Right Shift")
        case 59: String(localized: "Control")
        case 62: String(localized: "Right Control")
        case 58: String(localized: "Option")
        case 61: String(localized: "Right Option")
        case 57: String(localized: "Caps Lock")
        case 115: String(localized: "Home")
        case 119: String(localized: "End")
        case 116: String(localized: "Page Up")
        case 121: String(localized: "Page Down")
        case 114: String(localized: "Help")
        case 122: "F1"
        case 120: "F2"
        case 99: "F3"
        case 118: "F4"
        case 96: "F5"
        case 97: "F6"
        case 98: "F7"
        case 100: "F8"
        case 101: "F9"
        case 109: "F10"
        case 103: "F11"
        case 111: "F12"
        case 105: "F13"
        case 107: "F14"
        case 113: "F15"
        case 106: "F16"
        case 64: "F17"
        case 79: "F18"
        case 80: "F19"
        case 90: "F20"
        default: keypad(code).map { String(localized: "Keypad \($0)") }
        }
    }

    private static func keypad(_ code: Int) -> String? {
        [82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
         65: ".", 67: "*", 69: "+", 78: "-", 75: "/", 81: "=", 71: "⌧"][code]
    }
}
