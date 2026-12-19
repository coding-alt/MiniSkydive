// swift-tools-version: 6.0
// MiniSkydive native macOS companion app (clean-room Swift Package).
import PackageDescription

let swift5Mode: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "MiniSkydive",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MiniSkydiveKit", targets: ["MiniSkydiveKit"]),
        .executable(name: "MiniSkydiveApp", targets: ["MiniSkydiveApp"]),
    ],
    targets: [
        .target(
            name: "MiniSkydiveObjC",
            path: "Sources/MiniSkydiveObjC",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MiniSkydiveKit",
            dependencies: ["MiniSkydiveObjC"],
            swiftSettings: swift5Mode,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
            ]
        ),
        .executableTarget(
            name: "MiniSkydiveApp",
            dependencies: ["MiniSkydiveKit"],
            swiftSettings: swift5Mode,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Security"),
                .linkedFramework("Speech"),
            ]
        ),
    ]
)
