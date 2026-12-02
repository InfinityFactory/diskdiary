// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Diskdiary",
    platforms: [.macOS("26.0")],
    targets: [
        // UI-independent logic: CLI runner, JSON models, INI editing, progress parsing.
        .target(name: "DiskdiaryCore", swiftSettings: v5),
        // The backup engine: everything the `diskdiary` command does.
        .target(name: "DiskdiaryEngine", dependencies: ["DiskdiaryCore"], swiftSettings: v5),
        // The `diskdiary` command (bundled as Contents/Resources/diskdiary). Not
        // named "diskdiary": it would clash with "Diskdiary" on a case-insensitive disk.
        .executableTarget(name: "diskdiary-cli", dependencies: ["DiskdiaryEngine"], swiftSettings: v5),
        // The menu-bar app. It runs the engine itself for `DiskDiary --cli`
        // (the launchd agents), so its Full Disk Access never goes to another file.
        .executableTarget(name: "Diskdiary", dependencies: ["DiskdiaryCore", "DiskdiaryEngine"], swiftSettings: v5),
        // Self-checks for DiskdiaryCore and DiskdiaryEngine (no XCTest needed; run by build-app.sh).
        .executableTarget(name: "core-checks", dependencies: ["DiskdiaryCore", "DiskdiaryEngine"], swiftSettings: v5),
    ]
)
