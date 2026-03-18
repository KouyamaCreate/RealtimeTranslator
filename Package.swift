// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RealtimeTranslator",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(
            name: "RealtimeTranslatorCore",
            targets: ["RealtimeTranslatorCore"]
        ),
        .executable(
            name: "RealtimeTranslator",
            targets: ["RealtimeTranslator"]
        ),
    ],
    targets: [
        .target(
            name: "RealtimeTranslatorCore"
        ),
        .executableTarget(
            name: "RealtimeTranslator",
            dependencies: ["RealtimeTranslatorCore"],
            resources: [
                .copy("Resources/Backend"),
            ]
        ),
        .testTarget(
            name: "RealtimeTranslatorTests",
            dependencies: ["RealtimeTranslatorCore", "RealtimeTranslator"]
        ),
    ]
)
