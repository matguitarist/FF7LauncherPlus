import FF7LauncherPlusKit
import SwiftUI

/// Settings > General > Storage: what takes space, Show in Finder, Move… and Clear (S-024).
struct StorageSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Storage") {
            if model.dataMissing != nil {
                Label("Your data isn’t connected. The Play page says what to do.", systemImage: "externaldrive.badge.xmark")
                    .foregroundStyle(.secondary)
            } else {
                row("Game", model.storage?.game)
                row("Mods", model.storage?.mods)
                row("Profiles and saves", model.storage?.profiles)
                LabeledContent("Downloads and build files") {
                    HStack(spacing: Space.sm) {
                        sizeText(model.storage?.downloads)
                        Button("Clear…") { model.showClear = true }
                            .tint(Palette.accentText)
                            .disabled(model.storageBusy != nil || model.storage == nil)
                            .help("Deletes finished downloads, the catalog’s saved copy and the build folder.")
                    }
                }
                LabeledContent("Total") {
                    sizeText(model.storage?.total).fontWeight(.semibold)
                }
                LabeledContent("Data folder") {
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        Text(model.dataPath)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                        HStack(spacing: Space.sm) {
                            Button("Show in Finder") { model.showDataInFinder() }.tint(Palette.accentText)
                            Button("Move…") { model.chooseDataFolder() }
                                .tint(Palette.accentText)
                                .disabled(model.storageBusy != nil || model.moveState == .checking)
                        }
                    }
                }
                if let busy = model.storageBusy, !model.isMoving {
                    Text(busy.text).font(.callout).foregroundStyle(.secondary)
                }
                MoveMessage()
                if let note = model.clearNote {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .task { await model.loadStorage() }
        .confirmationDialog(
            model.pendingMove.map { Text("Move \($0.plan.needed.bytesText) to “\($0.folderName)”?") } ?? Text(verbatim: ""),
            isPresented: Binding(get: { model.pendingMove != nil }, set: { if !$0 { model.cancelPendingMove() } }),
            titleVisibility: .visible, presenting: model.pendingMove
        ) { _ in
            Button("Move Data") { model.startMove() }
            Button("Cancel", role: .cancel) { model.cancelPendingMove() }
        } message: { pending in
            Text("The data goes in a folder named FF7LauncherPlus in “\(pending.folderName)”. Your copy of FF7 isn’t moved. The old folder is deleted only after everything is copied and checked.")
        }
        .confirmationDialog("Clear downloads and build files?", isPresented: $model.showClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { await model.clearStorage() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Finished downloads, the catalog’s saved copy and the build folder are deleted. Paused downloads, mods, profiles, saves and the game aren’t touched.")
        }
    }

    private func row(_ title: LocalizedStringKey, _ bytes: Int64?) -> some View {
        LabeledContent(title) { sizeText(bytes) }
    }

    @ViewBuilder
    private func sizeText(_ bytes: Int64?) -> some View {
        if let bytes {
            Text(bytes.bytesText).monospacedDigit()
        } else if model.storageCounting {
            HStack(spacing: Space.xs) {
                ProgressView().controlSize(.small)
                Text("Counting…").foregroundStyle(.secondary)
            }
        } else {
            Text("–").foregroundStyle(.secondary)
        }
    }
}

/// The state of a move: progress with Cancel, or what happened, and that nothing was lost.
private struct MoveMessage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.moveState {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: Space.sm) {
                ProgressView().controlSize(.small)
                Text("Checking the folder…").foregroundStyle(.secondary)
            }
        case .moving(let done, let total):
            VStack(alignment: .leading, spacing: Space.sm) {
                ProgressView(value: total > 0 ? min(Double(done) / Double(total), 1) : 0)
                    .accessibilityLabel(Text("Moving the data"))
                    .accessibilityValue(Text(total > 0 ? min(Double(done) / Double(total), 1) : 0, format: .percent.precision(.fractionLength(0))))
                HStack {
                    Text("Moving \(done.bytesText) of \(total.bytesText)…").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: Space.sm)
                    Button("Cancel") { model.cancelMove() }.tint(Palette.accentText)
                }
                Text("Your data stays where it is until everything is copied and checked.").font(.callout).foregroundStyle(.secondary)
            }
        case .canceled:
            note("The move was canceled. Nothing was changed.", symbol: "stop.circle.fill", tint: .secondary)
        case .failed(let why):
            VStack(alignment: .leading, spacing: Space.xs) {
                note("The move didn’t finish. Nothing was lost: your data is still where it was.", symbol: "exclamationmark.triangle.fill", tint: .orange)
                Text(why).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .notEnoughRoom(let needed, let available, let folder):
            note("There isn’t enough room on “\(folder)”. The move needs \(needed.bytesText) and \(available.bytesText) is free.", symbol: "internaldrive.fill", tint: .orange)
        case .exists(let folder):
            note("“\(folder)” already has a folder named FF7LauncherPlus. Nothing is written over it. Choose another folder.", symbol: "exclamationmark.triangle.fill", tint: .orange)
        case .unusable(let reason, let folder):
            note(Self.text(reason, folder: folder), symbol: "exclamationmark.triangle.fill", tint: .orange)
        case .moved(let path):
            VStack(alignment: .leading, spacing: Space.xs) {
                note("Done. Your data is now here:", symbol: "checkmark.circle.fill", tint: .green)
                Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func note(_ text: LocalizedStringKey, symbol: String, tint: Color) -> some View {
        Label {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    private static func text(_ reason: DataMove.Unusable, folder: String) -> LocalizedStringKey {
        switch reason {
        case .notAFolder: "“\(folder)” isn’t a folder."
        case .insideData: "“\(folder)” is inside the data folder. Choose a folder outside it."
        case .insideGame: "“\(folder)” is inside your copy of FF7, which is never written to. Choose another folder."
        case .readOnly: "“\(folder)” is read-only. Choose a folder you can write to."
        case .iCloud: "“\(folder)” is in iCloud, which can’t keep the data safely. Choose a folder on this Mac or on a drive."
        case .sameAsNow: "The data is already in “\(folder)”."
        }
    }
}
