// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Exposure",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Exposure", targets: ["Exposure"]),
        // Linked by the Coffee edition in coffee/ through the C functions in CInterface.swift.
        .library(name: "ExposureKitStatic", type: .static, targets: ["ExposureKit"]),
    ],
    targets: [
        // Pure logic: image analysis, color math, stitching, OCR layout, naming, S3 signing, document model.
        .target(name: "ExposureCore"),
        // The whole AppKit app as a library, so other front ends and the self test can link it.
        .target(name: "ExposureKit", dependencies: ["ExposureCore"]),
        // The menu bar app: only starts ExposureKit.
        .executableTarget(name: "Exposure", dependencies: ["ExposureKit"]),
        // `swift test` does not work with Command Line Tools only, so core checks run as an executable.
        .executableTarget(name: "ExposureSelfTest", dependencies: ["ExposureCore", "ExposureKit"]),
        .executableTarget(name: "ExposureBench", dependencies: ["ExposureCore"]),
    ]
)
