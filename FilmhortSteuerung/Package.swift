// swift-tools-version: 6.0
// Steuerung der App per REST (/api/v1) und MCP (/mcp) aus einem Werkzeug-Katalog.
//
// - FilmhortSteuerung:   Katalog (Werkzeuge + REST-Routen aus einer Quelle), Dienst (NWListener, TLS,
//                        Bonjour), Kopplung per PIN, Zugaenge mit Rollen im Schluesselbund, OpenAPI, Audit.
//                        Der MCP-Kern kommt aus FilmhortMCP (offenes Server-Repo), die Schemas aus
//                        FilmhortProtokoll. Die App haengt sich ueber das Protokoll `AppSteuerung` an.
// - steuerung-werkzeug:  Kommandozeile: tools/list, OpenAPI, Werkzeug-Referenz, Probedienst mit Attrappe.
//
// FilmhortMCP und FilmhortProtokoll kommen aus dem Server-Repo, eingebunden als Git-Submodul unter
// Abhaengigkeiten/filmhort (Zweig main; `git submodule update --init`). Keine Fremdpakete.
import PackageDescription

let package = Package(
    name: "FilmhortSteuerung",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18)],
    products: [
        .library(name: "FilmhortSteuerung", targets: ["FilmhortSteuerung"]),
        .executable(name: "steuerung-werkzeug", targets: ["steuerung-werkzeug"]),
    ],
    dependencies: [
        .package(path: "../Abhaengigkeiten/filmhort/FilmhortMCP"),
        .package(path: "../Abhaengigkeiten/filmhort/FilmhortProtokoll"),
    ],
    targets: [
        .target(name: "FilmhortSteuerung", dependencies: [
            .product(name: "FilmhortMCP", package: "FilmhortMCP"),
            .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
        ]),
        .executableTarget(name: "steuerung-werkzeug", dependencies: [
            "FilmhortSteuerung",
            .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
        ]),
        .testTarget(name: "FilmhortSteuerungTests", dependencies: [
            "FilmhortSteuerung",
            .product(name: "FilmhortMCP", package: "FilmhortMCP"),
            .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
        ], exclude: ["Golden"]),
    ]
)
