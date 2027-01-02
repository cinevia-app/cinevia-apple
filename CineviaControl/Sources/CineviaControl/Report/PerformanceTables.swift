import CineviaProtocol
import Foundation

/// Checks and playbacks as rows of numbers, and the same without anything that tells who somebody is or what they watch.
public enum PerformanceTables {
    /// `titles`: names of the films by id; a film that is missing there stays without a name
    public static func all(_ reports: [PerformanceReport], titles: [String: String]) -> [ReportTable] {
        typealias C = ReportTable.Cell
        func n(_ x: Int?) -> C { .number(x.map(Double.init)) }
        let checks = reports.compactMap { r in r.check.map { (r, $0) } }, plays = reports.compactMap { r in r.playback.map { (r, $0) } }
        func film(_ p: PlaybackLog) -> C { .text(p.titleId.flatMap { titles[$0] }) }
        let tables = [
            ReportTable("checks", ["measured_at", "device", "bottleneck", "network_mbit", "network_slowest_second_mbit", "film_mbit", "film_slowest_second_mbit",
                                   "response_ms", "response_under_load_ms", "jitter_ms", "connection", "device_model", "device_system", "server_model",
                                   "server_temperature_c", "server_cpu_cinevia_percent", "server_cpu_others_percent", "server_memory_free_gb",
                                   "plays_dvd", "plays_bluray", "plays_uhd"], checks.map { r, m in
                func plays(_ k: Demand.Class) -> C { .text(r.result?.playable.first { $0.kind == k }?.grade.rawValue) }
                let t = m.network, f = m.film, s = m.machine
                return [.date(r.createdAt), .text(r.deviceName), .text(r.result?.bottleneck?.code.rawValue), .number(t?.averageMbit), .number(t?.worstSecondMbit),
                        .number(f?.averageMbit), .number(f?.worstSecondMbit), .number(t?.idleMs), .number(t?.loadedMs), .number(t?.jitterMs),
                        .text(m.player.link?.rawValue), .text(m.player.model), .text(m.player.system), .text(s?.model), .number(s?.temperatureCelsius),
                        .number(s?.ownCPUPercent), .number(s?.foreignCPUPercent), .number(s?.memoryAvailable.map { Double($0) / 1e9 }),
                        plays(.dvd), plays(.bluray), plays(.uhd)]
            }),
            ReportTable("speed", ["measured_at", "device", "transfer", "second", "mbit"], checks.flatMap { r, m in
                [("network", m.network), ("film", m.film)].flatMap { k, t in
                    (t?.perSecondMbit ?? []).enumerated().map { [.date(r.createdAt), .text(r.deviceName), .text(k), n($0 + 1), .number($1)] }
                }
            }),
            ReportTable("disks", ["measured_at", "folder", "disk_mbit", "disk_slowest_mbit", "access_ms", "access_longest_ms", "first_access_ms", "raid", "usb_mbit",
                                  "free_gb", "failure"], checks.flatMap { r, m in
                m.disks.map { d in
                    let i = m.machine?.disks.first { $0.sourceId == d.sourceId }
                    return [.date(r.createdAt), .text(d.name), .number(d.sequentialMbit), .number(d.slowestMbit), .number(d.seekMs), .number(d.seekMsMax),
                            .number(d.firstAccessMs), .text(i?.raid), n(i?.usbMbit), .number(i?.freeBytes.map { Double($0) / 1e9 }), .text(d.failure)]
                }
            }),
            ReportTable("findings", ["measured_at", "device", "finding", "area", "weight", "measured", "needed", "folder"], reports.flatMap { r in
                ([r.result?.bottleneck].compactMap { $0 } + (r.result?.findings ?? [])).map {
                    [.date(r.createdAt), .text(r.deviceName), .text($0.code.rawValue), .text($0.area.rawValue), .text($0.weight.rawValue),
                     .number($0.value), .number($0.target), .text($0.source)]
                }
            }),
            ReportTable("playbacks", ["started_at", "device", "film", "played_seconds", "start_ms", "average_mbit", "needed_mbit", "needed_peak_mbit",
                                      "dropped_frames", "stalls", "connection"], plays.map { r, p in
                [.date(p.startedAt), .text(r.deviceName), film(p), .number(p.seconds), .number(p.startMs), .number(p.averageMbit), .number(p.demand?.averageMbit),
                 .number(p.demand?.peakMbit), n(p.droppedFrames), n(p.stalls.count + p.moreStalls), .text(p.player.link?.rawValue)]
            }),
            ReportTable("stalls", ["stalled_at", "device", "film", "position_seconds", "stalled_seconds", "cause", "server_work"], plays.flatMap { r, p in
                p.stalls.map { [.date($0.at), .text(r.deviceName), film(p), .number($0.position), .number($0.seconds), .text($0.cause.rawValue),
                                .text($0.background.joined(separator: " "))] }
            }),
            ReportTable("before_stalls", ["stalled_at", "position_seconds", "received_mbit", "buffer_mb", "picture_lead_seconds", "device_cpu_percent"],
                        plays.flatMap { _, p in p.stalls.flatMap { s in s.samples.map {
                [.date(s.at), .number($0.position), .number($0.receivedMbit), .number($0.networkBufferMB), .number($0.pictureLead), .number($0.cpuPercent)]
            } } }),
        ]
        return tables.filter { !$0.rows.isEmpty }
    }

    /// Without names of devices, folders and films and without their ids; the numbers stay as they are
    public static func anonymous(_ reports: [PerformanceReport], device: String = "Device", folder: String = "Folder") -> [PerformanceReport] {
        var folders: [String: Int] = [:], devices: [String: Int] = [:]
        func number(_ s: String, _ d: inout [String: Int]) -> Int {
            if let n = d[s] { return n }
            d[s] = d.count + 1
            return d.count
        }
        return reports.map { r in
            var r = r
            r.id = nil
            r.deviceName = r.deviceName.map { "\(device) \(number($0, &devices))" }
            r.playback?.titleId = nil
            r.playback?.fileId = nil
            func renamed(_ s: String) -> String { "\(folder) \(number(s, &folders))" }
            for i in (r.check?.disks ?? []).indices {
                let f = renamed(r.check!.disks[i].name)
                r.check!.disks[i].name = f
                r.check!.disks[i].sourceId = f
            }
            for i in (r.check?.machine?.disks ?? []).indices {
                let f = renamed(r.check!.machine!.disks[i].name)
                r.check!.machine!.disks[i].name = f
                r.check!.machine!.disks[i].sourceId = f
            }
            if let s = r.result?.bottleneck?.source { r.result!.bottleneck!.source = renamed(s) }
            for i in (r.result?.findings ?? []).indices { if let s = r.result!.findings[i].source { r.result!.findings[i].source = renamed(s) } }
            return r
        }
    }
}
