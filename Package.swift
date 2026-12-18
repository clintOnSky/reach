// swift-tools-version:5.9
import PackageDescription

// Reach: control this Mac from a phone. The Mac side is this app; the phone side is the web app in web/,
// which the app serves over HTTPS. build.sh assembles build/Reach.app.
let package = Package(
    name: "Reach",
    platforms: [.macOS(.v14)],
    targets: [
        // Declarations for CoreGraphics' private virtual-display classes (the phone-shaped display).
        .target(name: "CVirtualDisplay", path: "Sources/CVirtualDisplay"),
        .executableTarget(
            name: "Reach",
            dependencies: ["CVirtualDisplay"],
            path: "Sources/Reach",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"), .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"), .linkedFramework("Network"), .linkedFramework("Carbon"),
                .linkedFramework("IOKit"), .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
