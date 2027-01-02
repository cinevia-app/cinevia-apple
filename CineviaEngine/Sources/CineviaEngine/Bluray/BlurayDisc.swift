import CineviaCore
import Foundation

/// BDMV structure: read playlists, determine the main playlist, open clips. Own version next to `CineviaCore.BlurayDisc`,
/// because it reads via the engine's `FileProvider` (`ByteSource`, HTTP with read-ahead) and feeds the demuxer.
public struct BlurayDisc: Sendable {
    public let provider: any CineviaEngine.FileProvider
    /// Path to the BDMV folder relative to the provider's root ("BDMV" or "")
    public let bdmv: String
    public let playlists: [BlurayPlaylist]

    public static func open(_ provider: any CineviaEngine.FileProvider) async throws -> BlurayDisc {
        var bdmv: String?
        for candidate in ["BDMV", ""] {
            let path = candidate.isEmpty ? "index.bdmv" : "\(candidate)/index.bdmv"
            if try await provider.contents(of: path) != nil { bdmv = candidate; break }
        }
        guard let bdmv else { throw BlurayError.noBDMV }
        let dir = bdmv.isEmpty ? "PLAYLIST" : "\(bdmv)/PLAYLIST"
        let names = try await provider.list(dir).filter { $0.lowercased().hasSuffix(".mpls") }
        // Load concurrently: discs have up to a few hundred playlists, one round trip each via HTTP
        let lists = try await withThrowingTaskGroup(of: BlurayPlaylist?.self) { group in
            var running = 0
            var out: [BlurayPlaylist] = []
            for name in names {
                if running >= 8, let r = try await group.next() { running -= 1; if let r { out.append(r) } }
                group.addTask {
                    // A broken or missing playlist is no reason to reject the disc
                    guard let data = try await provider.contents(of: "\(dir)/\(name)") else { return nil }
                    return try? BlurayPlaylist.parse(data, name: name)
                }
                running += 1
            }
            for try await r in group { if let r { out.append(r) } }
            return out.sorted { $0.name < $1.name }
        }
        return BlurayDisc(provider: provider, bdmv: bdmv, playlists: lists)
    }

    func path(_ sub: String) -> String { bdmv.isEmpty ? sub : "\(bdmv)/\(sub)" }

    /// Main movie: the core's rule (`CineviaCore.BlurayDisc.mainPlaylist`, loops last, then collections and
    /// appended bonus, then most tracks among the long ones, then longest unique playing time), so that app and
    /// server choose the same playlist.
    public var mainPlaylist: BlurayPlaylist? { Self.mainPlaylist(playlists) }

    public static func mainPlaylist(_ playlists: [BlurayPlaylist]) -> BlurayPlaylist? {
        CineviaCore.BlurayDisc.mainPlaylist(playlists)
    }

    public func clipInfo(_ clip: String) async throws -> BlurayClipInfo? {
        guard let data = try await provider.contents(of: path("CLIPINF/\(clip).clpi")) else { return nil }
        return try BlurayClipInfo.parse(data)
    }

    public func streamSource(_ clip: String) throws -> any ByteSource {
        try provider.source(path("STREAM/\(clip).m2ts"))
    }
}

