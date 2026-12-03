// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "VideoCutEditor",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "VideoCutEditor",
            targets: ["VideoCutEditor"]
        ),
    ],
    targets: [
        .target(
            name: "VideoCutEditor",
            // Localizable.strings is bundled with the library, not the host app.
            resources: [.process("Resources")],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ]
        ),
        .testTarget(
            name: "VideoCutEditorTests",
            dependencies: ["VideoCutEditor"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ]
        ),
    ]
)
