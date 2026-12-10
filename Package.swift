// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OllaMac",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "OllaMac", targets: ["OllaMac"]),
        .executable(name: "OllamaWatchdog", targets: ["OllamaWatchdog"]),
        .library(name: "OllamaKit", targets: ["OllamaKit"])
    ],
    targets: [
        .target(
            name: "COllamaProc",
            path: "Sources/COllamaProc",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "OllamaWatchdog",
            dependencies: ["COllamaProc"],
            path: "Sources/OllamaWatchdog"
        ),
        .target(
            name: "COllamaStore",
            path: "Sources/COllamaStore",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "CoreStream",
            path: "Sources/CoreStream",
            publicHeadersPath: "include"
        ),
        .target(
            name: "OllamaKit",
            dependencies: ["COllamaProc", "COllamaStore", "CoreStream"],
            path: "Sources/OllamaKit"
        ),
        .executableTarget(
            name: "OllaMac",
            dependencies: ["OllamaKit", "COllamaProc", "COllamaStore", "CoreStream"],
            path: "Sources/OllaMac"
        ),
        .testTarget(
            name: "OllaMacCoreTests",
            dependencies: ["OllamaKit", "COllamaProc", "COllamaStore", "CoreStream"],
            path: "Tests/OllaMacCoreTests"
        )
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx20
)
