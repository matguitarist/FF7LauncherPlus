import AppKit
import AppTestKit
import FF7LauncherPlusKit
import Foundation
import LogKit

extension SelfTest {
    static func runIfRequested(model: AppModel) {
        run {
            // The store and the /tmp guard
            check("Store.isOverridden is true", Store.isOverridden)
            check("the store and its folder are in /tmp",
                  Store.url.path.hasPrefix("/tmp/") && Store.folder.path.hasPrefix("/tmp/")
                      && FileManager.default.fileExists(atPath: Store.folder.path),
                  Store.folder.path)

            let refusedNoStore: Bool = {
                do {
                    _ = try TestRun.storeURL(env: [:], arguments: ["--selftest"])
                    return false
                } catch TestRun.Refusal.noTestStore {
                    return true
                } catch {
                    return false
                }
            }()
            check("TestRun refuses --selftest without APP_STORE", refusedNoStore)

            let refusedOutsideTmp: Bool = {
                do {
                    _ = try TestRun.storeURL(env: ["APP_STORE": "/Users/nobody/bad.store"], arguments: [])
                    return false
                } catch TestRun.Refusal.outsideTemporaryFolder("/Users/nobody/bad.store") {
                    return true
                } catch {
                    return false
                }
            }()
            check("TestRun refuses APP_STORE outside /tmp", refusedOutsideTmp)

            // The log
            let marker = "Self-test log marker \(UUID().uuidString)"
            model.log.post(.info, marker, source: "SelfTest")
            try? await Task.sleep(for: .milliseconds(200))
            check("the log receives a written line",
                  model.log.entries.contains { $0.source == "SelfTest" && $0.message == marker })

            // The sidebar
            check("the sidebar lists Play, Mods, Browse, Profiles and Log",
                  SidebarItem.allCases.map(\.rawValue) == ["play", "mods", "browse", "profiles", "log"])
        }
    }
}
