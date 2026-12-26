// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ElementShot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ShotCore"),
        .executableTarget(name: "ElementShot", dependencies: ["ShotCore"]),
        .executableTarget(name: "ElementShotChecks", dependencies: ["ShotCore"], path: "Tests/ShotCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
