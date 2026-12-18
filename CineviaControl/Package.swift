// swift-tools-version: 6.0
// Control the app via REST (/api/v2) and MCP (/mcp) from one tool catalog.
//
// - CineviaControl:   catalog (tools + REST routes from one source), service (NWListener, TLS,
//                        Bonjour), pairing by PIN, access grants with roles in the keychain, OpenAPI, audit.
//                        The MCP core comes from CineviaMCP (open server repo), the schemas from
//                        CineviaProtocol. The app attaches via the protocol `AppControl`.
// - control-tool:  command line: tools/list, OpenAPI, tool reference, probe service with a mock.
//
// CineviaMCP and CineviaProtocol come from the server repo, included as a Git submodule under
// Dependencies/cinevia (branch main; `git submodule update --init`). No third-party packages.
import PackageDescription

let package = Package(
    name: "CineviaControl",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18)],
    products: [
        .library(name: "CineviaControl", targets: ["CineviaControl"]),
        .executable(name: "control-tool", targets: ["control-tool"]),
    ],
    dependencies: [
        .package(path: "../Dependencies/cinevia/CineviaMCP"),
        .package(path: "../Dependencies/cinevia/CineviaProtocol"),
    ],
    targets: [
        .target(name: "CineviaControl", dependencies: [
            .product(name: "CineviaMCP", package: "CineviaMCP"),
            .product(name: "CineviaProtocol", package: "CineviaProtocol"),
        ]),
        .executableTarget(name: "control-tool", dependencies: [
            "CineviaControl",
            .product(name: "CineviaProtocol", package: "CineviaProtocol"),
        ]),
        .testTarget(name: "CineviaControlTests", dependencies: [
            "CineviaControl",
            .product(name: "CineviaMCP", package: "CineviaMCP"),
            .product(name: "ExampleCatalog", package: "CineviaMCP"),
            .product(name: "CineviaProtocol", package: "CineviaProtocol"),
        ], exclude: ["Golden"]),
    ]
)
