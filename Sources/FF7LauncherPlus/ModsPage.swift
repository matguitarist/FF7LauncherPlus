import AppKit
import FF7LauncherPlusKit
import FF7Mods
import SwiftUI

/// A mod's picture, read from its cached copy off the main thread. Nothing from the game ships in the app: with no picture there is a symbol.
struct ModPicture: View {
    let url: URL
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
        .task(id: url) {
            let path = url
            image = await Task.detached(priority: .utility) { NSImage(contentsOf: path) }.value
        }
    }
}

/// The Mods page (S-010 to S-012): the library as a list for the profile Play uses, with an inspector for the selected mod.
struct ModsPage: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        let rows = model.modRows
        Group {
            if rows.isEmpty {
                EmptyMods()
            } else {
                ModList(rows: rows)
            }
        }
        .inspector(isPresented: .constant(!rows.isEmpty)) {
            ModInspector()
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Radius.banner, style: .continuous)
                    .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .padding(Space.sm)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addMods(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .toolbar {
            if !model.updatesWaiting.isEmpty {
                ToolbarItem {
                    Button { model.updateAll() } label: { Label("Update All", systemImage: "arrow.down.circle") }
                        .help("Download every newer version; each is swapped in when it is complete")
                }
            }
            ToolbarItem {
                Button { model.presentAddPanel() } label: { Label("Add Mod…", systemImage: "plus") }
                    .help("Add Mod… (⌘O)")
            }
        }
        .confirmationDialog(model.removeTarget.map { String(localized: "Remove “\($0.name)”?") } ?? "",
                            isPresented: Binding(get: { model.removeTarget != nil }, set: { if !$0 { model.removeTarget = nil } }),
                            titleVisibility: .visible, presenting: model.removeTarget) { mod in
            Button("Remove Mod", role: .destructive) { Task { await model.remove(mod) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The mod’s copy in the library goes to the Trash, and every profile stops using it. Your original file is not touched.")
        }
        .navigationTitle(SidebarItem.mods.title)
        .gridArea("mods-page")
        .task {
            model.ensureProfile()
            model.loadLibrary()
        }
    }
}

/// "No Mods Yet", or the file being added.
struct EmptyMods: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Space.lg) {
            if let adding = model.modAdding {
                AddingBanner(state: adding)
                    .frame(maxWidth: 420)
            }
            if let message = model.modMessage { ModMessageView(message: message) .frame(maxWidth: 420) }
            ContentUnavailableView {
                Label("No Mods Yet", systemImage: SidebarItem.mods.symbol)
            } description: {
                Text("Mods that change the game are listed here. Add an .iro file, a .7z, .zip or .rar archive, or a folder, or drop it on this window.")
            } actions: {
                Button("Add Mod…") { model.presentAddPanel() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Browse") { model.sidebar = .browse }
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The file being added: its name, the step, and Cancel.
struct AddingBanner: View {
    @Environment(AppModel.self) private var model
    let state: ModAddState

    var body: some View {
        HStack(spacing: Space.md) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Adding “\(state.name)”…").lineLimit(1).truncationMode(.middle)
                Text(stageText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Space.sm)
            Button("Cancel") { model.cancelAdding() }
                .controlSize(.small)
        }
        .padding(Space.md)
        .cardBackground(Radius.banner)
        .accessibilityElement(children: .combine)
    }

    private var stageText: String {
        let step: String
        switch state.stage {
        case .checking: step = String(localized: "Checking…")
        case .unpacking: step = String(localized: "Unpacking…")
        case .copying: step = String(localized: "Copying…")
        case .reading: step = String(localized: "Reading its description…")
        case .finishing: step = String(localized: "Finishing…")
        }
        return state.waiting > 0 ? step + " " + String(localized: "\(state.waiting) more waiting") : step
    }
}

/// What happened to the last file: added, or why not.
struct ModMessageView: View {
    @Environment(AppModel.self) private var model
    let message: ModMessage

    var body: some View {
        HStack(alignment: .top, spacing: Space.md) {
            switch message {
            case .failed(_, let title, let why):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold)
                    Text(why).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            case .note(let text):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(text).fixedSize(horizontal: false, vertical: true)
            case .added(let names, let updated):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(addedText(names, updated)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.sm)
            Button { model.modMessage = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
        }
        .padding(Space.md)
        .cardBackground(Radius.banner)
        .accessibilityElement(children: .combine)
    }

    private func addedText(_ names: [String], _ updated: Bool) -> String {
        if names.count == 1 {
            return updated ? String(localized: "Updated “\(names[0])”. Its place, state and options are kept.") : String(localized: "Added “\(names[0])”.")
        }
        return String(localized: "Added \(names.count) mods.")
    }
}

/// The list: a switch per mod for this profile, in load order, then the mods this profile doesn't use.
struct ModList: View {
    @Environment(AppModel.self) private var model
    let rows: [ModRowData]
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = model
        let problems = model.modProblems
        VStack(spacing: 0) {
            VStack(spacing: Space.sm) {
                // Only here: on the empty page the banner is centered, so its leading edge follows the window's width.
                if let adding = model.modAdding { AddingBanner(state: adding).gridProbe("mods-adding", area: "mods-page", edge: "leading") }
                if let message = model.modMessage { ModMessageView(message: message) }
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, model.modAdding != nil || model.modMessage != nil ? Space.md : 0)
            ModListHeader()
            List(selection: $model.modSelection) {
                ForEach(rows) { row in
                    ModRowView(row: row, problems: problems[row.id] ?? [])
                        .tag(row.id)
                }
                .onMove { model.moveMods(from: $0, to: $1) }
            }
            .onAppear { model.modUndo = undoManager }
            .onChange(of: undoManager) { _, new in model.modUndo = new }
            .onKeyPress(.space) {
                guard let id = model.modSelection, let row = rows.first(where: { $0.id == id }) else { return .ignored }
                model.setMod(id, on: !row.isOn)
                return .handled
            }
        }
    }
}

/// The profile Play uses, with its picker; the rule for the list; Fix Order.
struct ModListHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let profile = model.shownProfile
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.md) {
                if model.profiles.count > 1 {
                    Picker("Profile", selection: Binding(get: { profile.id }, set: { model.select($0) })) {
                        ForEach(model.profiles) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .tint(Palette.accentText)
                } else {
                    Text(profile.name).fontWeight(.semibold).lineLimit(1)
                }
                Spacer(minLength: Space.sm)
                Button("Fix Order") { model.fixOrder() }
                    .controlSize(.small)
                    .tint(Palette.accentText)
                    .fixedSize()
                    .help("Put the mods in an order that meets each one’s rules, moving as few as possible")
            }
            HStack(spacing: Space.md) {
                Text("Higher mods win").foregroundStyle(.secondary)
                if model.isRunning(profile) {
                    Label("Takes effect the next time you play", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.sm)
    }
}

/// "Update" on a row with a newer version; the words of an update in progress otherwise.
struct RowUpdate: View {
    @Environment(AppModel.self) private var model
    let mod: LibraryMod

    var body: some View {
        if let job = model.updateJob(for: mod) {
            switch job.phase {
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .waitingForGame: Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            case .paused: Image(systemName: "pause.circle").foregroundStyle(.secondary)
            case .adding: ProgressView().controlSize(.small)
            default: ProgressView(value: job.fraction).frame(width: 48)
            }
        } else if let update = model.update(for: mod) {
            Button { model.update(update) } label: { Image(systemName: "arrow.down.circle") }
                .help(String(localized: "Update"))
                .fixedSize()
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(Palette.accentText)
                .accessibilityLabel(String(localized: "Update \(mod.name) from \(update.installed) to \(update.available)"))
        }
    }
}

struct ModRowView: View {
    @Environment(AppModel.self) private var model
    let row: ModRowData
    var problems: [ModOrder.Problem] = []

    var body: some View {
        HStack(spacing: Space.md) {
            Toggle(isOn: Binding(get: { row.isOn }, set: { model.setMod(row.id, on: $0) })) { Text(row.mod.name) }
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(row.mod.needsWindowsCode)
            ModPicture(url: row.mod.previewURL, size: CGSize(width: 48, height: 32))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.mod.name).lineLimit(1).foregroundStyle(row.isOn ? .primary : .secondary)
                if row.mod.needsWindowsCode {
                    Label("Needs Windows code", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else if !row.mod.exists {
                    Label("Files are gone", systemImage: "questionmark.folder")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else if let first = problems.first {
                    Label(problems.count > 1 ? AppModel.text(for: first) + " (+\(problems.count - 1))" : AppModel.text(for: first), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(2)
                        .help(problems.map(AppModel.text(for:)).joined(separator: "\n"))
                } else if let job = model.updateJob(for: row.mod) {
                    Text(AppModel.updateWords(job.phase)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if let update = model.update(for: row.mod) {
                    Text("\(update.installed) → \(update.available)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: Space.sm)
            RowUpdate(mod: row.mod)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.isOn ? String(localized: "On") : String(localized: "Off"))
    }

    private var subtitle: String {
        [row.mod.record.version, row.mod.record.author].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The selected mod: its picture, what it is and where it came from. Options come with S-012.
struct ModInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let mod = model.selectedMod {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    ModPicture(url: mod.previewURL, size: CGSize(width: 260, height: 160))
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(mod.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Text([mod.record.version, mod.record.author].filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        if let category = mod.info?.category, !category.isEmpty { Text(category).font(.caption).foregroundStyle(.secondary) }
                    }
                    UpdateSection(mod: mod)
                    if mod.needsWindowsCode {
                        Label("Needs Windows code; FF7 Launcher Plus can’t run it", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !mod.record.hasModXML {
                        Label("This mod has no mod.xml, so its name comes from the file and it has no options. All its files apply.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let description = mod.info?.description, !description.isEmpty {
                        Text(description).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let info = mod.info, info.options.contains(where: { !$0.isHeading }) {
                        Divider()
                        ModOptionsView(mod: mod, info: info)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Added from \(mod.record.originalName.split(separator: "/").first.map(String.init) ?? mod.record.originalName) on \(mod.record.added.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([mod.contentURL]) }
                            Button("Remove Mod…", role: .destructive) { model.removeTarget = mod }
                        }
                        .buttonStyle(.bordered)
                        .tint(Palette.accentText)
                        .controlSize(.small)
                    }
                }
                .padding(Space.lg)
            }
        } else {
            ContentUnavailableView("Select a Mod", systemImage: "sidebar.right", description: Text("Its picture, description and options show here."))
        }
    }
}

/// A mod's picture for an option's choice, read from the mod's own files off the main thread. The choice's name is its label.
struct OptionPicture: View {
    let mod: LibraryMod
    let file: String
    let label: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .accessibilityLabel(label)
            } else {
                Color.clear.aspectRatio(1.6, contentMode: .fit)
            }
        }
        .clipShape(.rect(cornerRadius: Radius.control, style: .continuous))
        .help(label)
        .task(id: file) {
            let place = mod.place, name = file
            image = await Task.detached(priority: .userInitiated) {
                ModPreview.image(named: name, in: ModContent(place), maxPixel: 480).map { NSImage(cgImage: $0, size: .zero) }
            }.value
        }
    }
}

/// A mod's options (S-012): a switch for a Bool, a picker for a List, its own descriptions and pictures, saved at once for the
/// profile Play uses. An option that another turns off is dimmed and says which.
struct ModOptionsView: View {
    @Environment(AppModel.self) private var model
    let mod: LibraryMod
    let info: ModInfo

    var body: some View {
        let values = model.optionValues(mod)
        let profile = model.shownProfile
        VStack(alignment: .leading, spacing: Space.md) {
            HStack {
                Text("Options").font(.headline)
                Spacer()
                Button("Use Defaults") { model.useDefaultOptions(mod) }
                    .controlSize(.small)
                    .tint(Palette.accentText)
                    .disabled(model.storedOptions(mod.id).isEmpty)
            }
            if model.isRunning(profile) {
                Label("Takes effect the next time you play", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(info.options) { option in
                if option.isHeading {
                    Text(option.name.trimmingCharacters(in: CharacterSet(charactersIn: "= ")))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, Space.xs)
                } else {
                    row(option, values: values)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ option: ModInfo.Option, values: [String: Int]) -> some View {
        let current = values[option.key] ?? option.defaultValue
        let blocker = ModOptions.turnedOffBy(option, in: info, values: values)
        let binding = Binding(get: { current }, set: { model.setOption(mod, key: option.key, value: $0) })
        VStack(alignment: .leading, spacing: Space.xs) {
            if option.kind == .bool {
                Toggle(option.name, isOn: Binding(get: { current != 0 }, set: { model.setOption(mod, key: option.key, value: $0 ? 1 : 0) }))
                    .toggleStyle(.switch)
            } else {
                Picker(option.name, selection: binding) {
                    ForEach(option.choices, id: \.value) { Text($0.name).tag($0.value) }
                }
                .tint(Palette.accentText)
            }
            if !option.description.isEmpty {
                Text(option.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let blocker {
                Label("Turned off by “\(blocker.name)”", systemImage: "arrow.turn.down.right")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let choice = option.choices.first { $0.value == current }
            if let file = choice?.previewFile ?? option.previewFile, !file.isEmpty {
                OptionPicture(mod: mod, file: file, label: choice?.name ?? option.name)
                    .frame(maxHeight: 140)
            }
        }
        .opacity(blocker == nil ? 1 : 0.5)
        .help(option.description)
    }
}

/// The Mods menu: Add Mod… (⌘O) and Remove Mod (⌘⌫).
struct ModCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Mods") {
            Button("Add Mod…") { model.presentAddPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Move Up") { model.moveSelectedMod(up: true) }
                .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                .disabled(model.sidebar != .mods || model.selectedMod == nil)
            Button("Move Down") { model.moveSelectedMod(up: false) }
                .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                .disabled(model.sidebar != .mods || model.selectedMod == nil)
            Button("Fix Order") { model.sidebar = .mods; model.fixOrder() }
                .disabled(model.library.isEmpty)
            Divider()
            Button("Remove Mod…") { model.sidebar = .mods; model.askRemove() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.sidebar != .mods || model.selectedMod == nil)
        }
    }
}

/// The selected mod's update: the two versions, the release notes, and Update; the download's own states, and the old version stays until the new one is complete.
struct UpdateSection: View {
    @Environment(AppModel.self) private var model
    let mod: LibraryMod

    var body: some View {
        let update = model.update(for: mod)
        let job = model.updateJob(for: mod)
        if update != nil || job != nil {
            VStack(alignment: .leading, spacing: Space.sm) {
                if let update {
                    Label {
                        Text("Update available: \(update.installed) → \(update.available)").fontWeight(.semibold)
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Palette.accentText)
                    }
                    if !update.catalog.releaseNotes.isEmpty {
                        Text("Release Notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(update.catalog.releaseNotes).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let job {
                    switch job.phase {
                    case .waiting, .downloading:
                        ProgressView(value: job.fraction)
                        Text("Updating… your current version stays until the new one is complete.").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Pause") { model.pauseDownload(job.id) }
                            Button("Cancel") { model.cancelDownload(job.id) }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    case .paused:
                        Label("Paused", systemImage: "pause.circle").foregroundStyle(.secondary)
                        HStack {
                            Button("Resume") { model.resumeDownload(job.id) }.buttonStyle(.borderedProminent)
                            Button("Cancel") { model.cancelDownload(job.id) }.buttonStyle(.bordered)
                        }
                        .controlSize(.small)
                    case .adding:
                        HStack(spacing: Space.sm) { ProgressView().controlSize(.small); Text("Replacing the files…") }
                    case .waitingForGame:
                        Label("Updates after you quit the game", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        Button("Cancel") { model.cancelDownload(job.id) }.buttonStyle(.bordered).controlSize(.small)
                    case .failed(let failure):
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("The update failed").fontWeight(.semibold)
                                Text(AppModel.text(for: failure)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Text("Your current version \(AppModel.installedVersion(mod)) is still there.").foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        HStack {
                            Button("Try Again") { model.resumeDownload(job.id) }.buttonStyle(.borderedProminent)
                            Button("Dismiss") { model.cancelDownload(job.id) }.buttonStyle(.bordered)
                        }
                        .controlSize(.small)
                    }
                } else if let update {
                    Button { model.update(update) } label: { Text("Update").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text("Your options, order and which profiles use it stay as they are.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}
