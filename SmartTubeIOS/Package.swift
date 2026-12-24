// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SmartTubeIOS",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .tvOS(.v17),
    ],
    products: [
        // Cross-platform core: models + InnerTube/SponsorBlock services (Foundation only).
        .library(
            name: "SmartTubeIOSCore",
            targets: ["SmartTubeIOSCore"]
        ),
        // SwiftUI UI layer (iOS/iPadOS/macOS).
        .library(name: "SmartTubeIOS", targets: ["SmartTubeIOS"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/firebase/firebase-ios-sdk",
            from: "12.0.0"
        ),
        .package(
            url: "https://github.com/Tencent/MMKV.git",
            from: "2.0.0"
        ),
        .package(
            url: "https://github.com/pvieito/PythonKit.git",
            from: "1.0.0"
        ),
        .package(
            url: "https://github.com/rive-app/rive-ios",
            from: "6.24.0"
        ),

    ],
    targets: [
        // MARK: Binary Python runtime (iOS)
        .binaryTarget(
            name: "Python",
            path: "Frameworks/Python.xcframework"
        ),
        // MARK: CPython bridge for embedded yt-dlp on iOS
        .target(
            name: "SmartTubePythonBridge",
            dependencies: [
                .target(name: "Python", condition: .when(platforms: [.iOS]))
            ],
            path: "Sources/SmartTubePythonBridge"
        ),
        // MARK: Core – iOS, macOS (Foundation only)
        .target(
            name: "SmartTubeIOSCore",
            dependencies: [],
            path: "Sources/SmartTubeIOSCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // MARK: UI – iOS/iPadOS/macOS (SwiftUI)
        .target(
            name: "SmartTubeIOS",
            dependencies: [
                "SmartTubeIOSCore",
                "SmartTubePythonBridge",
                .product(name: "PythonKit", package: "PythonKit"),
                .product(name: "FirebaseCrashlytics", package: "firebase-ios-sdk"),
                .product(name: "MMKV", package: "MMKV"),
                .product(name: "RiveRuntime", package: "rive-ios"),
            ],
            path: "Sources/SmartTubeIOS",
            resources: [
                .process("Localizable.xcstrings"),
                .copy("Resources/yt.solver.lib.min.js"),
                .copy("Resources/yt.solver.core.min.js"),
                .copy("Resources/yt-dlp.zip"),
                .copy("Resources/python3.13"),
                .copy("Resources/python-dynload"),
                .process("Resources/splash.riv"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // MARK: Tests
        .testTarget(
            name: "SmartTubeIOSTests",
            dependencies: ["SmartTubeIOSCore", "SmartTubeIOS"],
            path: "Tests/SmartTubeIOSTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
