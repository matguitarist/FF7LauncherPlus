import AppKit
import FF7LauncherPlusKit
import FF7Mods
import SwiftUI

/// A catalog mod's picture: fetched when its row is shown, from disk after that.
struct CatalogPicture: View {
    @Environment(AppModel.self) private var model
    let mod: CatalogMod
    var size: CGSize
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "puzzlepiece.extension").font(.title3).foregroundStyle(.tertiary)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(.quaternary.opacity(0.4))
        .clipShape(.rect(cornerRadius: Radius.control, style: .continuous))
        .accessibilityHidden(true)
        .task(id: mod.id) {
            guard let pictures = model.pictures, let url = await pictures.picture(for: mod) else { return }
            image = await Task.detached(priority: .utility) { NSImage(contentsOf: url) }.value
        }
    }
}

/// The Browse page (S-013): the catalog as a list with an inspector, like Mods.
struct BrowsePage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.browseState {
            case .loading:
                VStack(spacing: Space.md) {
                    ProgressView().controlSize(.large)
                    Text("Loading the catalog…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable:
                ContentUnavailableView {
                    Label("The Catalog Isn’t Available", systemImage: "wifi.slash")
                } description: {
                    Text("FF7 Launcher Plus has no copy of the catalog yet, and couldn’t get one. Check your connection.")
                } actions: {
                    Button("Try Again") { model.refreshCatalog() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            case .list:
                BrowseList()
            }
        }
        .inspector(isPresented: .constant(model.browseState == .list)) {
            BrowseInspector()
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .searchable(text: $model.browseQuery, placement: .toolbar, prompt: "Search the Catalog")
        .toolbar {
            ToolbarItemGroup {
                Picker("Category", selection: $model.browseCategory) {
                    Text("All Categories").tag(String?.none)
                    Divider()
                    ForEach(model.catalogCategories, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .help("Show one category")
                .disabled(model.catalog.isEmpty)
                Picker("Sort", selection: $model.browseSort) {
                    ForEach(BrowseSort.allCases) { Text($0.title).tag($0) }
                }
                .help("Sort the catalog")
                .disabled(model.catalog.isEmpty)
                Button { model.refreshCatalog() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh the catalog (⌘R)")
                    .disabled(model.catalogTask != nil)
            }
        }
        .navigationTitle(SidebarItem.browse.title)
        .gridArea("browse-page")
        .task { model.openBrowse() }
    }
}

/// "Showing the catalog from <date>" with Try Again.
struct OfflineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: "wifi.slash").foregroundStyle(.orange)
            Text(model.catalogDate.map { String(localized: "Showing the catalog from \($0.formatted(date: .abbreviated, time: .omitted))") }
                 ?? String(localized: "Showing the catalog you have"))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.sm)
            Button("Try Again") { model.refreshCatalog() }
                .controlSize(.small)
                .disabled(model.catalogTask != nil)
        }
        .padding(Space.md)
        .cardBackground(Radius.banner)
        .accessibilityElement(children: .combine)
    }
}

struct BrowseList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let mods = model.catalogMods
        VStack(spacing: 0) {
            if model.catalogIsOffline {
                OfflineBanner()
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.md)
                    .padding(.bottom, Space.sm)
            }
            if mods.isEmpty {
                ContentUnavailableView {
                    Label("No Mods Found", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing in the catalog matches your search.")
                } actions: {
                    Button("Clear Search") { model.clearSearch() }
                }
            } else {
                List(selection: $model.browseSelection) {
                    ForEach(mods) { mod in
                        BrowseRow(mod: mod).tag(mod.id)
                    }
                }
            }
        }
    }
}

struct BrowseRow: View {
    @Environment(AppModel.self) private var model
    let mod: CatalogMod

