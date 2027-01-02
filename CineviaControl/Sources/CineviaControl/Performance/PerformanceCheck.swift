import CineviaProtocol
import Foundation

/// The whole performance check from this device: state of the server, response time, every disk, the network alone, a real film.
public struct PerformanceCheck: Sendable {
    public enum Step: String, Sendable, CaseIterable, Comparable {
        case server, response, disks, network, film, evaluation
        public static func < (a: Step, b: Step) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    public struct Progress: Sendable, Equatable {
        public var step: Step
        /// Speed of the last second, while something is being transferred
        public var mbit: Double?

        public init(step: Step, mbit: Double? = nil) {
            self.step = step
            self.mbit = mbit
        }
    }

    public struct Outcome: Sendable, Equatable {
        public var measurement: PerformanceMeasurement
        public var result: PerformanceResult
        /// Stored on the server; false if only this last step failed.
        public var stored: Bool
    }

    let client: LibraryClient
    /// Length of each of the two transfers. Shorter ones miss the breakdowns that make a film stall.
    var seconds: Double

    public init(client: LibraryClient, seconds: Double = 12) {
        self.client = client
        self.seconds = seconds
    }

    /// An older server answers `404 path_unknown`.
    public static func isUnsupported(_ e: any Error) -> Bool {
        guard let c = e as? ControlError else { return false }
        return c.status == 404 && c.code == "not_found" || c.code == "path_unknown"
    }

    public func run(player: PlayerStatus, progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Outcome {
        await client.resolveProtocol()
        progress(Progress(step: .server))
        let body = Data("{}".utf8)
        let run = try WireProtocol.decoder.decode(PerformanceRun.self, from: try await client.sendMessage("POST", "/performance/runs", body: body).data)
        let path = "/performance/runs/" + run.runId
        do {
            let o = try await measure(run, path, player, progress)
            await end(path)
            return o
        } catch {
            await end(path)
            throw error
        }
    }

    /// Frees the place right away, also after a cancel (hence outside of the cancelled task).
    private func end(_ path: String) async {
        let c = client
        _ = await Task.detached { try? await c.sendMessage("DELETE", path, deadline: 5) }.value
    }

    private func measure(_ run: PerformanceRun, _ path: String, _ player: PlayerStatus,
                         _ progress: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        var m = PerformanceMeasurement(player: player, demands: run.demands)
        // Two readings with quiet in between: load and disk utilization without what the check itself causes
        _ = try await machine()
        progress(Progress(step: .response))
        let idle = try await client.responseTimes(path, count: 28, pause: .milliseconds(80))   // over 2 s: the server measures its load at most that often
        m.machine = try await machine()

        progress(Progress(step: .disks))
        // 15 s per source at most; the server answers when it is through with all of them
        let deadline = 30 + 20 * Double(max(1, m.machine?.disks.count ?? 1))
        m.disks = try WireProtocol.decoder.decode(DiskProbeList.self, from:
            try await client.sendMessage("POST", path + "/disks", body: Data("{}".utf8), deadline: deadline).data).items

        progress(Progress(step: .network))
        m.network = try await client.transfer(path + "/memory", seconds: seconds, ping: path, idle: idle) { progress(Progress(step: .network, mbit: $0)) }

        progress(Progress(step: .film))
        // From the slowest source: what plays from there plays from everywhere
        let slowest = m.disks.filter { $0.sequentialMbit != nil }.min { $0.sequentialMbit! < $1.sequentialMbit! }
        do {
            m.film = try await client.transfer(path + "/film", query: slowest.map { [URLQueryItem(name: "source_id", value: $0.sourceId)] } ?? [],
                                               seconds: seconds, ping: path) { progress(Progress(step: .film, mbit: $0)) }
        } catch let e as ControlError where e.status == 404 {
            // Empty library: the rest is still worth something, the result says that it is incomplete
        }

        // Heat and a weak power supply only show under load
        if var s = m.machine, let after = try? await machine() {
            s.temperatureCelsius = [s.temperatureCelsius, after.temperatureCelsius].compactMap { $0 }.max()
            s.clockPercent = [s.clockPercent, after.clockPercent].compactMap { $0 }.min()
            if after.undervoltage == true { s.undervoltage = true }
            m.machine = s
        }

        progress(Progress(step: .evaluation))
        let result = PerformanceRules.evaluate(m)
        let stored = await (try? send(PerformanceReport(kind: .check, check: m))) != nil
        try Task.checkCancellation()
        return Outcome(measurement: m, result: result, stored: stored)
    }

    private func machine() async throws -> MachineStatus { try await client.json(MachineStatus.self, "GET", "/performance/machine") }

    @discardableResult
    public func send(_ r: PerformanceReport) async throws -> PerformanceReport {
        try await client.json(PerformanceReport.self, "POST", "/performance/reports", body: r)
    }

    public func reports(_ kind: PerformanceReport.Kind? = nil, limit: Int = 50) async throws -> [PerformanceReport] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let kind { q.append(URLQueryItem(name: "kind", value: kind.rawValue)) }
        return try await client.json(PerformanceReportList.self, "GET", "/performance/reports", query: q).items
    }

    public func deleteReports() async throws { _ = try await client.sendMessage("DELETE", "/performance/reports") }
}
