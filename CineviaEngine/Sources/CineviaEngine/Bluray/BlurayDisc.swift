import FilmhortKern
import Foundation

/// BDMV-Struktur: Playlists lesen, Hauptplaylist bestimmen, Clips oeffnen. Eigene Fassung neben `FilmhortKern.BlurayDisc`,
/// weil sie ueber den `FileProvider` der Engine liest (`ByteSource`, HTTP mit Vorauslesen) und den Demuxer speist.
public struct BlurayDisc: Sendable {
    public let provider: any CineviaEngine.FileProvider
    /// Pfad zum BDMV-Ordner relativ zur Wurzel des Providers ("BDMV" oder "")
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
        // Gleichzeitig laden: Discs haben bis zu einige hundert Playlists, per HTTP je eine Rundreise
        let lists = try await withThrowingTaskGroup(of: BlurayPlaylist?.self) { group in
            var running = 0
            var out: [BlurayPlaylist] = []
            for name in names {
                if running >= 8, let r = try await group.next() { running -= 1; if let r { out.append(r) } }
                group.addTask {
                    // Eine kaputte oder fehlende Playlist ist kein Grund, die Disc abzulehnen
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

    /// Hauptfilm: die Regel des Kerns (`FilmhortKern.BlurayDisc.mainPlaylist`, Schleifen zuletzt, dann Sammlungen und
    /// angehaengter Bonus, dann meiste Spuren unter den langen, dann laengste eindeutige Spielzeit), damit App und
    /// Server dieselbe Playlist waehlen.
    public var mainPlaylist: BlurayPlaylist? { Self.mainPlaylist(playlists) }

    public static func mainPlaylist(_ playlists: [BlurayPlaylist]) -> BlurayPlaylist? {
        FilmhortKern.BlurayDisc.mainPlaylist(playlists)
    }

    public func clipInfo(_ clip: String) async throws -> BlurayClipInfo? {
        guard let data = try await provider.contents(of: path("CLIPINF/\(clip).clpi")) else { return nil }
        return try BlurayClipInfo.parse(data)
    }

    public func streamSource(_ clip: String) throws -> any ByteSource {
        try provider.source(path("STREAM/\(clip).m2ts"))
    }
}

/// Spielt eine Playlist: jedes PlayItem ist ein Clip (M2TS) von IN_time bis OUT_time. Die Zeitachse
/// laeuft ueber alle Items; Spuren und Sprachen kommen aus dem ersten Item (STN_table).
public actor BlurayPlaylistDemuxer: MediaDemuxer {
    nonisolated public let disc: BlurayDisc
    nonisolated public let playlist: BlurayPlaylist
    /// Gespielter Winkel (ab 1): je PlayItem dessen Clip (`BlurayPlayItem.clip(winkel:)`), Items mit weniger Winkeln
    /// spielen ihren eigenen
    nonisolated public let winkel: Int
    public private(set) var info = MediaInfo()
    public private(set) var tracks: [MediaTrack] = []
    public var chapters: [Chapter] { playlist.chapters }
    /// Abgeschlossene Clips plus letzter Stand des aktuellen (alle 256 Pakete nachgezogen)
    public var ioStatistics: (reads: Int, bytes: Int64) { (reads + currentStats.reads, bytes + currentStats.bytes) }

    private var offsets: [Nanoseconds] = []
    private var itemIndex = 0
    private var current: TransportStreamDemuxer?
    private var currentStats: (reads: Int, bytes: Int64) = (0, 0)
    private var reads = 0
    private var bytes: Int64 = 0
    private var clipInfos: [String: BlurayClipInfo] = [:]
    private var packetCount = 0

    public static func open(disc: BlurayDisc, playlist: BlurayPlaylist, winkel: Int = 1) async throws -> BlurayPlaylistDemuxer {
        let d = BlurayPlaylistDemuxer(disc: disc, playlist: playlist, winkel: max(1, min(winkel, playlist.winkel)))
        try await d.setUp()
        return d
    }

    private init(disc: BlurayDisc, playlist: BlurayPlaylist, winkel: Int) {
        self.disc = disc
        self.playlist = playlist
        self.winkel = winkel
    }

    private func setUp() async throws {
        guard !playlist.items.isEmpty else { throw BlurayError.noPlaylist }
        var sum: Nanoseconds = 0
        for i in playlist.items { offsets.append(sum); sum += i.duration }
        info.duration = sum
        info.title = playlist.name
        info.winkel = playlist.winkel
        info.gespielterWinkel = winkel
        let first = try await openItem(0)
        var list = await first.tracks
        let stn = playlist.items[0].streams
        // Reihenfolge und Sprachen wie im STN (so zeigt sie auch der Disc-Player); Rest danach
        list.sort { a, b in
            let ia = stn.firstIndex { UInt64($0.pid) == a.number } ?? Int.max
            let ib = stn.firstIndex { UInt64($0.pid) == b.number } ?? Int.max
            return ia != ib ? ia < ib : a.number < b.number
        }
        for i in list.indices {
            guard let s = stn.first(where: { UInt64($0.pid) == list[i].number }) else { continue }
            if let l = s.language, !l.isEmpty { list[i].language = l }
            // Nicht dekodierbare Tonformate (DTS, TrueHD ohne Kern): Eckdaten aus dem STN statt Platzhalter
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
        let clip = item.clip(winkel: winkel)
        var opts = TransportStreamDemuxer.Options()
        opts.timeZero = Int64(item.inTime) * 2
        opts.timeEnd = Int64(item.outTime) * 2
        for s in item.streams { if let l = s.language { opts.languages[s.pid] = l } }
        if clipInfos[clip] == nil, let ci = try await disc.clipInfo(clip) { clipInfos[clip] = ci }
        if let ci = clipInfos[clip] {
            for (pid, list) in ci.entryPoints { opts.entryPoints[pid] = list.map { ($0.pts, $0.spn * 192) } }
            for s in ci.streams where opts.languages[s.pid] == nil { if let l = s.language { opts.languages[s.pid] = l } }
        }
        return try await TransportStreamDemuxer.open(try disc.streamSource(clip), packetSize: 192, options: opts)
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
}
