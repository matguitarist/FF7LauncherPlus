import FF7LauncherPlusKit
import SwiftUI

/// Which profile a Settings tab changes, with a picker when there are several (the one Play uses), and a word
/// while its game runs.
struct ProfileSettingsHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let profile = model.shownProfile
        Section {
            if model.profiles.count > 1 {
                Picker("Profile", selection: Binding(get: { profile.id }, set: { model.select($0) })) {
                    ForEach(model.profiles) { Text($0.name).tag($0.id) }
                }
                .tint(Palette.accentText)
            } else {
                LabeledContent("Profile") { Text(profile.name) }
            }
            if model.isRunning(profile) {
                Label("Takes effect the next time you play", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("These settings change “\(profile.name)” only. Each profile has its own.")
        }
    }
}

/// Full screen, shape, resolution, frame rate and the game's language, for one profile (S-007).
struct DisplaySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fallback = model.shownProfile
        ProfileSettingsHeader()
        Section("Screen") {
            Toggle("Full Screen", isOn: model.setting(\.fullScreen, fallback: fallback.fullScreen))
            Picker("Shape", selection: model.setting(\.shape, fallback: fallback.shape)) {
                ForEach(Profile.Shape.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .tint(Palette.accentText)
            Picker("Resolution", selection: model.setting(\.resolutionScale, fallback: fallback.resolutionScale)) {
                Text("Automatic").tag(0)
                ForEach(1...Profile.resolutionScaleRange.upperBound, id: \.self) { scale in
                    Text(verbatim: "\(scale)× (\(640 * scale)×\(480 * scale))").tag(scale)
                }
            }
            .tint(Palette.accentText)
            Picker("Frame Rate", selection: model.setting(\.frameRate, fallback: fallback.frameRate)) {
                ForEach(Profile.FrameRate.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .tint(Palette.accentText)
        }
        Section {
            Picker("Game Language", selection: model.setting(\.gameLanguage, fallback: fallback.gameLanguage)) {
                ForEach(model.languagesOffered(including: fallback.gameLanguage), id: \.self) { Text($0.displayName).tag($0) }
            }
            .tint(Palette.accentText)
        } footer: {
            Text("Only the languages your copy of FF7 has are offered.")
        }
    }
}

/// Music and effects volume, for one profile (S-007).
struct SoundSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fallback = model.shownProfile
        ProfileSettingsHeader()
        Section("Volume") {
            VolumeRow(title: "Music", value: model.setting(\.musicVolume, fallback: fallback.musicVolume))
            VolumeRow(title: "Sound Effects", value: model.setting(\.effectsVolume, fallback: fallback.effectsVolume))
        }
    }
}

private struct VolumeRow: View {
    let title: LocalizedStringKey
    let value: Binding<Int>

    var body: some View {
        LabeledContent {
            HStack(spacing: Space.md) {
                Slider(value: Binding(get: { Double(value.wrappedValue) },
                                      set: { value.wrappedValue = Profile.clamp(Int($0.rounded()), Profile.volumeRange) }),
                       in: 0...100, step: 5)
                Text(verbatim: "\(value.wrappedValue)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}

extension Profile.Shape {
    var title: String {
        switch self {
        case .fourThree: String(localized: "4:3 (original)")
        case .sixteenNine: String(localized: "16:9")
        case .sixteenTen: String(localized: "16:10")
        case .twentyOneNine: String(localized: "21:9")
        }
    }
}

extension Profile.FrameRate {
    var title: String {
        switch self {
        case .original: String(localized: "Original")
        case .standard: String(localized: "Standard")
        case .battles30: String(localized: "Battles at 30 FPS")
        case .sixty: String(localized: "60 FPS")
        }
    }
}

extension AppModel {
    /// The languages the picker offers: your copy's, or all four when it didn't say. The profile's own is kept in the
    /// list so it never shows as empty.
    func languagesOffered(including current: Profile.GameLanguage) -> [Profile.GameLanguage] {
        let copy = gameSource?.languages ?? []
        let offered = copy.isEmpty ? Profile.GameLanguage.allCases : Profile.GameLanguage.allCases.filter(copy.contains)
        return offered.contains(current) ? offered : offered + [current]
    }
}
