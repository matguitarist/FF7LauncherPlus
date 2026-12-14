import SwiftUI

/// The data folder isn't there (a drive that isn't connected): the app says so and waits. It never starts over with an
/// empty folder by itself (S-024).
struct DriveMissingPage: View {
    @Environment(AppModel.self) private var model
    let path: String
    let drive: String?

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: Space.lg) {
                PageHeader(symbol: "externaldrive.badge.xmark", title: String(localized: "Your data isn’t here"),
                           summary: String(localized: "FF7 Launcher Plus keeps your profiles, mods and game in a folder it can’t find right now.")) {}
                    .gridProbe("missing-header", area: "missing-page", edge: "leading")
                Divider()
                    .gridProbe("missing-divider", area: "missing-page", edge: "leading")
                VStack(alignment: .leading, spacing: Space.md) {
                    Label {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(drive.map { name in String(localized: "Connect “\(name)”, then click Try Again.") }
                                 ?? String(localized: "Put the folder back where it was, then click Try Again."))
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            if model.stillMissing {
                                Text("Still not found.").font(.callout).foregroundStyle(.orange)
                            }
                        }
                    } icon: {
                        Image(systemName: "externaldrive.badge.xmark").font(.title2).foregroundStyle(.orange)
                    }
                    HStack(spacing: Space.md) {
                        Button("Try Again") { Task { await model.tryAgain() } }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                        Button("Use a New Folder…") { model.showNewFolder = true }
                            .tint(Palette.accentText)
                            .controlSize(.large)
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardBackground(Radius.banner, highlighted: true)
                .gridProbe("missing-card", area: "missing-page", edge: "leading")
                .accessibilityElement(children: .contain)
            }
            .padding(Space.xl)
            .frame(width: 600)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(.separator, lineWidth: 1))
            .gridArea("missing-page")
            .padding(Space.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(SidebarItem.play.title)
        .confirmationDialog("Start over in a new folder?", isPresented: $model.showNewFolder, titleVisibility: .visible) {
            Button("Use a New Folder", role: .destructive) { Task { await model.useNewFolder() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("FF7 Launcher Plus starts with no profiles, mods or built game, in a new folder on this Mac. Nothing is deleted from the other folder, but it isn’t used any more.")
        }
    }
}
