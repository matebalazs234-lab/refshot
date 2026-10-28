// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Refshot",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Refshot",
            path: "Sources/Refshot",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "RefshotTests",
            dependencies: ["Refshot"],
            path: "Tests/RefshotTests",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
