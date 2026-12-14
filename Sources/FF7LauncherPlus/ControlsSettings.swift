import AppKit
import FF7LauncherPlusKit
import SwiftUI

/// What a key press means while the tab waits for a key.
enum KeyPress: Equatable {
    /// Not ours: the event goes on (a menu shortcut, the Command key itself).
    case pass
    /// Ours, and nothing to do (a key coming back up, a key held down).
    case swallow
    /// Esc: stop waiting.
    case cancel
    /// Esc and F1 can't be buttons; keep waiting.
    case unusable(Int)
    /// A key with ⌘ can't be a button; the event goes on so the shortcut still works.
    case command
    case key(Int)

    /// `down` is only for a modifier key (it comes through flagsChanged: pressed or released).
    static func classify(code: Int, isModifierChange: Bool, down: Bool, command: Bool, isRepeat: Bool) -> KeyPress {
        if isModifierChange {
            // Shift, Control, Option and Caps Lock can be buttons (Shift is Square). Command and Fn are not.
            guard [56, 60, 59, 62, 58, 61, 57].contains(code) else { return .pass }
            return down ? .key(code) : .swallow
        }
        if command { return .command }
        if isRepeat { return .swallow }
        if code == 53 { return .cancel }
        return KeyMap.isUsable(code) ? .key(code) : .unusable(code)
    }
}

/// Waiting for a key on one button's row. The monitor exists only while waiting, and is removed whenever waiting ends:
/// a key, Esc, Cancel, another tab, another profile, the window closing.
@Observable
final class KeyCapture {
    struct Waiting: Equatable {
        var button: KeyMap.Button
        var adding: Bool
    }

    enum Note: Equatable {
        /// The key was another button's.
        case moved(key: Int, from: KeyMap.Button)
        case unusable(key: Int)
        case command
    }

    var waiting: Waiting?
    var note: Note?
    /// The row the note is shown on: the one that waited. The list scrolls, so a note at its top could be out of sight.
    var noteButton: KeyMap.Button?
    private var monitor: Any?
    private var closing: (any NSObjectProtocol)?

    var isListening: Bool { monitor != nil }

    func start(_ waiting: Waiting, handler: @escaping (_ code: Int, _ isModifierChange: Bool, _ flags: NSEvent.ModifierFlags, _ isRepeat: Bool) -> Bool) {
        stop()
        note = nil
        noteButton = waiting.button
        self.waiting = waiting
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let code = Int(event.keyCode), isModifier = event.type == .flagsChanged
            let flags = event.modifierFlags, isRepeat = event.type == .keyDown && event.isARepeat
            let consumed = MainActor.assumeIsolated { handler(code, isModifier, flags, isRepeat) }
            return consumed ? nil : event
        }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let closing { NotificationCenter.default.removeObserver(closing) }
        monitor = nil
        closing = nil
        waiting = nil
    }
}

extension AppModel {
    /// Change (replaces the button's keys) or Add (one more) on a button's row.
    func waitForKey(_ button: KeyMap.Button, adding: Bool) {
        keyCapture.start(.init(button: button, adding: adding)) { [weak self] code, isModifier, flags, isRepeat in
            guard let self else { return false }
            var down = false
            if isModifier {
                switch code {
                case 56, 60: down = flags.contains(.shift)
                case 59, 62: down = flags.contains(.control)
                case 58, 61: down = flags.contains(.option)
                case 57: down = flags.contains(.capsLock)
                default: break
                }
            }
            let press = KeyPress.classify(code: code, isModifierChange: isModifier, down: down,
                                          command: flags.contains(.command), isRepeat: isRepeat)
            return self.handle(press)
        }
    }

    /// Acts on a press; true when the event is ours.
    @discardableResult
    func handle(_ press: KeyPress) -> Bool {
        switch press {
        case .pass: return false
        case .swallow: return true
        case .cancel: keyCapture.stop(); return true
        case .command: keyCapture.note = .command; return false
        case .unusable(let code): keyCapture.note = .unusable(key: code); return true
        case .key(let code):
            guard let waiting = keyCapture.waiting, let profile = currentProfile else { keyCapture.stop(); return true }
            var map = profile.keyMap
            let result = map.assign(code, to: waiting.button, adding: waiting.adding)
            keyCapture.stop()
            if case .set(let moved) = result {
                setting(\.keyMap, fallback: profile.keyMap).wrappedValue = map
                keyCapture.note = moved.map { .moved(key: code, from: $0) }
            }
            return true
        }
    }

    func resetKeys(_ button: KeyMap.Button? = nil) {
        guard let profile = currentProfile else { return }
        var map = profile.keyMap
        if let button { map.reset(button) } else { map.reset() }
        keyCapture.note = nil
        setting(\.keyMap, fallback: profile.keyMap).wrappedValue = map
    }
}

extension KeyMap.Button {
    /// The button's name, as the game's menus say it.
    var name: String {
        switch self {
        case .up: String(localized: "Up")
        case .down: String(localized: "Down")
        case .left: String(localized: "Left")
        case .right: String(localized: "Right")
        case .ok: String(localized: "OK")
        case .cancel: String(localized: "Cancel")
        case .menu: String(localized: "Menu")
        case .square: String(localized: "Square")
        case .l1: "L1"
        case .r1: "R1"
        case .l2: "L2"
        case .r2: "R2"
        case .l3: "L3"
        case .r3: "R3"
        case .select: String(localized: "Select")
        case .start: String(localized: "Start")
        }
    }

