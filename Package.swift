// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FF7LauncherPlus",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Profile names and files, save backups, upstream updates, shared by my game launchers.
        .package(url: "https://github.com/matguitarist/LauncherKit", from: "0.10.0"),
        // The theme, grid, menus, Sparkle updates, language picker and window behavior, shared by my Mac apps. Brings Sparkle.
        .package(url: "https://github.com/matguitarist/AppShellKit", from: "0.5.0"),
        // The Log page's viewer, shared by my Mac apps.
        .package(url: "https://github.com/matguitarist/LogKit", from: "0.8.0"),
        // Runs git, cmake, ninja, the build, and the game with output read safely.
        .package(url: "https://github.com/matguitarist/ProcessKit", from: "0.5.0"),
        // Save backups, problem report zips, and mods unpacked from archives.
        .package(url: "https://github.com/matguitarist/ArchiveKit", from: "0.4.1"),
        // Build tools and mods downloaded and verified against SHA-256.
        .package(url: "https://github.com/matguitarist/DownloadKit", from: "0.5.0"),
        // Moving the data folder to another disk without losing a file.
        .package(url: "https://github.com/matguitarist/FileKit", from: "0.5.0"),
        // The self-test's lines and exit code, the snapshots and the /tmp guard.
        .package(url: "https://github.com/matguitarist/AppTestKit", from: "0.4.1"),
        // Finds Steam and its libraries, so the app can find your copy of FF7.
        .package(url: "https://github.com/matguitarist/SteamKit", from: "0.4.0"),
        // Mod previews stored as compact HEIC and decoded off the main thread.
        .package(url: "https://github.com/matguitarist/PictureKit", from: "0.5.2"),
    ],
    targets: [
        // 7th Heaven mods: .iro archives, mod.xml, load order and conditions. No SwiftUI and no dependency on the rest, so it can become a kit.
        .target(name: "FF7Mods"),
        // Rules and data logic with no SwiftUI, so tests run without the app.
        .target(
            name: "FF7LauncherPlusKit",
            dependencies: [
                "FF7Mods",
                .product(name: "FileKit", package: "FileKit"),
                .product(name: "LauncherKit", package: "LauncherKit"),
                .product(name: "LogKit", package: "LogKit"),
                .product(name: "ProcessKit", package: "ProcessKit"),
                .product(name: "ArchiveKit", package: "ArchiveKit"),
                .product(name: "DownloadKit", package: "DownloadKit"),
                .product(name: "SteamKit", package: "SteamKit"),
                .product(name: "PictureKit", package: "PictureKit"),
            ]
        ),
        .executableTarget(
            name: "FF7LauncherPlus",
            dependencies: [
                "FF7LauncherPlusKit",
                "FF7Mods",
                .product(name: "AppShellDesign", package: "AppShellKit"),
                .product(name: "AppShellUpdates", package: "AppShellKit"),
                .product(name: "LauncherKitUI", package: "LauncherKit"),
                .product(name: "LogKitUI", package: "LogKit"),
                .product(name: "ProcessKit", package: "ProcessKit"),
                .product(name: "ArchiveKit", package: "ArchiveKit"),
                .product(name: "DownloadKit", package: "DownloadKit"),
                .product(name: "FileKit", package: "FileKit"),
                .product(name: "AppTestKit", package: "AppTestKit"),
                .product(name: "PictureKitUI", package: "PictureKit"),
            ],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: [.defaultIsolation(MainActor.self)],
            // Sparkle.framework sits in Contents/Frameworks (build.sh copies it).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "FF7ModsTests", dependencies: ["FF7Mods"]),
        .testTarget(
            name: "FF7LauncherPlusKitTests",
            dependencies: [
                "FF7LauncherPlusKit",
                "FF7Mods",
                .product(name: "ArchiveKit", package: "ArchiveKit"),
                .product(name: "ProcessKit", package: "ProcessKit"),
                .product(name: "DownloadKit", package: "DownloadKit"),
                .product(name: "SteamKit", package: "SteamKit"),
                .product(name: "PictureKit", package: "PictureKit"),
            ]
        ),
    ]
)
