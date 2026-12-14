import FF7LauncherPlusKit
import SwiftUI

/// Below the chosen copy on the Play page: Build Game, its progress, and what came of it. Inline, never a sheet.
struct BuildCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.build {
            case .building:
                BuildingView()
            case .canceled:
                if model.engine != nil {
                    // A rebuild: Play is as it was, with the game it had.
                    MessageCard(symbol: "stop.circle.fill", tint: .secondary, title: "Build canceled",
                                message: "Your last working game wasn’t changed. Rebuild picks up where it stopped.") {
                        Button("Rebuild") { model.startBuild() }.tint(Palette.accentText).controlSize(.large)
                    }
                } else {
                    MessageCard(symbol: "stop.circle.fill", tint: .secondary, title: "Build canceled",
                                message: "Nothing was changed. Build Game picks up where it stopped.") {
                        Button("Build Game") { model.startBuild() }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            case .ready(let waiting):
                MessageCard(symbol: "checkmark.circle.fill", tint: .green, title: "Ready to play",
                            message: waiting ? "The game that is running keeps its build. The new one is used once FF7 has quit."
                                : "The new build is in use.", note: "Your saves, mods and profiles stay as they are.") {
                    Button("Done") { model.build = .idle }.tint(Palette.accentText)
                }
            case .failed(let failure):
                MessageCard(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "The build didn’t finish",
                            message: LocalizedStringKey(failure.headline), note: model.engine != nil ? "Your last working game wasn’t changed." : nil) {
                    TryAgainButton()
                    Button("Show Log…") { model.showBuildLog = true }.tint(Palette.accentText)
                }
            case .toolsMissing:
                MessageCard(symbol: "wrench.and.screwdriver.fill", tint: .orange, title: "Install Apple’s Command Line Tools",
                            message: "The build needs them. Click Install, follow Apple’s steps, then come back and click Check Again.") {
                    Button("Install") { model.installCommandLineTools() }.buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Check Again") { model.startBuild() }.tint(Palette.accentText)
                }
            case .notEnoughSpace(let needed, let available):
                MessageCard(symbol: "internaldrive.fill", tint: .orange, title: "Not enough free space",
                            message: "Building needs \(needed.bytesText) of free space, and only \(available.bytesText) is free. Make some room, then try again.") {
                    TryAgainButton()
                }
            case .idle:
                // A game that is ready is the Play card's business.
                if model.readyEngine == nil {
                    StartView(anotherCopy: model.engineIsFromAnotherCopy)
                } else if model.upgradeAvailable {
                    UpgradeCard()
                }
            }
        }
        .sheet(isPresented: $model.showBuildLog) { BuildLogSheet() }
    }
}

private extension BuildFailure {
    /// What went wrong, for the player.
    var headline: String {
        switch kind {
        case .patch(let name): String(localized: "A patch doesn’t fit this version of the engine (\(name)).")
        case .fetch: String(localized: "The engine couldn’t be downloaded. Check your internet connection, and that a firewall such as LuLu or Little Snitch isn’t blocking FF7 Launcher Plus, then try again.")
        case .toolsDownload: String(localized: "The build tools couldn’t be downloaded. Check your internet connection, and that a firewall such as LuLu or Little Snitch isn’t blocking FF7 Launcher Plus, then try again.")
        case .damaged: String(localized: "A file the build needs is damaged, so it wasn’t used. Try again.")
        case .python: String(localized: "Python couldn’t be set up for the build. The log has the details.")
        case .step(let step): String(localized: "A step failed: \(step.title).")
        case .tools: String(localized: "The build tools couldn’t be set up. The log has the details.")
        case .rejected: String(localized: "The game that was built didn’t pass its checks, so it wasn’t kept.")
        case .copy: String(localized: "Your copy of FF7 can’t be used any more. Choose it again.")
        case .install: String(localized: "The game couldn’t be saved on this Mac.")
        case .busy: String(localized: "Another build is already running.")
        case .other: String(localized: "Something went wrong. The log has the details.")
        }
    }
}

