import CineviaMCP
import CineviaProtocol
import Foundation

/// MCP resources: the same data as the read tools, for clients that prefer reading to calling. Reads go through the
/// catalog with the authenticated caller: role, audit and rate limit apply as for `tools/call`.
///
///     control://state                       get_state
///     control://view                        get_view
///     control://catalog/search?text=...     search (template, optional limit=)
struct ControlResources: ResourcesSource {
    let catalog: ControlCatalog

    static let state = "control://state"
    static let viewNode = "control://view"
    static let search = "control://catalog/search"

    func resources() async -> [Resource] {
        [Resource(uri: Self.state, name: "state", title: "Playback state",
                   description: "Like get_state: status, position, duration, tracks, message."),
         Resource(uri: Self.viewNode, name: "view", title: "View",
                   description: "Like get_view: screen, elements with ids, selection, focus.")]
    }

    func templates() async -> [ResourcesTemplate] {
        [ResourcesTemplate(uriTemplate: Self.search + "{?text,limit}", name: "search", title: "Search",
                           description: "Like search: results in files, history and the server's catalog, with address or title_id.")]
    }

    func readInto(uri: String) async throws -> [ResourcesContent] {
        let (name, arguments) = try Self.tool(forValue: uri)
        guard let w = catalog.tool(name) else { throw RPCError.resourceMissing(uri) }
        let e = try await w.runFrom(arguments)
        if e.isError { throw ToolError(e.text) }
        let content: JSONValue = e.structure ?? ["text": .text(e.text)]
        return [ResourcesContent(uri: uri, text: content.jsonText())]
    }

    static func tool(forValue uri: String) throws -> (String, JSONValue) {
        let parts = uri.split(separator: "?", maxSplits: 1).map(String.init)
        switch parts[0] {
        case state: return ("get_state", [:])
        case viewNode: return ("get_view", [:])
        case search:
            var a: [String: JSONValue] = [:]
            for (k, v) in ControlService.query(uri) {
                if k == "text" { a["text"] = .text(v) }
                if k == "limit", let g = Int(v) { a["limit"] = .whole(g) }
            }
            return ("search", .object(a))
        default: throw RPCError.resourceMissing(uri)
        }
    }
}