    /// The name with the PlayStation symbol the game's own buttons carry.
    var title: String {
        switch self {
        case .ok: "\(name) ○"
        case .cancel: "\(name) ×"
        case .menu: "\(name) △"
        case .square: "\(name) □"
        default: name
        }
    }

    static let moves: [KeyMap.Button] = [.up, .down, .left, .right]
    static let buttons: [KeyMap.Button] = [.ok, .cancel, .menu, .square, .l1, .r1, .l2, .r2, .l3, .r3, .select, .start]
}

extension KeyMap {
    /// "Return or K", or nil when the button has no key.
    func keysText(of button: Button, names: KeyNames = .shared) -> String? {
        let keys = keys(of: button)
        guard !keys.isEmpty else { return nil }
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return keys.map { names.name(of: $0) }.formatted(.list(type: .or, width: .standard).locale(locale))
    }
}

/// The keyboard keys of a profile's buttons and the controller's rumble (S-020).
struct ControlsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let profile = model.shownProfile
        ProfileSettingsHeader()
            .onChange(of: profile.id) { model.keyCapture.stop() }
            .onDisappear { model.keyCapture.stop() }
        Section("Move") {
            ForEach(KeyMap.Button.moves, id: \.self) { KeyRow(button: $0, map: profile.keyMap) }
        }
        Section("Buttons") {
            ForEach(KeyMap.Button.buttons, id: \.self) { KeyRow(button: $0, map: profile.keyMap) }
            LabeledContent {
                Button("Reset to Standard") { model.resetKeys() }
                    .tint(Palette.accentText)
                    .disabled(profile.keyMap.isStandard)
            } label: {
                EmptyView()
            }
        }
        Section {
            Picker("Rumble", selection: model.setting(\.rumble, fallback: profile.rumble)) {
                ForEach(Profile.Rumble.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .tint(Palette.accentText)
        } header: {
            Text("Controller")
        } footer: {
            Text("The controller’s buttons are changed in the game, under Config > Controller.")
        }
    }
}

private struct KeyRow: View {
    @Environment(AppModel.self) private var model
    let button: KeyMap.Button
    let map: KeyMap

    var body: some View {
        let names = KeyNames.shared
        let waiting = model.keyCapture.waiting
        let isWaiting = waiting?.button == button
        let text = map.keysText(of: button, names: names)
        VStack(alignment: .leading, spacing: Space.xs) {
            keys(text: text, waiting: waiting, isWaiting: isWaiting)
            if let note = model.keyCapture.note, model.keyCapture.noteButton == button {
                NoteRow(note: note, map: map)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func keys(text: String?, waiting: KeyCapture.Waiting?, isWaiting: Bool) -> some View {
        HStack(spacing: Space.sm) {
            Text(verbatim: button.title)
                .frame(width: 84, alignment: .leading)
            Group {
                if isWaiting {
                    Text("Press a key…").foregroundStyle(Palette.accentText)
                } else if let text {
                    Text(verbatim: text).foregroundStyle(.secondary)
                } else {
                    Text("No key").foregroundStyle(.orange)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !map.isStandard(button) && !isWaiting {
                Button { model.resetKeys(button) } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .help("Reset to Standard")
                    .accessibilityLabel(Text("Reset to Standard, \(button.name)"))
            }
            if isWaiting {
                Button("Cancel") { model.keyCapture.stop() }
            } else {
                Button("Change") { model.waitForKey(button, adding: false) }
                    .accessibilityLabel(Text("Change \(button.name)"))
            }
            Button("Add") { model.waitForKey(button, adding: true) }
                .disabled(waiting != nil)
                .accessibilityLabel(Text("Add a key to \(button.name)"))
        }
        .controlSize(.small)
        .tint(Palette.accentText)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(button.name), \(isWaiting ? String(localized: "Press a key…") : text ?? String(localized: "No key"))"))
    }
}

private struct NoteRow: View {
    let note: KeyCapture.Note
    let map: KeyMap

    var body: some View {
        switch note {
        case .moved(let key, let from):
            let key = KeyNames.shared.name(of: key)
            if let rest = map.keysText(of: from) {
                Label("\(key) was \(from.name). \(from.name) still has \(rest).", systemImage: "arrow.left.arrow.right")
                    .foregroundStyle(.secondary)
            } else {
                Label("\(key) was \(from.name). \(from.name) has no key now.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        case .unusable(let key):
            Label("\(KeyNames.shared.name(of: key)) can’t be used: the game keeps it for itself.", systemImage: "nosign")
                .foregroundStyle(.orange)
        case .command:
            Label("A key with ⌘ can’t be used.", systemImage: "nosign")
                .foregroundStyle(.orange)
        }
    }
}

extension Profile.Rumble {
    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .light: String(localized: "Light")
        case .strong: String(localized: "Strong")
        }
    }
}
