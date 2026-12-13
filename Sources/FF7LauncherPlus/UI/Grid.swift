import SwiftUI
// The layout probes and the grid overlay (gridArea, gridProbe, GridProbes, GridOverlay) come from AppShellKit.
@_exported import AppShellKit

/// The spacing scale. Every padding, spacing, and size sits on a 4 pt grid.
///   APP_GRID=1 FF7LauncherPlus                 draw the grid, margins, and probes over the window
/// Snapshot mode also writes <page>-<mode>-layout.json, which tools/check-layout.swift checks.
enum Space {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let section: CGFloat = 32
    /// Window and page margins.
    static let margin: CGFloat = 20
}

/// Corner radii. Cards on a page use `card`, banners `banner`, small swatches `control`.
enum Radius {
    static let control: CGFloat = 8
    static let banner: CGFloat = 12
    static let card: CGFloat = 16
}

extension View {
    /// The quiet fill behind a card or banner on a page.
    func cardBackground(_ radius: CGFloat = Radius.card, highlighted: Bool = false) -> some View {
        background(.quaternary.opacity(highlighted ? 0.6 : 0.25), in: .rect(cornerRadius: radius, style: .continuous))
    }

    /// Marks an area (a page, a card, a sheet) with the page margin as its inset (AppShellKit checks the rest).
    func gridArea(_ name: String) -> some View {
        gridArea(name, inset: Space.margin)
    }
}
