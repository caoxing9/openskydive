// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "openskydive",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ObjCCatch", path: "Sources/ObjCCatch"),
        .executableTarget(
            name: "openskydive",
            dependencies: ["ObjCCatch"],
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
