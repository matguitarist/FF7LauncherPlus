import FF7LauncherPlusKit
import SwiftUI

/// The Play page once the game is built: the profile's Play button, what is running, and what went wrong. Inline.
struct PlayCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.md) {
            if let notice = model.playNotice {
                NoticeCard(notice: notice)
            }
            switch model.playState {
            case .idle, .starting:
                ReadyRow()
            case .playing(let since):
                PlayingRow(since: since, stopping: false)
            case .stopping:
                PlayingRow(since: Date(), stopping: true)
            }
        }
        .confirmationDialog("Stop FF7?", isPresented: $model.showStopConfirm, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { Task { await model.stopGame() } }
            Button("Keep Playing", role: .cancel) {}
        } message: {
            Text("Progress since your last save will be lost.")
        }
    }
}

/// The big Play button, when the profile was last played, and for how long.
private struct ReadyRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let profile = model.shownProfile
        VStack(alignment: .leading, spacing: Space.md) {
            if model.profiles.count > 1 {
                HStack(spacing: Space.sm) {
                    Text("Profile").foregroundStyle(.secondary)
                    Picker("Profile", selection: Binding(get: { profile.id }, set: { model.select($0) })) {
                        ForEach(model.profiles) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .tint(Palette.accentText)
                    .disabled(model.playState == .starting)
                    Spacer(minLength: 0)
                }
            }
            if model.modProblemCount > 0 {
                Button { model.sidebar = .mods } label: {
                    Label(model.modProblemCount == 1 ? String(localized: "1 mod problem") : String(localized: "\(model.modProblemCount) mod problems"),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.link)
                .help("Some mods need another mod, don’t work together, or are in the wrong order. Play isn’t blocked.")
            }
            HStack(alignment: .center, spacing: Space.xl) {
                playButton
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(profile.lastPlayed.map { String(localized: "Last played \($0.formatted(date: .abbreviated, time: .shortened))") }
                         ?? String(localized: "Not played yet"))
                    Text("Play time \(Self.duration(profile.playTime))")
                    if let current = model.currentProfile {
                        Button("Save Backups…") { model.showBackups(current) }
                            .buttonStyle(.link)
                            .foregroundStyle(Palette.accentText)
                            .tint(Palette.accentText)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
    }

    private var playButton: some View {
        Button { Task { await model.play() } } label: {
                HStack(spacing: Space.sm) {
                    if model.playState == .starting { ProgressView().controlSize(.small) } else { Image(systemName: "play.fill") }
                    Text("Play")
                }
                .font(.title3.weight(.semibold))
                .padding(.horizontal, Space.lg)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canPlay)
            .help("Play (⌘R)")
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds >= 60 else { return String(localized: "less than a minute") }
        return Duration.seconds(seconds.rounded(.down)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// FF7 is running: since when, Stop, and the log.
private struct PlayingRow: View {
    @Environment(AppModel.self) private var model
    let since: Date
    let stopping: Bool

    var body: some View {
        HStack(alignment: .center, spacing: Space.md) {
            Image(systemName: "gamecontroller.fill")
                .font(.title2)
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(stopping ? "Stopping FF7…" : "FF7 is running").font(.headline)
                if !stopping {
                    Text("Started at \(since.formatted(date: .omitted, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Space.sm)
            Button("Show Log…") { model.showGameLog = true }
                .tint(Palette.accentText)
            Button("Stop") { model.showStopConfirm = true }
                .controlSize(.large)
                .disabled(stopping)
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
        .accessibilityElement(children: .contain)
    }
}

/// Something that went wrong with Play, and what to do.
private struct NoticeCard: View {
    @Environment(AppModel.self) private var model
    let notice: PlayNotice

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Label {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title).font(.headline)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .copyMissing(let path) = notice {
                        Text(path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            } icon: {
                Image(systemName: symbol).font(.title2).foregroundStyle(.orange)
            }
            if case .stoppedUnexpectedly = notice {
                Button("Show Log…") { model.showGameLog = true }.tint(Palette.accentText)
            }
            if case .backupFailed = notice {
                HStack(spacing: Space.md) {
                    Button("Play Anyway") { Task { await model.play(backUpFirst: false) } }
                        .tint(Palette.accentText)
                        .disabled(!model.canPlay)
                    if let profile = model.currentProfile {
                        Button("Save Backups…") { model.showBackups(profile) }.tint(Palette.accentText)
                    }
                }
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner, highlighted: true)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch notice {
        case .copyMissing: "externaldrive.badge.xmark"
        default: "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch notice {
        case .stoppedUnexpectedly: String(localized: "FF7 stopped unexpectedly")
        case .copyMissing: String(localized: "FF7 can’t be found")
        case .engineMissing, .copyChanged: String(localized: "The game needs to be built again")
        case .couldNotPrepare, .couldNotStart: String(localized: "FF7 couldn’t start")
        case .backupFailed: String(localized: "Your saves couldn’t be backed up")
        }
    }

    private var message: String {
        switch notice {
        case .stoppedUnexpectedly:
            String(localized: "The game ended without finishing. The log may say why. Your saves are kept.")
        case .copyMissing:
            String(localized: "Your copy of FF7 isn’t where it was. If it is on an external drive, connect the drive, then press Play again.")
        case .engineMissing:
            String(localized: "The game’s files are missing. Build the game again.")
        case .copyChanged:
            String(localized: "Your copy of FF7 has changed since the game was built. Build the game again.")
        case .couldNotPrepare:
            String(localized: "FF7 Launcher Plus couldn’t prepare this profile’s folder. The Log page has the details.")
        case .couldNotStart:
            String(localized: "The game’s program wouldn’t open. The Log page has the details.")
        case .backupFailed(let reason):
            String(localized: "The game was not started. \(reason) Play Anyway starts it without a backup.")
        }
    }
}

/// Your copy of FF7, in one row, once a game is built from it.
struct CompactCopyCard: View {
    @Environment(AppModel.self) private var model
    let source: GameSource

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Your copy of FF7 is ready").font(.subheadline.weight(.medium))
                Text(source.folderPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Space.sm)
            Button("Change…") { model.isChanging = true }
                .tint(Palette.accentText)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
    }
}