    var body: some View {
        HStack(spacing: Space.md) {
            CatalogPicture(mod: mod, size: CGSize(width: 48, height: 32))
            VStack(alignment: .leading, spacing: 2) {
                Text(mod.name).lineLimit(1)
                Text([mod.author, AppModel.sizeText(kb: mod.sizeKB)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.sm)
            if let result = model.check(for: mod), result.verdict != .noneFound {
                Image(systemName: result.verdict == .needsWindowsCode ? "exclamationmark.triangle.fill" : "questionmark.circle")
                    .foregroundStyle(result.verdict == .needsWindowsCode ? .orange : .secondary)
                    .help(result.verdict == .needsWindowsCode ? String(localized: "Needs Windows code; FF7 Launcher Plus can’t run it") : String(localized: "Couldn’t check before downloading"))
                    .accessibilityLabel(result.verdict == .needsWindowsCode ? String(localized: "Needs Windows code") : String(localized: "Couldn’t check"))
            }
            RowState(mod: mod)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct BrowseInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let mod = model.selectedCatalogMod {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    CatalogPicture(mod: mod, size: CGSize(width: 260, height: 160)).frame(maxWidth: .infinity)
                        .task(id: mod.id) { model.checkSelected() }
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(mod.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Text([mod.version, mod.author].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                        Text([mod.category, AppModel.sizeText(kb: mod.sizeKB), mod.releaseDate].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !mod.description.isEmpty { Text(mod.description).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    if !mod.releaseNotes.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("Release Notes").font(.headline)
                            Text(mod.releaseNotes).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    CheckLine(mod: mod)
                    DownloadControls(mod: mod)
                    if ModLink.plan(mod.links).browser == nil, let url = URL(string: mod.page), ModNetwork.isWeb(url) {
                        Button("Open Web Page") { model.openWebPage(mod.page) }
                            .buttonStyle(.bordered).controlSize(.small).tint(Palette.accentText)
                    }
                }
                .padding(Space.lg)
            }
        } else {
            ContentUnavailableView("Select a Mod", systemImage: "sidebar.right", description: Text("Its picture and description show here."))
        }
    }
}

/// The Browse menu: Refresh (⌘R).
struct BrowseCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Catalog") {
            Button("Refresh") { model.sidebar = .browse; model.refreshCatalog() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.sidebar != .browse || model.catalogTask != nil)
        }
    }
}

/// What a row says about its mod besides its name: where its download is, or that it is in the library.
struct RowState: View {
    @Environment(AppModel.self) private var model
    let mod: CatalogMod

    var body: some View {
        if let job = model.download(for: mod) {
            switch job.phase {
            case .downloading:
                HStack(spacing: Space.xs) {
                    ProgressView(value: job.fraction).progressViewStyle(.linear).frame(width: 56)
                    if let fraction = job.fraction { Text(fraction, format: .percent.precision(.fractionLength(0))).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                }
            case .waiting: Label("Waiting", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            case .paused: Label("Paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
            case .adding: Label("Adding", systemImage: "gearshape").font(.caption).foregroundStyle(.secondary)
            case .waitingForGame: Label("Waiting", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            case .failed: Label("Failed", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        } else if model.libraryMod(for: mod) != nil {
            Label("In Library", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Get and what follows it: waiting, progress with Pause and Cancel, paused, adding, In Library, failed with why. A link that needs a browser says so.
struct DownloadControls: View {
    @Environment(AppModel.self) private var model
    let mod: CatalogMod

    private var plan: ModLink.Plan { ModLink.plan(mod.links) }

    private func sizes(_ job: ModDownload) -> String {
        let total = job.total ?? (job.sizeBytes > 0 ? job.sizeBytes : nil)
        guard let total else { return job.received.bytesText }
        return String(localized: "\(job.received.bytesText) of \(total.bytesText)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if let job = model.download(for: mod) {
                switch job.phase {
                case .waiting:
                    Label("Waiting for another download…", systemImage: "clock").foregroundStyle(.secondary)
                    cancel(job)
                case .downloading:
                    ProgressView(value: job.fraction)
                    Text(sizes(job)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        Button("Pause") { model.pauseDownload(job.id) }
                        cancel(job)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                case .paused:
                    Label("Paused at \(sizes(job))", systemImage: "pause.circle").foregroundStyle(.secondary)
                    HStack {
                        Button("Resume") { model.resumeDownload(job.id) }.buttonStyle(.borderedProminent)
                        cancel(job)
                    }
                    .controlSize(.small)
                case .adding:
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("Adding to your library…")
                    }
                case .waitingForGame:
                    Label("Updates after you quit the game", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                    cancel(job)
                case .failed(let failure):
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("The download failed").fontWeight(.semibold)
                            Text(AppModel.text(for: failure)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    HStack {
                        if failure != .noLink { Button("Try Again") { model.resumeDownload(job.id) }.buttonStyle(.borderedProminent) }
                        cancel(job, title: String(localized: "Dismiss"))
                    }
                    .controlSize(.small)
                    browserHint
                }
            } else if model.libraryMod(for: mod) != nil {
                Label("In Library", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                Button("Show in Mods") { model.showInMods(mod) }.buttonStyle(.bordered).controlSize(.small).tint(Palette.accentText)
            } else if !plan.downloads.isEmpty {
                let needsWindows = model.check(for: mod)?.verdict == .needsWindowsCode
                Button { model.get(mod) } label: { Text("Get (\(AppModel.sizeText(kb: mod.sizeKB)))").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .buttonStyleIf(needsWindows)
            } else {
                browserHint
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func cancel(_ job: ModDownload, title: String = String(localized: "Cancel")) -> some View {
        Button(title) { model.cancelDownload(job.id) }.buttonStyle(.bordered).controlSize(.small)
    }

    /// A link that needs the browser: open it, then drop the file on this window.
    @ViewBuilder private var browserHint: some View {
        if let page = plan.browser {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("This mod has to be downloaded in your browser. When the file is done, drop it on this window.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Open Web Page") { model.openWebPage(page.absoluteString) }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }
}

extension View {
    /// Get stays when the mod needs Windows code, as a secondary button.
    @ViewBuilder func buttonStyleIf(_ secondary: Bool) -> some View {
        if secondary { self.buttonStyle(.bordered) } else { self }
    }
}

/// The answer above Get: checking, Windows code found, none found, or couldn't check and why. A symbol and words, never color alone, and never
/// "compatible": we only say what we found.
struct CheckLine: View {
    @Environment(AppModel.self) private var model
    let mod: CatalogMod

    var body: some View {
        if model.isChecking(mod) {
            HStack(spacing: Space.sm) {
                ProgressView().controlSize(.small)
                Text("Checking for Windows code…").foregroundStyle(.secondary)
            }
        } else if let result = model.check(for: mod) {
            VStack(alignment: .leading, spacing: 2) {
                switch result.verdict {
                case .needsWindowsCode:
                    Label("Needs Windows code; FF7 Launcher Plus can’t run it", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    if let first = result.evidence.first { Text(first).font(.caption).foregroundStyle(.secondary) }
                case .noneFound:
                    Label("No Windows code found", systemImage: "magnifyingglass")
                    Group {
                        if result.fromFiles { Text("Looked at the files in your library.") } else { Text("Looked at the mod’s description and list of files. This isn’t a promise that it works.") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                case .couldNotCheck:
                    Label("Couldn’t check before downloading", systemImage: "questionmark.circle")
                    if let why = result.why { Text(AppModel.text(for: why)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}
