// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Exposure",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Exposure", targets: ["Exposure"]),
    ],
    targets: [
        // Pure logic: image analysis, color math, stitching, OCR layout, naming, S3 signing, document model.
        .target(name: "ExposureCore"),
        // The AppKit menu-bar app.
        .executableTarget(name: "Exposure", dependencies: ["ExposureCore"]),
        // `swift test` does not work with Command Line Tools only, so core checks run as an executable.
        .executableTarget(name: "ExposureSelfTest", dependencies: ["ExposureCore"]),
        .executableTarget(name: "ExposureBench", dependencies: ["ExposureCore"]),
    ]
)
