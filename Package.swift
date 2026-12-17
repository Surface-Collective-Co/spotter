// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Spotter",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpotterCore", targets: ["SpotterCore"]),
        .executable(name: "spotter-sim", targets: ["spotter-sim"]),
    ],
    targets: [
        .target(
            name: "DeckLinkBridge",
            path: "Sources/DeckLinkBridge",
            exclude: ["sdk/README.md"],
            cxxSettings: [.headerSearchPath("sdk")],
            linkerSettings: [.linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "SpotterCore",
            dependencies: ["DeckLinkBridge"],
            path: "Sources/SpotterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "spotter-sim",
            dependencies: ["SpotterCore"],
            path: "Sources/spotter-sim",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SpotterCoreTests",
            dependencies: ["SpotterCore"],
            path: "Tests/SpotterCoreTests",
            exclude: ["AtemRecordings"],  // read straight from the source folder
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
