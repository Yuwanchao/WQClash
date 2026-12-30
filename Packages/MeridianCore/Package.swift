// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MeridianCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MeridianCore", targets: ["MeridianCore"])],
    dependencies: [.package(path: "../Yams")],
    targets: [
        .target(
            name: "MeridianCore",
            dependencies: ["Yams"],
            swiftSettings: [.unsafeFlags(["-warnings-as-errors"])]
        ),
        .testTarget(
            name: "MeridianCoreTests",
            dependencies: ["MeridianCore"],
            swiftSettings: [.unsafeFlags(["-warnings-as-errors"])]
        )
    ],
    swiftLanguageModes: [.v6]
)
