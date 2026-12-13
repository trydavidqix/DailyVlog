// swift-tools-version: 5.9
import PackageDescription

// The iPhone app and audiovisual tests live in AppCam.xcodeproj.
let package = Package(
    name: "AppCamCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AppCamCore", targets: ["AppCamCore"])],
    targets: [
        .target(name: "AppCamCore", path: "Core"),
        .testTarget(name: "AppCamCoreTests", dependencies: ["AppCamCore"], path: "Tests/CoreTests")
    ]
)
