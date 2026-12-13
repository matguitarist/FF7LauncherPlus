import AppKit
import AppShellUpdates
import AppTestKit
import LogKitUI
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.sidebar) {
                ForEach(SidebarItem.allCases) { item in
                    HStack {
                        Label(item.title, systemImage: item.symbol)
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
            switch model.sidebar ?? .play {
            case .play:
                PlayPage()
            case .mods:
                EmptyPage(
                    page: .mods,
                    symbol: SidebarItem.mods.symbol,
                    title: "No Mods Yet",
                    message: "Mods that change the game will be listed here. You turn them on, set their options, and choose their load order.")
            case .browse:
                EmptyPage(
                    page: .browse,
                    symbol: SidebarItem.browse.symbol,
                    title: "Browse the Catalog",
                    message: "The catalog of mods to download will be here.")
            case .profiles:
                EmptyPage(
                    page: .profiles,
                    symbol: SidebarItem.profiles.symbol,
                    title: "No Profiles Yet",
                    message: "A profile is a set of mods and settings with its own saves.")
            case .log: LogPage()
            }
        }
        .noInitialFocus()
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
