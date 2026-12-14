import AppKit
import FF7LauncherPlusKit
import SwiftUI

/// What the Import Saves sheet shows (S-022).
enum SaveImportState: Equatable {
    /// Nothing chosen yet: the drop zone.
    case choosing
    case reading
    /// No save file in what was chosen; the reason when a source couldn't be read.
    case nothingFound(String?)
    case found(SaveImportList)
    case importing
    case done(String, backedUp: Bool)
}

struct SaveImportList: Equatable {
    var plan: SaveImport.Plan
    var truncated: Bool
    var notes: [String]
}

/// Import Saves…: for one profile, a list of the save files found in files, folders and archives, and where each goes.
struct ImportSavesSheet: View {
    @Environment(AppModel.self) private var model
    let profile: Profile
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text("Import Saves into “\(profile.name)”").font(.headline)
            content
            footer
        }
        .padding(Space.lg)
        .frame(width: 720, height: 560)
        .noInitialFocus()
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, model.canReadImport else { return false }
            Task { await model.readImport(urls) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .gridArea("import-saves")
    }

    @ViewBuilder
    private var content: some View {
        switch model.saveImport {
        case .choosing:
            ImportDropZone(title: String(localized: "Drop saves here"), targeted: dropTargeted,
                           detail: String(localized: "Save files, folders or .zip, .7z and .rar archives. The files stay where they are."))
        case .nothingFound(let reason):
            ImportDropZone(title: String(localized: "No FF7 saves here. They are files named save00.ff7 to save09.ff7."), targeted: dropTargeted, detail: reason)
        case .reading:
            VStack(spacing: Space.md) {
                ProgressView().controlSize(.regular)
                Text("Reading…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .found(let list):
            ImportList(list: list, running: model.isRunning(profile))
        case .importing:
            VStack(spacing: Space.md) {
                ProgressView().controlSize(.regular)
                Text("Importing…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .done(let message, let backedUp):
            VStack(spacing: Space.sm) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(Palette.accentText).accessibilityHidden(true)
                Text(message).font(.title3)
                if backedUp {
                    Text("The saves from before are in Save Backups, marked “before import”.").foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: Space.sm) {
            switch model.saveImport {
            case .found(let list):
                Button("Choose Other…") { model.presentImportPanel() }
                    .disabled(model.isBackingUp)
                Spacer(minLength: 0)
                Button("Cancel") { model.closeImport() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { Task { await model.importSaves(profile) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!list.plan.canImport || model.isRunning(profile) || model.isBackingUp)
            case .done:
                Spacer(minLength: 0)
                Button("Done") { model.closeImport() }
                    .keyboardShortcut(.defaultAction)
            case .choosing, .nothingFound:
                Button("Choose…") { model.presentImportPanel() }
                Spacer(minLength: 0)
                Button("Cancel") { model.closeImport() }
                    .keyboardShortcut(.cancelAction)
            case .reading, .importing:
                Spacer(minLength: 0)
                Button("Cancel") { model.closeImport() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.saveImport == .importing)
            }
        }
    }
}

extension AppModel {
    var canReadImport: Bool {
        switch saveImport {
        case .reading, .importing, .done: false
        default: true
        }
    }
}

/// The empty states: a dashed zone to drop on.
struct ImportDropZone: View {
    @Environment(AppModel.self) private var model
    let title: String
    let targeted: Bool
    var detail: String?

    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 32)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3).multilineTextAlignment(.center)
            if let detail {
                Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: Radius.banner, style: .continuous)
                .strokeBorder(targeted ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [8, 4]))
        }
        .accessibilityElement(children: .combine)
    }
}

/// The save files found, one row each, with a line about what could not be read.
struct ImportList: View {
    @Environment(AppModel.self) private var model
    let list: SaveImportList
    let running: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("Found \(AppModel.filesText(list.plan.rows.count)) with \(AppModel.savesText(list.plan.rows.map(\.found.file.saves).reduce(0, +))).")
                .foregroundStyle(.secondary)
            if let error = model.importError {
                banner(error, symbol: "exclamationmark.triangle.fill")
            } else if running {
                banner(String(localized: "Saves can’t be imported while the game is running. Stop the game first."), symbol: "exclamationmark.triangle.fill")
            }
            ForEach(list.notes, id: \.self) { banner($0, symbol: "info.circle") }
            if list.truncated {
                banner(String(localized: "Only the first 100 files are listed."), symbol: "info.circle")
            }
            List(list.plan.rows) { row in
                ImportRow(row: row, plan: list.plan)
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            if list.plan.replacesAnything {
                Label("Your current saves are backed up first, as “before import”.", systemImage: "archivebox")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
    }

    private func banner(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(symbol == "info.circle" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ImportRow: View {
    @Environment(AppModel.self) private var model
    let row: SaveImport.Plan.Row
    let plan: SaveImport.Plan

    var body: some View {
        HStack(alignment: .top, spacing: Space.md) {
            Toggle(title, isOn: Binding(get: { row.include }, set: { model.setImportRow(row.id, on: $0) }))
                .labelsHidden()
                .disabled(!row.isUsable)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text(row.found.origin).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: Space.sm)
            HStack(spacing: Space.sm) {
                Text("Into").foregroundStyle(.secondary)
                Menu {
                    ForEach(SaveImport.numbers, id: \.self) { number in
                        Button {
                            model.chooseImport(row.id, into: number)
                        } label: {
                            if row.include && row.into == number { Label(optionTitle(number), systemImage: "checkmark") } else { Text(optionTitle(number)) }
                        }
                        .disabled(!plan.canChoose(number, for: row.id))
                    }
                } label: {
                    Text(row.into.map(optionTitle) ?? String(localized: "Choose…"))
                }
                .fixedSize()
                .disabled(!row.isUsable)
            }
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityValue(row.include && row.into != nil ? String(localized: "On, into \(optionTitle(row.into ?? 0))") : String(localized: "Off"))
    }

    /// "Game 6" for save05.ff7; another name is shown as it is.
    private var title: String {
        row.found.number.map { String(localized: "Game \($0 + 1)") } ?? row.found.name
    }

    private var detail: String {
        let file = row.found.file
        let count = AppModel.savesText(file.saves)
        if file.saves == 0 { return String(localized: "No saves") }
        guard let latest = file.latest else { return count }
        let time = SaveFile.timeText(latest.playSeconds)
        return latest.place.isEmpty
            ? String(localized: "\(count), the latest at level \(latest.level), \(time)")
            : String(localized: "\(count), the latest at \(latest.place), level \(latest.level), \(time)")
    }

    private var note: String? {
        let file = row.found.file
        if !file.isUsable {
            return file.saves == 0 ? String(localized: "Nothing in this file can be used.") : String(localized: "Nothing in this file can be used: every save is damaged.")
        }
        guard file.damaged > 0 else { return nil }
        return file.damaged == 1
            ? String(localized: "1 of \(file.saves) saves is damaged. The game will say so when you load it.")
            : String(localized: "\(file.damaged) of \(file.saves) saves are damaged. The game will say so when you load them.")
    }

    private func optionTitle(_ number: Int) -> String {
        guard let now = plan.replaces(number) else { return String(localized: "Game \(number + 1)") }
        return now.readable
            ? String(localized: "Game \(number + 1) (replaces \(AppModel.savesText(now.saves)))")
            : String(localized: "Game \(number + 1) (replaces a file)")
    }
}
