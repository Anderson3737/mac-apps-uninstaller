// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacAppsUninstaller",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MacAppsUninstaller",
            path: "Sources/MacAppsUninstaller",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MacAppsUninstallerTests",
            dependencies: ["MacAppsUninstaller"],
            path: "Tests/MacAppsUninstallerTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
