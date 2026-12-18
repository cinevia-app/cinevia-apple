import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// Response deadline of the main thread (docs/engine-concurrency.md W20, Engine task 28 point 3): when the main thread is
/// stuck, the control API answers after the deadline with 503 `app_not_responding` (MCP -32011, `data.reason`) instead
/// of hanging with the app.
///
/// Watchdog tests with an artificially blocked main thread. The main thread here is a substitute (serial queue as the
/// executor of an actor, `MainThreadCheck.pulse` via task local), because a blocked real main thread would hold up the
/// suites running in parallel (throttle and timing tests on the MainActor). With the real main thread:
/// `CONTROL_MAIN_THREAD_REAL=1 swift test --filter ResponseDeadlineTests`.
@Suite("Response deadline of the main thread (W20)", .serialized)
struct ResponseDeadlineTests {
    /// Substitute for the MainActor: an actor on its own serial queue that can be blocked
    actor FakeService {
        nonisolated let queue = DispatchSerialQueue(label: "fallback-main-thread")
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
        func state() -> String { "free" }
        func pulse() {}
        nonisolated func block(_ s: Double) { queue.async { Thread.sleep(forTimeInterval: s) } }
    }

    static let token = "deadline-token"

    /// Service with a tool that waits for the substitute (like the app's tools on the MainActor)
    @MainActor
    static func service(_ e: FakeService) throws -> ControlService {
        let w = ControlTool(name: "fallback_read", title: "e", description: "e", level: .read, output: [:],
                               route: Route("GET", "/ersatz")) { _ in
            ToolResult(structure: ["state": .text(await e.state())], text: "ok")
        }
        let k = Probe.configuration()
        let accessGrants = AccessGrantList(store: InMemoryStore())
        try accessGrants.new(name: "Frist", role: .read, validFor: nil, origin: "start", token: token)
        let pairing = Pairing(accessGrants: accessGrants)
        return ControlService(configuration: k, catalog: ControlCatalog(tools: [w]), accessGrants: accessGrants, pairing: pairing,
                            tls: nil, deviceID: "app-test")
    }

    static func mcpRequest(_ name: String) -> HTTPRequest {
        request("POST", "/mcp", token: token, json: [
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": ["name": .text(name), "arguments": [:],
                       "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ], header: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call", "mcp-name": .init(name)])
    }

    @Test("REST and MCP: 503 app_not_responding or -32011 with data.reason, after the deadline instead of after the tool")
    func restAndMCP() async throws {
        let e = FakeService()
        let d = try await MainActor.run { try Self.service(e) }
        try await MainThreadCheck.$pulse.withValue({ await e.pulse() }) {
            try await MainThreadCheck.$deadline.withValue(.milliseconds(400)) {
                let before = await d.process(request("GET", "/api/v2/ersatz", token: Self.token), loopback)
                #expect(before.status == 200, "\(before.json)")

                e.block(2.0)
                try await Task.sleep(for: .milliseconds(50))
                var t0 = ContinuousClock.now
                let r = await d.process(request("GET", "/api/v2/ersatz", token: Self.token), loopback)
                #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
                #expect(r.status == 503)
                #expect(r.json["code"]?.text == "app_not_responding", "\(r.json)")
                #expect(r.headerLine("Retry-After") == "5")
                #expect(r.json["detail"]?.text?.contains("fallback_read") == true)

                t0 = ContinuousClock.now
                let m = await d.process(Self.mcpRequest("fallback_read"), loopback)
                #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
                let f = m.json["error"]
                #expect(f?["code"]?.whole == InHouseCode.appStalled, "\(m.json)")
                #expect(f?["data"]?["reason"]?.text == "app_not_responding")
                #expect(f?["data"]?["status"]?.whole == 503)
                #expect(f?["data"]?["tool"]?.text == "fallback_read")
                #expect((f?["data"]?["waited_ms"]?.whole ?? 0) >= 380)
                #expect(f?["data"]?["since"]?.text != nil)

                // Afterwards it answers again
                await e.pulse()
                let after = await d.process(request("GET", "/api/v2/ersatz", token: Self.token), loopback)
                #expect(after.status == 200)
            }
        }
    }

    @Test("Long tool with a free main thread: no response deadline, only the tool's deadline")
    func slowTool() async throws {
        let w = ControlTool(name: "long", title: "l", description: "l", level: .read, output: [:], route: Route("GET", "/l"),
                               deadline: .seconds(10)) { _ in
            try await Task.sleep(for: .milliseconds(1200))
            return ToolResult(text: "done")
        }
        let z = AccessGrant(id: "z", name: "t", role: .read, created: Date(), expiry: nil, origin: "start", salt: Data(), checksum: Data())
        let fallback = FakeService()
        let e = try await MainThreadCheck.$pulse.withValue({ await fallback.pulse() }) {
            try await MainThreadCheck.$deadline.withValue(.milliseconds(300)) {
                try await Caller.$current.withValue(Caller(access: z, address: nil, method: "test")) { try await w.runFrom([:]) }
            }
        }
        #expect(e.text == "done")
    }

    @Test("Tool without main thread: finishes even when the main thread is stuck")
    func withoutMainThread() async throws {
        let w = ControlTool(name: "offside", title: "a", description: "a", level: .read, output: [:], route: Route("GET", "/a")) { _ in
            ToolResult(text: "offside")
        }
        let z = AccessGrant(id: "z", name: "t", role: .read, created: Date(), expiry: nil, origin: "start", salt: Data(), checksum: Data())
        let fallback = FakeService()
        fallback.block(1.0)
        let e = try await MainThreadCheck.$pulse.withValue({ await fallback.pulse() }) {
            try await MainThreadCheck.$deadline.withValue(.milliseconds(300)) {
                try await Caller.$current.withValue(Caller(access: z, address: nil, method: "test")) { try await w.runFrom([:]) }
            }
        }
        #expect(e.text == "offside")
    }

    @Test("Real main thread blocked (only with CONTROL_MAIN_THREAD_REAL=1, holds up parallel suites)",
          .enabled(if: ProcessInfo.processInfo.environment["CONTROL_MAIN_THREAD_REAL"] == "1"))
    func realMainThread() async throws {
        let d = try await MainActor.run { try Probe.service(token: "real-token") }
        DispatchQueue.main.async { Thread.sleep(forTimeInterval: 1.5) }
        try await Task.sleep(for: .milliseconds(80))
        let t0 = ContinuousClock.now
        let r = await MainThreadCheck.$deadline.withValue(.milliseconds(500)) {
            await d.process(request("GET", "/api/v2/state", token: "real-token"), loopback)
        }
        #expect(ContinuousClock.now - t0 < .milliseconds(1200), "\(ContinuousClock.now - t0)")
        #expect(r.status == 503)
        #expect(r.json["code"]?.text == "app_not_responding", "\(r.json)")
        await MainActor.run {}
    }
}
