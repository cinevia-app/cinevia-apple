import CineviaMCP
import CineviaProtocol
import Foundation

/// Service with the mock, everything in memory: for tests and `control-tool service`.
public enum Probe {
    public static func configuration(loopbackPort: UInt16? = 0, lanPort: UInt16? = nil) -> ControlConfiguration {
        ControlConfiguration(serviceName: "app-probe", productName: "Probe", version: "0.1", bonjourType: "_control-probe._tcp",
                            deviceName: "Probe", loopbackPort: loopbackPort, lanPort: lanPort)
    }

    @MainActor
    public static func service(app: any AppControl = AppMock(), token: String? = "test-token", role: Role = .manage,
                              configuration k: ControlConfiguration = configuration()) throws -> ControlService {
        let accessGrants = AccessGrantList(store: InMemoryStore())
        if let token { try accessGrants.new(name: "Probe", role: role, validFor: nil, origin: "start", token: token) }
        let pairing = Pairing(accessGrants: accessGrants)
        var tls: TLSIdentity.Loaded?
        if k.lanPort != nil {
            tls = try TLSIdentity(store: InMemoryStore(), organization: k.productName)
                .loadOrCreate(dnsNames: ["localhost"], ipAddresses: ["127.0.0.1", "::1"])
        }
        let fp = tls?.info.fingerprint
        let catalog = ControlCatalog.app(app, accessGrants: accessGrants, pairing: pairing, info: {
            ServiceInfo(version: k.version, mcp: [], api: [], fingerprint: fp, lan: fp != nil, bonjour: nil)
        }, controlSettings: { [] })
        return ControlService(configuration: k, catalog: catalog, accessGrants: accessGrants, pairing: pairing, tls: tls, deviceID: "app-test")
    }

    /// `tools/list` via the real core (legacy without session), sorted and pretty: content of the golden file.
    public static func toolList(_ d: ControlService) async -> String {
        let response = await d.mcp.processRequest(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], session: nil)
        return (response["result"] ?? .null).jsonText(pretty: true) + "\n"
    }
}
