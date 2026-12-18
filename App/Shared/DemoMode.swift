import ExampleCatalog
import CineviaMCP
import CineviaControl
import Foundation
import Security
import SocketHTTP

/// Demo mode ("View demo", App Review Guideline 2.1): anyone without a library server sees the app with a
/// built-in catalog. The protocol's sample server (CineviaMCP: ExampleCatalog, REST under /api/v2) runs
/// in-process on 127.0.0.1 for this (free port, random token) and the app connects as to a real
/// server, only in memory (`ServerConnection.demo`). Works without network.
///
/// Content: App/Demo (scripts/demo-package.py) with entirely made-up titles, self-generated posters and three
/// synthetic clips (test pattern and test tone, 10 s each; 1080p, 576p, 2160p HDR10).
@MainActor
enum DemoMode {
    private static var running: (http: SocketHTTPServer, address: String, token: String)?

    /// Folder of the demo package in the bundle
    static var folder: URL? { Bundle.main.url(forResource: "Demo", withExtension: nil) }

    /// Start the demo server (once per process) and connect the app to it.
    static func start(_ server: ServerConnection) async throws {
        let (address, token) = try await startServer()
        try await server.demo(address: address, token: token)
        LaunchArguments.log("DEMO connected \(address)")
    }

    private static func startServer() async throws -> (String, String) {
        if let l = running { return (l.address, l.token) }
        guard let folder else { throw ControlError("demo_missing", "The demo package is missing from this build.", status: 500) }
        let testMedia = try TestMedia.load(folder: folder.appendingPathComponent("test_media").path)
        let demo = try Demo.load(folder: folder.path, testMedia: testMedia)
        let catalog = ExampleCatalog.Catalog(demo: demo)
        let token = randomToken()
        let rest = ExampleRest(catalog: catalog, token: token)
        // No request limit: posters and images of a page arrive all at once
        await rest.limitSet(perSecond: 0, peak: 0)
        let http = SocketHTTPServer(host: "127.0.0.1", port: 0) { request in
            ExampleRest.responsible(request) ? await rest.process(request) : HTTPResponse(status: 404)
        }
        try http.start()
        let address = "http://127.0.0.1:\(http.port)"
        running = (http, address, token)
        return (address, token)
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "demo-" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}
