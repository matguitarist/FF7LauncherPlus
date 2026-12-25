import AppKit
import AppTestKit

extension SelfTest {
    /// Shrinks the main window to its smallest size, measures the sidebar, and puts the size back.
    /// A page taller than the window pushes the sidebar's rows under the toolbar, or blanks it.
    static func sidebarAtSmallestSize() async -> (fits: Bool, detail: String) {
        guard let window = WindowShot.mainWindow(), let content = window.contentView else { return (false, "no window") }
        let frame = window.frame
        window.setContentSize(window.contentMinSize)
        try? await Task.sleep(for: .seconds(1))
        defer { window.setFrame(frame, display: true) }
        func tables(in view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
        }
        // The leftmost list is the sidebar's.
        let list = tables(in: content).filter { $0.numberOfRows > 0 }
            .min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        guard let list else { return (false, "no list in the sidebar") }
        let row = list.convert(list.rect(ofRow: 0), to: nil), area = window.contentLayoutRect
        let isDrawn = list.rowView(atRow: 0, makeIfNecessary: false) != nil && !list.visibleRect.isEmpty
        return (isDrawn && row.maxY <= area.maxY && row.minY >= area.minY,
                "first row \(row.minY) to \(row.maxY) in \(area.minY) to \(area.maxY), drawn \(isDrawn)")
    }
}
