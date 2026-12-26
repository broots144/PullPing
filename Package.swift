// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "PullPing",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PullPingCore",
            targets: ["PullPingCore"]
        ),
        .executable(
            name: "PullPing",
            targets: ["PullPing"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
        .package(url: "https://github.com/roypadina/PadinaDesignSystem", exact: "0.1.6")
    ],
    targets: [
        .target(
            name: "PullPingCore"
        ),
        .executableTarget(
            name: "PullPing",
            dependencies: ["PullPingCore", "PadinaDesignSystem", .product(name: "Sparkle", package: "Sparkle")],
            // Sparkle.framework is embedded in Contents/Frameworks (Scripts/package_app.sh). dyld resolves
            // @executable_path through the cask's `pullping` symlink, so the CLI finds it too.
            // Marked as built with the macOS 27 SDK (SwiftPM writes the oldest supported macOS there): macOS draws switches, buttons and
            // menus as the mark says. 14.0 stays the oldest macOS it runs on.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "27.0"])]
        ),
        .testTarget(
            name: "PullPingCoreTests",
            dependencies: ["PullPingCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "PullPingScreenshotTests",
            dependencies: ["PullPing", "PullPingCore", "PadinaDesignSystem"]
        )
    ]
)
