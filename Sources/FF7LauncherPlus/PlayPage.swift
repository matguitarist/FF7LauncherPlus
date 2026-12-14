import FF7LauncherPlusKit
import LauncherKitUI
import SwiftUI
import UniformTypeIdentifiers

/// Play: finds the player's copy of FF7, checks it, and keeps the one they choose. Only reads their folder.
struct PlayPage: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    private var showsPicker: Bool {
        model.gameSource == nil || model.isChanging || model.savedCopyState != .usable
    }

    /// A game is built from the chosen copy: the page is about playing it.
    private var isReady: Bool { model.readyEngine != nil }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.lg) {
                    PageHeader(
                        symbol: "play.fill",
                        title: isReady ? model.shownProfile.name : String(localized: "Your Copy of FF7"),
                        summary: isReady
                            ? String(localized: "The game was built on this Mac from your copy of FF7.")
                            : String(localized: "Play builds the game on this Mac from the copy of FF7 you own. Your files are only read, never changed.")
                    ) {}
                    .gridProbe("play-header", area: "play-page", edge: "leading")

                    Divider()
                        .gridProbe("play-divider", area: "play-page", edge: "leading")

                    if let source = model.gameSource, model.savedCopyState == .usable, !model.isChanging {
                        if isReady {
                            PlayCard()
                                .gridProbe("play-card", area: "play-page", edge: "leading")
                            if model.build != .idle || model.upgradeAvailable {
                                BuildCard()
                                    .gridProbe("play-build", area: "play-page", edge: "leading")
                            }
                            CompactCopyCard(source: source)
                                .gridProbe("play-chosen", area: "play-page", edge: "leading")
                        } else {
                            ChosenCopyCard(source: source)
                                .gridProbe("play-chosen", area: "play-page", edge: "leading")
                            BuildCard()
                                .gridProbe("play-build", area: "play-page", edge: "leading")
                        }
                    } else {
                        if let source = model.gameSource, model.savedCopyState != .usable {
                            SavedCopyProblem(source: source, state: model.savedCopyState)
                                .gridProbe("play-saved-problem", area: "play-page", edge: "leading")
                        }
                        if let chosen = model.chosenProblem {
                            ProblemMessage(problem: chosen.problem, name: chosen.folderName)
                                .gridProbe("play-chosen-problem", area: "play-page", edge: "leading")
                        }
                        if showsPicker { picker }
                    }
                }
                .padding(Space.xl)
                .frame(width: 600)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(.separator, lineWidth: 1))
                .gridArea("play-page")
            }
            .padding(Space.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Radius.banner, style: .continuous)
                    .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .padding(Space.sm)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !model.isChecking else { return false }
            Task { await model.choose(url) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .sheet(isPresented: $model.showGameLog) {
            GameLogSheet(log: model.gameLogURL, profileName: model.shownProfile.name)
        }
        .navigationTitle(SidebarItem.play.title)
        .fileImporter(isPresented: $model.showChooser, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await model.choose(url) } }
        }
    }

    @ViewBuilder
    private var picker: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if model.isLooking {
                if model.showsLooking {
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("Looking for FF7…").foregroundStyle(.secondary)
                    }
                    .padding(Space.md)
                    .accessibilityElement(children: .combine)
                    .gridProbe("play-looking", area: "play-page", edge: "leading")
                }
            } else if model.copies.isEmpty {
                NoCopyFound()
                    .gridProbe("play-none", area: "play-page", edge: "leading")
            } else {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text("Copies Found")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(model.copies) { found in
                        CopyRow(found: found, isSelected: model.selectedCopy == found.id)
                    }
                }
                .gridProbe("play-copies", area: "play-page", edge: "leading")
            }

            HStack(spacing: Space.md) {
                Button("Choose Folder…") { model.showChooser = true }
                    .controlSize(.large)
                    .tint(Palette.accentText)
                    .disabled(model.isChecking)
                if model.isChecking {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                }
                if model.isChanging {
                    Button("Cancel") {
                        model.isChanging = false
                        model.chosenProblem = nil
                    }
                    .buttonStyle(.borderless)
                    .tint(Palette.accentText)
                }
            }
            .gridProbe("play-actions", area: "play-page", edge: "leading")

            Text("You can also drop the folder anywhere on this page.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// One copy the finder found: where, and either a Use This Copy button or what is wrong.
private struct CopyRow: View {
    @Environment(AppModel.self) private var model
    let found: FoundCopy
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .top, spacing: Space.md) {
                Image(systemName: found.copy != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(found.copy != nil ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(found.candidate.found.text)
                        .font(.headline)
                    Text(found.candidate.folder.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: Space.sm)
                if found.copy != nil {
                    if isSelected {
                        Button("Use This Copy") { model.useCopy(found) }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Use This Copy") { model.useCopy(found) }
                            .tint(Palette.accentText)
                    }
                }
            }
            if let problem = found.problem {
                ProblemText(problem: problem, name: found.candidate.folder.lastPathComponent)
            }
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner, highlighted: isSelected)
        .contentShape(.rect)
        .onTapGesture { if found.copy != nil { model.selectedCopy = found.id } }
    }
}

