import AppKit
import FF7LauncherPlusKit
import LauncherKitUI
import SwiftUI

/// Profiles (S-006): every profile with its language, mods on, last played and play time, in the shared table. Click
/// chooses the profile Play uses; double-click goes to Play; Return renames.
struct ProfilesPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ProfilesTable(model.profiles.map(ProfileRow.init), current: model.currentProfile?.id, message: $model.profileMessage,
                      versionTitle: String(localized: "Mods On"),
                      extra: .init(String(localized: "Language")) { $0.profile.gameLanguage.displayName },
                      emptySymbol: SidebarItem.profiles.symbol,
                      emptyMessage: String(localized: "A profile is a set of mods and settings with its own saves. Make one with New Profile."),
                      select: { model.select($0.uuid) },
                      play: { row in
                          model.select(row.uuid)
                          // The table also calls this for Return: that renames, as Finder does.
                          if NSApp.currentEvent?.type == .keyDown { model.renameCurrent() } else { model.sidebar = .play }
                      }) { row in
            ProfileActions(profile: row.profile)
        }
        .onKeyPress(.return) {
            model.renameCurrent()
            return .handled
        }
        .toolbar {
            ToolbarItem {
                Button { model.beginNewProfile() } label: { Label("New Profile", systemImage: "plus") }
                    .help("New Profile (⌘N)")
            }
            ToolbarItem {
                Button { model.beginImportCurrent() } label: { Label("Import Saves…", systemImage: "square.and.arrow.down") }
                    .help("Import Saves…")
                    .disabled(model.currentProfile == nil)
            }
            ToolbarItem {
                Button { if let profile = model.currentProfile { model.showBackups(profile) } } label: {
                    Label("Save Backups…", systemImage: "archivebox")
                }
                .help("Save Backups…")
                .disabled(model.currentProfile == nil)
            }
        }
        .gridArea("profiles-page")
        .task { model.ensureProfile() }
    }
}

/// The context menu of a profile. The Profile menu in the menu bar has the same actions with their shortcuts.
struct ProfileActions: View {
    @Environment(AppModel.self) private var model
    let profile: Profile

    var body: some View {
        Button("Rename…") { model.select(profile.id); model.renameCurrent() }
        Button("Duplicate") { model.select(profile.id); model.duplicateCurrent() }
        Button("Show in Finder") { model.reveal(profile) }
        Divider()
        Button("Import Saves…") { model.select(profile.id); model.beginImport(profile) }
        Button("Save Backups…") { model.showBackups(profile) }
        Divider()
        Button("Delete…", role: .destructive) { model.select(profile.id); model.deleteCurrent() }
    }
}

/// The Profile menu: New Profile (⌘N), Duplicate (⌘D) and Delete (⌘⌫) work on the profile Play uses.
struct ProfileCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Profile") {
            Button("New Profile…") { model.beginNewProfile() }
                .keyboardShortcut("n", modifiers: .command)
            Divider()
            Button("Rename…") { model.sidebar = .profiles; model.renameCurrent() }
                .disabled(model.currentProfile == nil)
            Button("Duplicate") { model.sidebar = .profiles; model.duplicateCurrent() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(model.currentProfile == nil || model.sidebar != .profiles)
            Button("Show in Finder") { if let profile = model.currentProfile { model.reveal(profile) } }
                .disabled(model.currentProfile == nil)
            Divider()
            Button("Import Saves…") { model.beginImportCurrent() }
                .disabled(model.currentProfile == nil)
            Button("Save Backups…") { if let profile = model.currentProfile { model.showBackups(profile) } }
                .disabled(model.currentProfile == nil)
            Divider()
            Button("Delete…") { model.deleteCurrent() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.currentProfile == nil || model.sidebar != .profiles)
        }
    }
}

/// New Profile, Rename and Delete ask here, so the menu bar and the Profiles page share them; the Save Backups sheet too.
struct ProfileDialogs: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .profileDialogs(rename: $model.renameTarget, delete: .constant(Optional<ProfileRow>.none),
                            onRename: { model.rename($0, to: $1) }, onDelete: { _, _ in })
            .alert("New Profile", isPresented: $model.showNewProfile) {
                TextField("Name", text: $model.newProfileName)
                Button("Create") { model.createProfile(named: model.newProfileName) }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It starts with its own saves and the game’s default settings.")
            }
            .confirmationDialog(model.deleteTarget.map { String(localized: "Delete “\($0.name)”?") } ?? "",
                                isPresented: Binding(get: { model.deleteTarget != nil }, set: { if !$0 { model.deleteTarget = nil } }),
                                titleVisibility: .visible, presenting: model.deleteTarget) { profile in
                Button("Move to Trash", role: .destructive) { Task { await model.delete(profile) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The profile’s folder, with its saves, savestates and backups, goes to the Trash. You can put it back from there.")
            }
            .sheet(isPresented: Binding(get: { model.importFor != nil }, set: { if !$0 { model.closeImport() } })) {
                if let profile = model.profiles.first(where: { $0.id == model.importFor }) {
                    ImportSavesSheet(profile: profile)
                }
            }
            .sheet(isPresented: Binding(get: { model.backupsFor != nil }, set: { if !$0 { model.backupsFor = nil } }),
                   onDismiss: { model.backupMessage = nil; model.backupError = nil }) {
                if let profile = model.profiles.first(where: { $0.id == model.backupsFor }) {
                    SavesSheet(profile: profile)
                }
            }
    }
}

/// The save backups of one profile, in LauncherKitUI's sheet: back up now, restore one (asks first), restore from a zip.
struct SavesSheet: View {
    @Environment(AppModel.self) private var model
    let profile: Profile

    var body: some View {
        SaveBackupsSheet(profileName: profile.name,
                         folder: ProfileSaves.backups(home: EngineLaunch.home(for: profile, in: Store.folder)),
                         layout: ProfileSaves.archiveLayout,
                         isPlaying: model.isRunning(profile), isBusy: model.isBackingUp,
                         message: model.backupMessage, error: model.backupError,
                         emptyMessage: String(localized: "A backup of the saves and savestates is made before you play, when they changed. The newest 20 are kept."),
                         backUp: { await model.backUpNow(profile) },
                         restore: { await model.restoreSaves(profile, from: $0) })
    }
}
