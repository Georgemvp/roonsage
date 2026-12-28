// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RoonSage",
    defaultLocalization: "nl",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "RoonSageCore", targets: ["RoonSageCore"]),
        .library(name: "RoonSageLocalization", targets: ["RoonSageLocalization"]),
        .library(name: "RoonSageUI", targets: ["RoonSageUI"]),
        .library(name: "AudioAnalysis", targets: ["AudioAnalysis"]),
        .library(name: "CLAPEngine", targets: ["CLAPEngine"]),
        .library(name: "AnalyzerCore", targets: ["AnalyzerCore"]),
        .library(name: "RoonSageWebApp", targets: ["RoonSageWebApp"]),
        .executable(name: "roonsage-mcp", targets: ["RoonSageMCP"]),
        .executable(name: "roonsage-analyzer", targets: ["RoonSageAnalyzer"]),
        .executable(name: "roonsage-server", targets: ["RoonSageServer"]),
        .executable(name: "RoonSageAnalyzerApp", targets: ["RoonSageAnalyzerApp"]),
    ],
    dependencies: [
        .package(path: "../RoonProtocol"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
    ],
    targets: [
        .target(
            name: "RoonSageCore",
            dependencies: [
                "AudioAnalysis",
                .product(name: "RoonProtocol", package: "RoonProtocol"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOWebSocket", package: "swift-nio", condition: .when(platforms: [.linux])),
            ]
        ),
        .target(
            name: "RoonSageLocalization",
            dependencies: ["RoonSageCore"],
            path: "Sources/RoonSageLocalization",
            resources: [.process("Resources")]
        ),
        .target(
            name: "RoonSageUI",
            dependencies: ["RoonSageCore", "RoonSageLocalization"],
            path: "Sources/RoonSageUI"
        ),
        .executableTarget(
            name: "RoonSageMCP",
            dependencies: ["RoonSageCore"],
            path: "Sources/RoonSageMCP"
        ),
        .target(
            name: "COnnxRuntime",
            path: "Sources/COnnxRuntime",
            exclude: ["module.modulemap"],
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("onnxruntime", .when(platforms: [.linux]))
            ]
        ),
        // Light, resource-free half: identity, Camelot, tempo, FFT, LRC, the
        // provider gates. Everything a *client* needs. Depended on by
        // RoonSageCore, so it must never carry a model — see CLAPEngine.
        .target(
            name: "AudioAnalysis",
            path: "Sources/AudioAnalysis"
        ),
        // Heavy half: the CLAP CoreML models (746 MB of .mlpackage) plus the
        // decode/analysis code that runs them.
        //
        // This target exists purely so those 746 MB stay OUT of the client apps.
        // While the models sat in AudioAnalysis, RoonSageCore's dependency on it
        // dragged the whole bundle into RoonSage.app on both macOS and iOS: a
        // measured 793 MB iOS bundle of which 746 MB was a model the client
        // never runs (CLAP inference happens in the analyser). Only the analyser
        // products may depend on this target — adding it to RoonSageCore or
        // RoonSageUI silently re-inflates every client by ~746 MB.
        .target(
            name: "CLAPEngine",
            dependencies: [
                "AudioAnalysis",
                .target(name: "COnnxRuntime", condition: .when(platforms: [.linux])),
            ],
            path: "Sources/CLAPEngine",
            resources: [.copy("Resources")]
        ),
        .target(
            name: "AnalyzerCore",
            dependencies: [
                "AudioAnalysis",
                "CLAPEngine",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.linux])),
            ],
            path: "Sources/AnalyzerCore"
        ),
        .executableTarget(
            name: "RoonSageAnalyzer",
            dependencies: ["AnalyzerCore", "AudioAnalysis", "CLAPEngine"],
            path: "Sources/RoonSageAnalyzer"
        ),
        // Bundled zero-build ES6 Webapp — ONLY linked by RoonSageAnalyzerApp /
        // RoonSageServer so iOS and core libraries never carry web assets.
        .target(
            name: "RoonSageWebApp",
            path: "Sources/RoonSageWebApp",
            resources: [.copy("Resources")]
        ),
        .executableTarget(
            name: "RoonSageServer",
            dependencies: ["AnalyzerCore", "AudioAnalysis", "CLAPEngine", "RoonSageCore", "RoonSageWebApp"],
            path: "Sources/RoonSageServer"
        ),
        .executableTarget(
            name: "RoonSageAnalyzerApp",
            dependencies: ["AnalyzerCore", "AudioAnalysis", "CLAPEngine", "RoonSageCore", "RoonSageLocalization", "RoonSageWebApp"],
            path: "Sources/RoonSageAnalyzerApp",
            exclude: ["Info.plist"]
        ),
        .testTarget(
            name: "RoonSageCoreTests",
            dependencies: ["RoonSageCore", "RoonSageLocalization", "RoonSageUI", "AudioAnalysis", "CLAPEngine", "AnalyzerCore", "RoonSageWebApp"]
        ),
    ]
)
