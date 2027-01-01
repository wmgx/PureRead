// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PureRead",
    platforms: [
        .iOS(.v15),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PureReadFoundation", targets: ["PureReadFoundation"]),
        .library(name: "PureReadStorage", targets: ["PureReadStorage"]),
        .library(name: "PureReadNetwork", targets: ["PureReadNetwork"]),
        .library(name: "PureReadSearch", targets: ["PureReadSearch"]),
        .library(name: "PureReadModels", targets: ["PureReadModels"]),
        .library(name: "PureReadLibrary", targets: ["PureReadLibrary"]),
        .library(name: "PureReadRuleEngine", targets: ["PureReadRuleEngine"]),
        .library(name: "PureReadLocalBook", targets: ["PureReadLocalBook"]),
        .library(name: "PureReadTTS", targets: ["PureReadTTS"]),
        .library(name: "PureReadAI", targets: ["PureReadAI"]),
        .library(name: "PureReadSync", targets: ["PureReadSync"])
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.13.5"),
        .package(url: "https://github.com/tid-kijyun/Kanna.git", exact: "6.1.0")
    ],
    targets: [
        .target(
            name: "PureReadFoundation",
            dependencies: []
        ),
        .target(
            name: "PureReadStorage",
            dependencies: ["PureReadFoundation"],
            linkerSettings: [
                .linkedFramework("CryptoKit"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "PureReadNetwork",
            dependencies: ["PureReadFoundation"]
        ),
        .target(
            name: "PureReadSearch",
            dependencies: ["PureReadFoundation"]
        ),
        .target(
            name: "PureReadModels",
            dependencies: ["PureReadFoundation", "PureReadSearch"]
        ),
        .target(
            name: "PureReadLibrary",
            dependencies: ["PureReadFoundation", "PureReadStorage", "PureReadModels"]
        ),
        .target(
            name: "PureReadRuleEngine",
            dependencies: [
                "PureReadFoundation",
                "PureReadNetwork",
                "PureReadSearch",
                "PureReadModels",
                "PureReadLocalBook",
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Kanna", package: "Kanna")
            ],
            linkerSettings: [
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("CryptoKit")
            ]
        ),
        .target(
            name: "PureReadLocalBook",
            dependencies: [
                "PureReadFoundation",
                "PureReadModels",
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "PureReadLocalBookTests",
            dependencies: [
                "PureReadFoundation",
                "PureReadModels",
                "PureReadLocalBook"
            ]
        ),
        .target(
            name: "PureReadTTS",
            dependencies: [
                "PureReadFoundation",
                "PureReadModels",
                "PureReadStorage"
            ]
        ),
        .testTarget(
            name: "PureReadTTSTests",
            dependencies: [
                "PureReadFoundation",
                "PureReadModels",
                "PureReadStorage",
                "PureReadTTS"
            ]
        ),
        .target(
            name: "PureReadAI",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage"
            ]
        ),
        .testTarget(
            name: "PureReadAITests",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage",
                "PureReadLibrary",
                "PureReadLocalBook",
                "PureReadAI",
                "PureReadSync"
            ]
        ),
        .target(
            name: "PureReadSync",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage",
                "PureReadModels",
                "PureReadNetwork",
                "PureReadLibrary",
                "PureReadLocalBook",
                "PureReadAI"
            ],
            linkerSettings: [
                .linkedFramework("CryptoKit")
            ]
        ),
        .testTarget(
            name: "PureReadSyncTests",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage",
                "PureReadModels",
                "PureReadLibrary",
                "PureReadLocalBook",
                "PureReadAI",
                "PureReadNetwork",
                "PureReadRuleEngine",
                "PureReadSync"
            ]
        ),
        .testTarget(
            name: "PureReadFoundationTests",
            dependencies: ["PureReadFoundation", "PureReadStorage"]
        ),
        .testTarget(
            name: "PureReadStorageTests",
            dependencies: ["PureReadFoundation", "PureReadStorage"]
        ),
        .testTarget(
            name: "PureReadNetworkTests",
            dependencies: ["PureReadFoundation", "PureReadStorage", "PureReadNetwork"]
        ),
        .testTarget(
            name: "PureReadSearchTests",
            dependencies: ["PureReadFoundation", "PureReadStorage", "PureReadSearch"]
        ),
        .testTarget(
            name: "PureReadLibraryTests",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage",
                "PureReadModels",
                "PureReadLibrary"
            ]
        ),
        .testTarget(
            name: "PureReadRuleEngineTests",
            dependencies: [
                "PureReadFoundation",
                "PureReadStorage",
                "PureReadNetwork",
                "PureReadSearch",
                "PureReadModels",
                "PureReadLibrary",
                "PureReadRuleEngine"
            ]
        )
    ]
)
