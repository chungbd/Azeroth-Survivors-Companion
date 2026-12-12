// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AzerothCompanion",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "AzerothCompanion",
            swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]
        ),
        .testTarget(name: "AzerothCompanionTests", dependencies: ["AzerothCompanion"])
    ]
)
