// swift-tools-version: 6.0
// Wiedergabe-Engine der App: Demuxer, Format-Beschreibungen, Sample-Buffer-Wiedergabe.
// Keine Fremdabhaengigkeiten. Disc-Abbilder liest der Disc-Kern des Servers (FilmhortKern, eigenes Paket ohne
// Fremdpakete im Submodul Abhaengigkeiten/filmhort/FilmhortKern; nicht das Wurzelpaket, das swift-nio mitbraechte).
import PackageDescription

let package = Package(
    name: "CineviaEngine",
    platforms: [.tvOS(.v18), .iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "CineviaEngine", targets: ["CineviaEngine"]),
        .executable(name: "engine-probe", targets: ["engine-probe"]),
    ],
    dependencies: [
        .package(path: "../Abhaengigkeiten/filmhort/FilmhortKern"),
    ],
    targets: [
        // Der DTS-Decoder rechnet je Abtastwert; ohne Optimierung braucht er im Debug-Build rund 70-mal so lange
        // (78 % eines Kerns im Simulator statt ~1 %). Deshalb eigenes Modul, auch im Debug-Build mit -O.
        .target(name: "DTSCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Deinterlacing je Punkt (50 Bilder/s): aus demselben Grund mit -O
        .target(name: "Halbbildrechnung", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Signatur der Schnitterkennung (Pixelschleife je dekodiertem Bild): aus demselben Grund mit -O
        .target(name: "Bildmerkmale", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .target(name: "CineviaEngine", dependencies: ["DTSCore", "Halbbildrechnung", "Bildmerkmale", .product(name: "FilmhortKern", package: "FilmhortKern")]),
        .executableTarget(name: "engine-probe", dependencies: ["CineviaEngine", "DTSCore"]),
        .testTarget(name: "CineviaEngineTests", dependencies: ["CineviaEngine", "DTSCore", .product(name: "FilmhortKern", package: "FilmhortKern")]),
    ]
)
