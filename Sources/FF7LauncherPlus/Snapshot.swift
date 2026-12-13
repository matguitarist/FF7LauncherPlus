import AppKit
import AppTestKit
import FF7LauncherPlusKit
import SwiftUI

enum Snapshot {
    static func runIfRequested(model: AppModel, openSettings: OpenSettingsAction) {
        guard let run = SnapshotRun.requested(layoutData: { GridProbes.shared.layoutData(window: $0) }) else { return }
        Task {
            await run.start()
            await run.shootPages(SidebarItem.allCases.map(\.rawValue)) {
                model.sidebar = SidebarItem(rawValue: $0)!
            }
            // S-002: the Play page's states, on the fake home in /tmp
            let name = "FINAL FANTASY VII Steam Edition"
            await run.shoot("play-found", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
            })
            await run.shoot("play-looking", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                model.copies = []
                model.isLooking = true
                model.showsLooking = true
            }, hide: {
                model.isLooking = false
                model.showsLooking = false
            })
            await run.shoot("play-none", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                model.copies = []
            })
            await run.shoot("play-wrong-version", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
                await model.choose(FixtureHome.chosen.appending(path: "old", directoryHint: .isDirectory))
            })
            await run.shoot("play-missing-data", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.findCopies()
                await model.choose(FixtureHome.chosen.appending(path: "gap", directoryHint: .isDirectory))
            })
            await run.shoot("play-chosen", in: "states", settle: .seconds(0.8), show: {
                model.sidebar = .play
                model.forgetCopy()
                await model.choose(FixtureHome.chosen.appending(path: "valid/" + name, directoryHint: .isDirectory))
            })
            model.forgetCopy()
            await model.findCopies()

            if run.wants("settings") {
                await run.shootSettings(
                    tabs: SettingsTab.allCases.map(\.rawValue),
                    open: { openSettings() },
                    select: { model.settingsTab = SettingsTab(rawValue: $0)! }
                )
            }
            run.finish()
        }
    }
}
