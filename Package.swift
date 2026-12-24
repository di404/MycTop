// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MycTop",
    platforms: [.macOS(.v15)],
    targets: [
        .target(
            name: "CSensors",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("IOReport"),
            ]
        ),
        .executableTarget(
            name: "MycTop",
            dependencies: ["CSensors"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
