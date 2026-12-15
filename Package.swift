// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "openskydive",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "openskydive",
            path: "Sources/openskydive",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
            ]
        )
    ]
)
