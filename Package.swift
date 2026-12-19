// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Psst",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "PsstCore", targets: ["PsstCore"]),
        .executable(name: "Psst", targets: ["Psst"]),
        .executable(name: "PsstTestRunner", targets: ["PsstTestRunner"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ],
    targets: [
        .target(
            name: "PsstCore",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/PsstCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "Psst",
            dependencies: ["PsstCore"],
            path: "Sources/Psst",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "PsstTestRunner",
            dependencies: ["PsstCore"],
            path: "Sources/PsstTestRunner",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
