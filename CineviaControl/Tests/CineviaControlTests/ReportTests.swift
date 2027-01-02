@testable import CineviaControl
import CineviaProtocol
import Foundation
import Testing

@Suite struct ReportTests {
    static let probe = TransferProbe(averageMbit: 900, worstSecondMbit: 800, seconds: 12, bytes: 1, idleMs: 1, loadedMs: 2, jitterMs: 0.1, interrupted: false, perSecondMbit: [700, 910.5])
    static let reports: [PerformanceReport] = [
        .init(id: "r1", createdAt: "2026-12-31T10:00:00Z", deviceName: "Living Room", kind: .check,
              check: PerformanceMeasurement(machine: MachineStatus(disks: [SourceDisk(sourceId: "s", name: "=Films", reachable: true, networkDrive: false)], background: [], playbackRunning: false, container: false),
                                            disks: [DiskProbe(sourceId: "s", name: "=Films", sequentialMbit: 1200, uncached: true)], network: probe, film: probe),
              result: PerformanceResult(bottleneck: .init(.diskSlow, .disk, .problem, value: 1, target: 2, source: "=Films"), findings: [], playable: [.init(kind: .uhd, grade: .good)], incomplete: false)),
        .init(id: "r2", createdAt: "2026-12-31T11:00:00Z", deviceName: "Living Room", kind: .playback,
              playback: PlaybackLog(titleId: "t1", fileId: "f1", startedAt: "2026-12-31T10:30:00Z", seconds: 60,
                                    stalls: [.init(at: "2026-12-31T10:31:00Z", position: 30, seconds: 2, cause: .wifi, samples: [.init(position: 29, receivedMbit: 3)])])),
    ]

    @Test func csvEscapesAndDefusesFormulas() {
        let t = ReportTable("x", ["a", "b"], [[.text("=1+1"), .number(2.5)], [.text("a,\"b\"\nc"), .number(nil)], [.text("é"), .number(3)]])
        #expect(t.csv.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: t.csv.dropFirst(3), as: UTF8.self) == "a,b\r\n'=1+1,2.5\r\n\"a,\"\"b\"\"\nc\",\r\né,3\r\n")
    }

    @Test func tablesHaveARowWidthThatFitsTheirColumns() throws {
        let t = PerformanceTables.all(Self.reports, titles: ["t1": "Film"])
        #expect(t.map(\.name) == ["checks", "speed", "disks", "findings", "playbacks", "stalls", "before_stalls"])
        for x in t { for r in x.rows { #expect(r.count == x.columns.count, "\(x.name)") } }
        #expect(try #require(t.first { $0.name == "speed" }).rows.count == 4)
        #expect(try #require(t.first { $0.name == "stalls" }).rows[0][2] == .text("Film"))
    }

    @Test func anonymousKeepsNumbersAndDropsNames() throws {
        let a = PerformanceTables.anonymous(Self.reports)
        let text = String(decoding: try WireProtocol.encoder.encode(PerformanceReportList(items: a)), as: UTF8.self)
        for s in ["Living Room", "=Films", "t1", "f1", "\"r1\"", "\"s\""] { #expect(!text.contains(s), "\(s)") }
        #expect(a[0].check?.disks[0].sequentialMbit == 1200)
        #expect(a[0].result?.bottleneck?.source == a[0].check?.disks[0].name, "The same folder has the same number everywhere")
        #expect(a[0].deviceName == a[1].deviceName)
    }

    /// Checked with the system's own tools, not with ours
    @Test func zipAndExcelAreValid() throws {
        #if os(macOS)
        let x = ExcelFile.data(PerformanceTables.all(Self.reports, titles: [:]), sheet: { $0 == "speed" ? "a/b*<" : $0 }, column: { $0 + " & <x>" }, zone: .gmt)
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: u) }
        try x.write(to: u.appendingPathComponent("a.xlsx"))
        func run(_ tool: String, _ a: [String]) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = a
            p.currentDirectoryURL = u
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        #expect(try run("/usr/bin/unzip", ["-q", "a.xlsx", "-d", "out"]) == 0, "Checksums and directory")
        let all = try #require(FileManager.default.enumerator(at: u.appendingPathComponent("out"), includingPropertiesForKeys: nil)?.allObjects as? [URL]).filter { !$0.hasDirectoryPath }
        #expect(all.count == 12)
        for f in all { #expect(XMLParser(contentsOf: f)?.parse() == true, "\(f.lastPathComponent)") }
        #expect(ExcelFile.serial("2026-12-31T12:00:00Z", .gmt) == 46387.5)
        #expect(ExcelFile.letters(27) == "AB")
        #endif
    }

    @Test func pageAndTextEscapeForeignNames() {
        let d = ReportDocument(title: "T", subtitle: "", verdict: .init("<script>", tone: .good), sections: [
            .init("Curve", .chart(.init(unit: "Mbit/s", xUnit: "s", series: [.init("Network", [1, 2, 3])], limitName: "4K", limit: 2))),
            .init("List", .table(columns: ["a"], rows: [["x|y<b>"]])), .init("M", .meters([.init("4K", text: "ok", share: 0.2, tone: .good)]))], footer: "")
        let h = d.html(language: "en")
        #expect(!h.contains("<script>") && !h.contains("<b>\u{22}") && h.contains("x|y&lt;b&gt;") && h.contains("<polyline"))
        #expect(!h.contains("http"), "Nothing from the internet")
        #expect(d.markdown.contains("x\\|y"))
        #expect(ReportDocument.Chart.nice(935) == 1000)
    }

    @Test func shareAnswersOnlyWithTheSecret() async throws {
        let f = ReportFile(name: "report.csv", type: "text/csv", data: Data("a,b".utf8))
        let s = try ReportShare(files: [f], page: "<p>start</p>")
        #expect(s.answer("GET", "/").status == 404)
        #expect(s.answer("GET", "/report.csv").status == 404)
        #expect(s.answer("POST", "/\(s.secret)/report.csv").status == 405)
        #expect(s.answer("GET", "/\(s.secret)/../report.csv").status == 404)
        #expect(s.answer("GET", "/\(s.secret)/report.csv").body == f.data)
        #expect(ReportShare.host(["100.64.0.3", "203.0.113.5", "192.168.178.127"]) == "192.168.178.127")
        #expect(ReportShare.host(["203.0.113.5"]) == nil)
        guard let u = await s.start() else { return }   // machine without a home network
        let (d, r) = try await URLSession.shared.data(from: u.appendingPathComponent("report.csv"))
        #expect(d == f.data && (r as? HTTPURLResponse)?.statusCode == 200)
        s.stop()
        await #expect(throws: (any Error).self) { _ = try await URLSession(configuration: .ephemeral).data(from: u) }
    }
}
