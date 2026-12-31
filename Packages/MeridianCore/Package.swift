// swift-tools-version:6.0
import PackageDescription

let strictWarnings: [SwiftSetting] = Context.environment["MERIDIAN_STRICT_WARNINGS"] == "1"
    ? [.unsafeFlags(["-warnings-as-errors"])]
    : []

let package = Package(
    name: "MeridianCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MeridianCore", targets: ["MeridianCore"])],
    dependencies: [.package(path: "../Yams")],
    targets: [
        .target(
            name: "MeridianCore",
            dependencies: ["Yams"],
            swiftSettings: strictWarnings
        ),
        .testTarget(
            name: "MeridianCoreTests",
            dependencies: ["MeridianCore"],
            swiftSettings: strictWarnings
        )
    ],
    swiftLanguageModes: [.v6]
)
