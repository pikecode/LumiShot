// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LumiShot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LumiShotCore", targets: ["LumiShotCore"]),
        .executable(name: "LumiShot", targets: ["LumiShot"])
    ],
    targets: [
        .target(
            name: "LumiShotCore",
            dependencies: [],
            path: "Sources/LumiShotCore"
        ),
        .executableTarget(
            name: "LumiShot",
            dependencies: ["LumiShotCore"],
            path: "Sources/LumiShot",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "LumiShotSelfTest",
            dependencies: ["LumiShotCore"],
            path: "Tests/LumiShotTests"
        ),
        .testTarget(
            name: "LumiShotAppTests",
            dependencies: ["LumiShot", "LumiShotCore"]
        )
    ]
)
