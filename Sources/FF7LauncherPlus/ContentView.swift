import AppKit
import AppShellUpdates
import AppTestKit
import LogKitUI
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    private func addMods(_ urls: [URL]) { model.addMods(urls) }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.sidebar) {
                ForEach(SidebarItem.allCases) { item in
                    HStack {
                        Label(item.title, systemImage: item.symbol)
                        if item == .mods, !model.updatesWaiting.isEmpty {
                            Spacer(minLength: Space.sm)
                            Text(verbatim: String(model.updatesWaiting.count))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityLabel(String(localized: "\(model.updatesWaiting.count) updates available"))
                        }
                        if item == .browse, model.downloadCount > 0 {
                            Spacer(minLength: Space.sm)
                            Text(verbatim: String(model.downloadCount))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityLabel(String(localized: "\(model.downloadCount) downloading"))
                        }
                        if item == .play, model.isBuilding {
                            Spacer(minLength: Space.sm)
                            TimelineView(.periodic(from: .now, by: 2)) { _ in
                                ProgressView(value: model.buildFraction())
                                    .progressViewStyle(.circular)
                                    .controlSize(.small)
                                    .accessibilityLabel(model.buildStep.title)
                            }
                        }
                    }
                    .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            if let missing = model.dataMissing {
                DriveMissingPage(path: missing.path, drive: missing.drive)
            } else if model.isMoving, model.sidebar != .log {
                // Nothing may be written in the data while it is copied.
                EmptyPage(page: model.sidebar ?? .play, symbol: "externaldrive.badge.timemachine", title: "Moving Your Data",
                          message: "This page comes back when the move is done. Settings > General shows the progress.")
            } else {
                switch model.sidebar ?? .play {
                case .play: PlayPage()
                case .mods: ModsPage()
                case .browse: BrowsePage()
                case .profiles: ProfilesPage()
                case .log: LogPage()
                }
            }
        }
        .noInitialFocus()
        .dropDestination(for: URL.self) { urls, _ in
            // Mods dropped anywhere in the window; the Play page's own drop (your copy of FF7) takes precedence there.
            addMods(urls)
            return true
        }
        .modifier(ProfileDialogs())
        .task {
            model.load()
            SeedData.addIfRequested(model: model)
            if TestRun.isSeeded() { FixtureHome.build() }
            await model.startGame()
            SelfTest.runIfRequested(model: model)
            Snapshot.runIfRequested(model: model, openSettings: openSettings)
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable {
    case play
    case mods
    case browse
    case profiles
    case log

    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: String(localized: "Play")
        case .mods: String(localized: "Mods")
        case .browse: String(localized: "Browse")
        case .profiles: String(localized: "Profiles")
        case .log: String(localized: "Log")
        }
    }

    var symbol: String {
        switch self {
        case .play: "play.fill"
        case .mods: "puzzlepiece.extension"
        case .browse: "square.grid.2x2"
        case .profiles: "square.stack"
        case .log: "doc.text.magnifyingglass"
        }
    }
}

/// A page with nothing on it yet: what it is for.
struct EmptyPage: View {
    /// The page's name, for the window and toolbar title.
    let page: SidebarItem
    let symbol: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(message))
            .gridArea("empty-page")
            .navigationTitle(page.title)
    }
}

struct LogPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LogViewer(
            model: model.logViewer,
            options: LogViewerOptions(
                emptyTitle: String(localized: "No Activity Yet"),
                emptyMessage: String(localized: "What FF7 Launcher Plus does is written here: checks, builds, and each time the game starts or stops.")
            )
        )
        .navigationTitle("Log")
    }
}

enum SeedData {
    static func addIfRequested(model: AppModel) {
        guard TestRun.isSeeded() else { return }
        let log = model.log
        guard log.entries.isEmpty else { return }
        log.post(.info, "Initialized FF7 Launcher Plus workspace", source: "App")
        log.post(.info, "Opened the data folder", source: "App")
    }
}