private struct NoCopyFound: View {
    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No Copy of FF7 Found")
                .font(.headline)
            Text("Install FF7 from Steam (the 2026 release), or choose the folder that holds it.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity)
        .cardBackground(Radius.banner)
    }
}

/// The copy the player chose: where it is, what languages it has, and Change….
private struct ChosenCopyCard: View {
    @Environment(AppModel.self) private var model
    let source: GameSource

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Your copy of FF7 is ready").font(.headline)
                    Text(source.found.text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: Space.sm)
                if let sha = source.exeSHA1 {
                    Tag(text: String(localized: "SHA-1 \(String(sha.prefix(8)))"), symbol: "lock.shield")
                }
            }
            Text(source.folderPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if !source.languages.isEmpty {
                HStack(spacing: Space.sm) {
                    Text("Languages").font(.callout.weight(.medium))
                    ForEach(source.languages, id: \.self) { language in
                        Tag(text: Self.name(of: language), symbol: "character.bubble")
                    }
                }
            }
            HStack {
                Button("Change…") { model.isChanging = true }
                    .tint(Palette.accentText)
                Spacer(minLength: 0)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner)
    }

    static func name(of language: Profile.GameLanguage) -> String {
        (Locale.current.localizedString(forLanguageCode: language.rawValue) ?? language.rawValue).localizedCapitalized
    }
}

/// The saved copy is gone or no longer works.
private struct SavedCopyProblem: View {
    let source: GameSource
    let state: SavedCopyState

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            switch state {
            case .problem(let problem):
                ProblemText(problem: problem, name: URL(fileURLWithPath: source.folderPath).lastPathComponent)
            default:
                Label("Your copy of FF7 has moved or been deleted. Choose it again.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.primary)
                    .symbolRenderingMode(.multicolor)
            }
            Text(source.folderPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(Radius.banner, highlighted: true)
    }
}

/// A typed problem as a banner.
private struct ProblemMessage: View {
    let problem: GameProblem
    let name: String

    var body: some View {
        ProblemText(problem: problem, name: name)
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(Radius.banner, highlighted: true)
    }
}

/// What is wrong, and what to do.
private struct ProblemText: View {
    let problem: GameProblem
    let name: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(headline).font(.subheadline.weight(.medium))
                Text(advice).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        switch problem {
        case .notFF7: String(localized: "This folder doesn’t look like FF7.")
        case .wrongVersion: String(localized: "This is a different version of FF7. You need the 2026 Steam release.")
        case .missingData: String(localized: "Some of the game’s data is missing.")
        case .unreadable: String(localized: "FF7 Launcher Plus can’t read this folder.")
        }
    }

    private var advice: String {
        switch problem {
        case .notFF7:
            String(localized: "Choose the folder named “FINAL FANTASY VII Steam Edition”, or drop it on this page.")
        case .wrongVersion:
            String(localized: "In Steam, install FINAL FANTASY VII (2026), then look again.")
        case .missingData(let names):
            String(localized: "Missing: \(names.joined(separator: ", ")). In Steam, verify the game’s files, then choose the folder again.")
        case .unreadable:
            String(localized: "Check that the drive is connected and that you can open the folder in Finder.")
        }
    }
}

extension GameSource.Found {
    /// Where the copy was found, for the player.
    var text: String {
        switch self {
        case .steam: String(localized: "Found in Steam on this Mac")
        case .crossover(let bottle): String(localized: "Found in the CrossOver bottle “\(bottle)”")
        case .chosen: String(localized: "You chose this folder")
        }
    }
}
