// swift-tools-version: 6.0
// The app's playback engine: demuxers, format descriptions, sample buffer playback.
// No third-party dependencies. Disc images are read by the server's disc core (CineviaCore, its own package without
// third-party packages in the submodule Dependencies/cinevia/CineviaCore; not the root package, which would pull in swift-nio).
import PackageDescription

let package = Package(
    name: "CineviaEngine",
    platforms: [.tvOS(.v18), .iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "CineviaEngine", targets: ["CineviaEngine"]),
        .executable(name: "engine-probe", targets: ["engine-probe"]),
    ],
    dependencies: [
        .package(path: "../Dependencies/cinevia/CineviaCore"),
    ],
    targets: [
        // The DTS decoder computes per sample; without optimization it takes about 70 times as long in a debug build
        // (78 % of a core in the simulator instead of ~1 %). Hence its own module, built with -O even in debug builds.
        .target(name: "DTSCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Deinterlacing per pixel (50 frames/s): -O for the same reason
        .target(name: "FieldMath", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Signature of the cut detection (pixel loop per decoded frame): -O for the same reason
        .target(name: "FrameFeatures", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // VC-1 decoder (Apple has none): full HD at 24 frames/s in software, hence also without the exclusivity checks
        .target(name: "VC1Core", swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"]), .unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "vc1-probe", dependencies: ["VC1Core"]),
        .target(name: "CineviaEngine", dependencies: ["DTSCore", "FieldMath", "FrameFeatures", "VC1Core", .product(name: "CineviaCore", package: "CineviaCore")]),
        .executableTarget(name: "engine-probe", dependencies: ["CineviaEngine", "DTSCore"]),
        .testTarget(name: "CineviaEngineTests", dependencies: ["CineviaEngine", "DTSCore", "VC1Core", .product(name: "CineviaCore", package: "CineviaCore")]),
    ]
)
