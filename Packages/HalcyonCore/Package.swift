// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HalcyonCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LibraryKit", targets: ["LibraryKit"]),
        .library(name: "LibraryKitTesting", targets: ["LibraryKitTesting"]),
        .library(name: "AnalysisKit", targets: ["AnalysisKit"]),
        .library(name: "HalcyonStore", targets: ["HalcyonStore"]),
        .library(name: "Recommender", targets: ["Recommender"]),
        .library(name: "VideoKit", targets: ["VideoKit"]),
        .library(name: "CleanUpFeature", targets: ["CleanUpFeature"]),
        .library(name: "VideoCleanUpFeature", targets: ["VideoCleanUpFeature"]),
        .library(name: "PreferenceKit", targets: ["PreferenceKit"]),
        .library(name: "TrainFeature", targets: ["TrainFeature"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        .target(name: "LibraryKit"),
        .target(name: "LibraryKitTesting", dependencies: ["LibraryKit"]),
        .target(name: "AnalysisKit", dependencies: ["LibraryKit"]),
        .target(name: "HalcyonStore", dependencies: [
            "AnalysisKit",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
        .target(name: "Recommender", dependencies: ["AnalysisKit", "LibraryKit"]),
        .target(name: "VideoKit", dependencies: ["AnalysisKit", "LibraryKit", "HalcyonStore", "Recommender"]),
        .target(name: "PreferenceKit", dependencies: ["AnalysisKit", "LibraryKit", "HalcyonStore"]),
        .target(name: "CleanUpFeature", dependencies: [
            "LibraryKit", "AnalysisKit", "HalcyonStore", "Recommender", "PreferenceKit",
        ]),
        .target(name: "VideoCleanUpFeature", dependencies: [
            "VideoKit", "CleanUpFeature", "HalcyonStore", "LibraryKit", "Recommender", "PreferenceKit", "AnalysisKit",
        ]),
        .target(name: "TrainFeature", dependencies: [
            "CleanUpFeature", "PreferenceKit", "HalcyonStore", "LibraryKit", "AnalysisKit",
        ]),
        .testTarget(name: "LibraryKitTests", dependencies: ["LibraryKit", "LibraryKitTesting", "TestSupport"]),
        .testTarget(name: "HalcyonStoreTests", dependencies: [
            "HalcyonStore", "AnalysisKit", "VideoKit",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
        .testTarget(name: "VideoKitTests", dependencies: [
            "VideoKit", "AnalysisKit", "LibraryKit", "HalcyonStore", "Recommender",
            "TestSupport", "LibraryKitTesting",
        ]),
        .target(name: "TestSupport", path: "Sources/TestSupport"),
        .testTarget(name: "AnalysisKitTests", dependencies: ["AnalysisKit", "TestSupport"]),
        .testTarget(name: "CleanUpFeatureTests", dependencies: [
            "CleanUpFeature", "LibraryKitTesting", "TestSupport",
            "LibraryKit", "AnalysisKit", "HalcyonStore", "Recommender", "PreferenceKit",
        ]),
        .testTarget(name: "VideoCleanUpFeatureTests", dependencies: [
            "VideoCleanUpFeature", "CleanUpFeature", "VideoKit", "LibraryKitTesting", "TestSupport",
            "LibraryKit", "AnalysisKit", "HalcyonStore", "Recommender", "PreferenceKit",
        ]),
        .testTarget(name: "PreferenceKitTests", dependencies: [
            "PreferenceKit", "AnalysisKit", "LibraryKit", "HalcyonStore",
        ]),
        .testTarget(name: "TrainFeatureTests", dependencies: [
            "TrainFeature", "CleanUpFeature", "PreferenceKit", "HalcyonStore", "LibraryKit", "AnalysisKit",
            "LibraryKitTesting", "TestSupport",
        ]),
        .testTarget(name: "RecommenderTests", dependencies: ["Recommender", "AnalysisKit", "LibraryKit"]),
    ]
)