/// Plays a playlist: each PlayItem is a clip (M2TS) from IN_time to OUT_time. The timeline
/// runs across all items; tracks and languages come from the first item (STN_table).
public actor BlurayPlaylistDemuxer: MediaDemuxer {
    nonisolated public let disc: BlurayDisc
    nonisolated public let playlist: BlurayPlaylist
    /// Played angle (from 1): per PlayItem its clip (`BlurayPlayItem.clip(angle:)`), items with fewer angles
    /// play their own
    nonisolated public let angle: Int
    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public var chapters: [Chapter] { playlist.chapters }
    /// Finished clips plus the latest state of the current one (updated every 256 packets)
    public var ioStatistics: (reads: Int, bytes: Int64) { (reads + currentStats.reads, bytes + currentStats.bytes) }

    private var offsets: [Nanoseconds] = []
    private var itemIndex = 0
    private var current: TransportStreamDemuxer?
    private var currentStats: (reads: Int, bytes: Int64) = (0, 0)
    private var reads = 0
    private var bytes: Int64 = 0
    private var clipInfos: [String: BlurayClipInfo] = [:]
    private var packetCount = 0

    public static func open(disc: BlurayDisc, playlist: BlurayPlaylist, angle: Int = 1) async throws -> BlurayPlaylistDemuxer {
        let d = BlurayPlaylistDemuxer(disc: disc, playlist: playlist, angle: max(1, min(angle, playlist.angle)))
        try await d.setUp()
        return d
    }

    private init(disc: BlurayDisc, playlist: BlurayPlaylist, angle: Int) {
        self.disc = disc
        self.playlist = playlist
        self.angle = angle
    }

    private func setUp() async throws {
        guard !playlist.items.isEmpty else { throw BlurayError.noPlaylist }
        var sum: Nanoseconds = 0
        for i in playlist.items { offsets.append(sum); sum += i.duration }
        info.duration = sum
        info.title = playlist.name
        info.angle = playlist.angle
        info.playedAngle = angle
        let first = try await openItem(0)
        var list = await first.tracks
        let stn = playlist.items[0].streams
        // Order and languages as in the STN (that is how the disc player shows them too); the rest afterwards
        list.sort { a, b in
            let ia = stn.firstIndex { UInt64($0.pid) == a.number } ?? Int.max
            let ib = stn.firstIndex { UInt64($0.pid) == b.number } ?? Int.max
            return ia != ib ? ia < ib : a.number < b.number
        }
        for i in list.indices {
            guard let s = stn.first(where: { UInt64($0.pid) == list[i].number }) else { continue }
            if let l = s.language, !l.isEmpty { list[i].language = l }
            // Audio formats that cannot be decoded (DTS, TrueHD without core): key data from the STN instead of placeholders
            if list[i].kind == .audio, !AudioFormatFactory.isSupported(list[i]) {
                var a = list[i].audio ?? AudioSettings()
                if let f = s.samplingFrequency.flatMap(BlurayStream.samplingRate) { a.samplingFrequency = f }
                if let c = s.audioPresentation.flatMap(BlurayStream.channelCount) { a.channels = c }
                list[i].audio = a
            }
        }
        if let firstAudio = list.firstIndex(where: { $0.kind == .audio && AudioFormatFactory.isSupported($0) }) {
            list[firstAudio].isDefault = true
        }
        tracks = list
        current = first
        itemIndex = 0
        currentStats = await first.ioStatistics
    }

    private func openItem(_ index: Int) async throws -> TransportStreamDemuxer {
        if let c = current { let s = await c.ioStatistics; reads += s.reads; bytes += s.bytes }
        currentStats = (0, 0)
        let item = playlist.items[index]
        let clip = item.clip(angle: angle)
        var opts = TransportStreamDemuxer.Options()
        opts.timeZero = Int64(item.inTime) * 2
        opts.timeEnd = Int64(item.outTime) * 2
        for s in item.streams { if let l = s.language { opts.languages[s.pid] = l } }
        if clipInfos[clip] == nil, let ci = try await disc.clipInfo(clip) { clipInfos[clip] = ci }
        if let ci = clipInfos[clip] {
            for (pid, list) in ci.entryPoints { opts.entryPoints[pid] = list.map { ($0.pts, $0.spn * 192) } }
            for s in ci.streams where opts.languages[s.pid] == nil { if let l = s.language { opts.languages[s.pid] = l } }
        }
        let d = try await TransportStreamDemuxer.open(try disc.streamSource(clip), packetSize: 192, options: opts)
        // The clip file can begin long before IN_time: start at the last entry point before it
        if let t = await d.tracks.first(where: { $0.kind == .video }), let e = opts.entryPoints[UInt16(truncatingIfNeeded: t.number)],
           let start = e.last(where: { $0.pts <= opts.timeZero! }), start.offset > 0 {
            _ = try await d.seek(to: 0, track: t.number)
        }
        return d
    }

    public func nextPacket() async throws -> MediaPacket? {
        while true {
            guard let c = current else { return nil }
            packetCount += 1
            if packetCount % 256 == 0 { currentStats = await c.ioStatistics }
            if var p = try await c.nextPacket() {
                let off = offsets[itemIndex]
                p.timestamp += off
                if let d = p.decodeTimestamp { p.decodeTimestamp = d + off }
                return p
            }
            guard itemIndex + 1 < playlist.items.count else { return nil }
            itemIndex += 1
            current = try await openItem(itemIndex)
        }
    }

    public func seek(to time: Nanoseconds, track: UInt64?) async throws -> Nanoseconds {
        let index = max(0, (offsets.lastIndex { $0 <= time }) ?? 0)
        if index != itemIndex || current == nil {
            current = try await openItem(index)
            itemIndex = index
        }
        let landed = try await current!.seek(to: time - offsets[index], track: track)
        currentStats = await current!.ioStatistics
        return landed + offsets[index]
    }

    /// Only inside the clip being read: another one has to be opened first anyway
    public func entryPoint(near time: Nanoseconds, within: Nanoseconds, track: UInt64?) async -> Nanoseconds? {
        let index = max(0, offsets.lastIndex { $0 <= time } ?? 0)
        guard index == itemIndex, let c = current else { return nil }
        let off = offsets[index], end = playlist.items[index].duration
        guard let t = await c.entryPoint(near: time - off, within: within, track: track), t < end else { return nil }
        return t + off
    }

    @discardableResult
    public func preload(_ targets: [PreloadTarget], track: UInt64?) async -> Task<Void, Never>? {
        guard let c = current else { return nil }
        let index = itemIndex
        return await c.preload(targets.filter { t in max(0, offsets.lastIndex { $0 <= t.time } ?? 0) == index }
            .map { PreloadTarget($0.time - offsets[index], length: $0.length) }, track: track)
    }
}
