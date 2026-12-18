import CineviaProtocol
import CineviaControl
import Foundation

/// Which newer operations the server supports (checklist protocol 1.0.0 section 4, task Engine 23 item 3).
///
/// The app only offers an operation added after 0.2.0 if the server supports it, instead of running into `404`:
/// 1. **named:** if one of the names below is in `GET /server` `extensions` (or in a field `capabilities`), the
///    server keeps a list; then exactly that list applies (not named = do not offer).
/// 2. **Server from the server repo without a list:** `cinevia-server` and the sample server (`mcp-example-server`,
///    same version numbering) from 0.3.0 support all of them (0.3.0 was never released as a tag; every build with this
///    number has the operations), older ones none.
/// 3. **otherwise** (third-party server, sample server without names): none.
/// In addition the app learns from a `404` on an offered operation that this server does not have it, and hides it
/// (without an error message) until a server switch or a new self-description with the name.
///
/// Fields without their own request (`tech.playlist.angle`, `match_reason`, `setup` in the self-description)
/// are used by the app when present; a server without the capability does not send them. The names are also in the
/// server repo (docs/offen.md, note of the app session Engine 23).
struct ServerCapabilities: Sendable, Equatable {
    enum Operation: String, CaseIterable, Sendable {
        /// `GET /sources/{id}/findings` (Settings ▸ Server Status ▸ Source ▸ Findings)
        case findings
        /// `GET /update`, `POST /update/check`, `POST /update/install`
        case update
        /// Sources at runtime: `POST /sources` (add source)
        case sourcesRuntime = "sources_runtime"
        /// `setup` in `GET /server` and the web setup (`POST /setup`)
        case setup
        /// Multiple angles (`tech.playlist.angle`)
        case angle
        /// Search with `match_reason`
        case matchReason = "match_reason"
    }

    /// Where the answer comes from (for `server_lesen` and diagnostics)
    enum Origin: String, Sendable {
        case list            // the server names its capabilities
        case referenceVersion = "reference_version"   // cinevia-server/sample server from 0.3.0 without a list
        case older           // cinevia-server/sample server before 0.3.0
        case unknown        // third-party server without a list, or no self-description yet
    }

    /// From this version the reference and sample servers support all operations above
    static let referenceMinVersion = "0.3.0"
    static let referencePrograms: Set<String> = ["cinevia-server", "mcp-example-server"]

    private(set) var supports: Set<Operation>
    let origin: Origin
    /// Learned from a 404: offered but not available
    private(set) var learned: Set<Operation> = []

    /// No self-description yet: offer nothing that triggers a request (the page reads `GET /server` first)
    static let unknown = ServerCapabilities(supports: [], origin: .unknown)

    init(supports: Set<Operation>, origin: Origin) {
        self.supports = supports
        self.origin = origin
    }

    /// From the self-description and the optional field `capabilities` (raw data of `GET /server`)
    init(_ a: ServerDetails, capabilities: [String]? = nil) {
        let names = Set(a.extensions.map(\.rawValue) + (capabilities ?? []))
        let named = Set(Operation.allCases.filter { names.contains($0.rawValue) })
        if !named.isEmpty || capabilities != nil {
            self.init(supports: named, origin: .list)
        } else if let n = a.software?.name, Self.referencePrograms.contains(n), let v = a.software?.version {
            let new = v.compare(Self.referenceMinVersion, options: .numeric) != .orderedAscending
            self.init(supports: new ? Set(Operation.allCases) : [], origin: new ? .referenceVersion : .older)
        } else {
            self.init(supports: [], origin: .unknown)
        }
    }

    func supports(_ o: Operation) -> Bool { supports.contains(o) && !learned.contains(o) }

    /// The operation answered with 404: hide it for this server
    mutating func notAvailable(_ o: Operation) { learned.insert(o) }

    /// 404 because the server does not know the route (`path_unknown`, or a third-party server without an error body),
    /// not because the thing does not exist (e.g. a source: 404 with a different message)
    static func isRouteUnknown(_ f: ControlError) -> Bool {
        f.status == 404 && (f.serverMessage == nil || f.serverMessage?.code == "path_unknown")
    }

    /// Raw data of `GET /server`: the field `capabilities`, in case the server keeps its list separate from `extensions`
    static func field(_ data: Data) -> [String]? {
        struct Roh: Decodable { var capabilities: [String]? }
        return (try? JSONDecoder().decode(Roh.self, from: data))?.capabilities
    }

    /// For `server_lesen`: yes/no per operation, origin, learned from 404
    func json() -> JSONValue {
        var per: [String: JSONValue] = [:]
        for o in Operation.allCases { per[o.rawValue] = .bool(supports(o)) }
        return .object(["per": .object(per), "origin": .text(origin.rawValue),
                        "off_404": .list(learned.map(\.rawValue).sorted().map { .text($0) })])
    }
}
