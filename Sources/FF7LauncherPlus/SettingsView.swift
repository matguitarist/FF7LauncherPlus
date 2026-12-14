import AppKit
import AppShellUpdates
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .noInitialFocus()
    }

    @ViewBuilder
    private func page(_ tab: SettingsTab) -> some View {
        Form {
            switch tab {
            case .general: GeneralSettings()
            case .display: DisplaySettings()
            case .sound: SoundSettings()
            case .controls: ControlsSettings()
            case .appearance: AppearanceSettings()
            case .updates: UpdateSettings()
            }
        }
        // Nothing may be written in the data while it is moved; General has the progress and Cancel.
        .disabled(model.isMoving && [.display, .sound, .controls].contains(tab))
        .formStyle(.grouped)
        .fitsContent()
        .frame(width: 520)
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case display
    case sound
    case controls
    case appearance
    case updates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .display: String(localized: "Display")
        case .sound: String(localized: "Sound")
        case .controls: String(localized: "Controls")
        case .appearance: String(localized: "Appearance")
        case .updates: String(localized: "Updates")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .display: "display"
        case .sound: "speaker.wave.2"
        case .controls: "keyboard"
        case .appearance: "paintpalette"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Language") {
            Picker("Language", selection: $model.language) {
                Text("System (\(AppLanguage.systemName))").tag(AppLanguage.system)
                ForEach(AppLanguage.available, id: \.self) { language in
                    Text(verbatim: language.name).tag(language)
                }
            }
            // The menu's value is accent text: the readable shade, not the fill.
            .tint(Palette.accentText)
            if model.language != AppLanguage.atLaunch {
                HStack {
                    Text("The new language applies after a restart.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart Now") { AppLanguage.relaunch() }
                        .tint(Palette.accentText)
                }
            }
        }
        StorageSettings()
    }
}

struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Automatic Updates") {
            Toggle(isOn: $model.checksForUpdates) {
                Text("Check for updates automatically")
                Text(updatesNote)
            }
            .disabled(!AppUpdater.shared.isAvailable)
            LabeledContent("Version \(Self.version)") {
                Button("Check Now") { AppUpdater.shared.checkForUpdates() }
                    .tint(Palette.accentText)
                    .disabled(!AppUpdater.shared.isAvailable)
            }
        }
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private var updatesNote: String {
        guard AppUpdater.shared.isAvailable else { return String(localized: "Updates are off in this build.") }
        guard let last = AppUpdater.shared.lastCheck else { return String(localized: "Looks once a day for a new version on GitHub.") }
        return String(localized: "Looks once a day for a new version on GitHub. Last checked \(last.formatted(.relative(presentation: .named))).")
    }
}