/// Try Again: the main button of a first build, a quiet one beside a game that still plays.
private struct TryAgainButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.engine != nil {
            Button("Try Again") { model.startBuild() }.tint(Palette.accentText).controlSize(.large)
        } else {
            Button("Try Again") { model.startBuild() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

/// A game from an older recipe is in use: a quiet offer under Play, never in front of it (S-021).
private struct UpgradeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let change = BuildRecipe.current.whatChanged.text(for: Bundle.main.preferredLocalizations.first ?? "en")
        VStack(alignment: .leading, spacing: Space.md) {
            Label {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("A newer tested build is available").font(.headline)
                    if !change.isEmpty {
                        Text(change)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Your saves, mods and profiles stay as they are.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "arrow.triangle.2.circlepath").font(.title2).foregroundStyle(Palette.accentText)
            }
            HStack(spacing: Space.md) {
                Button("Rebuild") { model.startBuild() }
                    .tint(Palette.accentText)
                    .controlSize(.large)
                Text("About 15 minutes · 15 GB of free space needed")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
        .accessibilityElement(children: .contain)
    }
}

/// Build Game, with what will happen.
private struct StartView: View {
    @Environment(AppModel.self) private var model
    let anotherCopy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Label {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(anotherCopy ? "Build the game again" : "Build the game").font(.headline)
                    Text(anotherCopy
                         ? "This game was built from another copy of FF7. Build it again to play your new copy."
                         : "FF7 Launcher Plus makes the game on this Mac from your copy of FF7. Nothing leaves your Mac.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "hammer.fill").font(.title2).foregroundStyle(Palette.accentText)
            }
            HStack(spacing: Space.md) {
                Button("Build Game") { model.startBuild() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                Text("About 15 minutes · 15 GB of free space needed")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
    }
}

/// The step, a bar, the time left, and Cancel (which asks first).
private struct BuildingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = model.frozenNow ?? context.date
            let fraction = model.buildFraction(now: now)
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.buildStep.title).font(.headline)
                    Spacer(minLength: Space.sm)
                    Text(timeLeft(model.buildSecondsLeft(now: now)))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: fraction)
                    .accessibilityLabel(model.buildStep.title)
                    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
                HStack {
                    Text(model.engine != nil ? "Rebuilding the game on this Mac. You can keep playing meanwhile."
                         : "Building the game on this Mac. You can use other pages meanwhile.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: Space.sm)
                    Button("Cancel") { model.showCancelBuild = true }
                        .tint(Palette.accentText)
                }
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
        .confirmationDialog("Cancel the build?", isPresented: $model.showCancelBuild, titleVisibility: .visible) {
            Button("Cancel Build", role: .destructive) { model.cancelBuild() }
            Button("Keep Building", role: .cancel) {}
        } message: {
            Text(model.engine != nil ? "Your current game isn’t changed. Rebuild picks up where it stopped."
                 : "The game isn’t finished. Build Game picks up where it stopped.")
        }
    }

    private func timeLeft(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes <= 1 ? String(localized: "Less than a minute left") : String(localized: "About \(minutes) min left")
    }
}

/// A state with a title, a sentence, and its buttons.
private struct MessageCard<Buttons: View>: View {
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var note: LocalizedStringKey?
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Label {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title).font(.headline)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note {
                        Text(note).font(.callout).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint)
            }
            HStack(spacing: Space.md) { buttons }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner, highlighted: true)
    }
}

/// The end of the build's log, in a sheet.
struct BuildLogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text("Build Log").font(.headline)
            ScrollView {
                Text(text.isEmpty ? String(localized: "The log is empty.") : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.sm)
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.banner, style: .continuous))
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([BuildLog.url(in: Store.folder)]) }
                    .tint(Palette.accentText)
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.lg)
        .frame(width: 640, height: 420)
        .task { text = model.buildLogSeed ?? model.buildLogText() }
    }
}
