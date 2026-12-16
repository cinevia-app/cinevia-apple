import AVFoundation
import Foundation

/// Zweiter Wiedergabeweg ueber AVPlayer/HLS (Auftrag Engine 52, Teil 2): UHD aus Blu-ray-Abbildern, die der Server als
/// fMP4-HLS umpackt (`hls_abbild`). Das Geraet muss dann nur noch dekodieren; Demux und Puffern macht das System.
/// Gehoert der `PlaybackEngine` (dort die Anbindung an Zustand, Takt, Spuren und Rueckfall auf die eigene Engine).
@MainActor
final class HLSWeg {
    /// Woher und wohin: HLS-Adresse am Server, Rueckfall (Abbild fuer die eigene Engine) mit allem, was `open` braucht
    struct Ziel {
        var hls: URL
        var rueckfall: URL
        var kopf: [String: String]
        var sitzung: URLSession?
        var playlist: String?
        var audioOffset: Double
        var subtitleOffset: Double
        var anzeige: (breite: Int, hoehe: Int)?
        /// Begleitton (Auftrag Engine 54): Tondateien fuer den Rueckfall auf die eigene Engine; ihre Sprachen kommen im
        /// HLS als Renditions aus der Tondatei (der Server legt sie in `hls_abbild`/`hls_remux` dazu)
        var begleitton: [BegleittonSpur] = []
        /// Sprachen (dreistellig wie die Spuren, "ger") mit Begleitton
        var begleittonSprachen: Set<String> {
            Set(begleitton.compactMap { $0.sprache.map(Sprachkuerzel.dreistellig) })
        }
    }

    let ziel: Ziel
    let vermittler: HLSVermittler
    let spieler: AVPlayer
    let item: AVPlayerItem
    /// Spurnummern der Tonspuren dieses Wegs (fest ab `tonBasis`, Reihenfolge der HLS-Renditions)
    static let tonBasis: UInt64 = 0x4801
    private(set) var tonOptionen: [UInt64: AVMediaSelectionOption] = [:]
    /// Renditions in einer Sprache mit Begleitton (HLS kennt kein DTS: dort kommt der Ton nur aus der Tondatei)
    private(set) var begleittonOptionen: Set<UInt64> = []
    /// Gewaehlte Rendition ist Begleitton (Tonweg `begleitton_hls`)
    var tonIstBegleitton: Bool { gewaehlterTon().map(begleittonOptionen.contains) ?? false }
    var zeitBeobachter: Any?
    var endeBeobachter: [NSObjectProtocol] = []
    /// Eigener Demuxer des Abbilds nur fuer Kapitel, Dauer und Videoformat (Anzeigemodus), nicht zum Abspielen
    var info: (any MediaDemuxer)?
    /// Erste Spielposition (Weiterschauen), gilt beim ersten `bereit`
    var ab: Double?
    /// Stocker des Systems (`timeControlStatus` wartet waehrend des Spielens) fuer die Messwerte
    var wartetSeit: Double?

    init(_ ziel: Ziel, vermittler: HLSVermittler) {
        self.ziel = ziel
        self.vermittler = vermittler
        let asset = AVURLAsset(url: vermittler.lokal(ziel.hls))
        item = AVPlayerItem(asset: asset)
        // Vorlauf: das System entscheidet; 0 = automatisch. UHD-Segmente sind gross, 30 s Vorrat genuegen
        item.preferredForwardBufferDuration = 30
        spieler = AVPlayer(playerItem: item)
        spieler.automaticallyWaitsToMinimizeStalling = true
        #if os(iOS) || os(tvOS)
        spieler.allowsExternalPlayback = false
        #endif
    }

    func beenden() {
        if let z = zeitBeobachter { spieler.removeTimeObserver(z) }
        zeitBeobachter = nil
        for b in endeBeobachter { NotificationCenter.default.removeObserver(b) }
        endeBeobachter = []
        spieler.pause()
        spieler.replaceCurrentItem(with: nil)
        vermittler.beenden()
    }

    /// Wartet, bis das Item spielbereit ist; Fehler oder Zeitgrenze werfen (dann Rueckfall)
    func bereit(grenze: Double = 20) async throws {
        let beginn = ProcessInfo.processInfo.systemUptime
        while true {
            switch item.status {
            case .readyToPlay: return
            case .failed: throw HLSFehler.item(item.error.map { "\($0)" } ?? "unbekannt")
            default: break
            }
            if ProcessInfo.processInfo.systemUptime - beginn > grenze { throw HLSFehler.zeitgrenze(grenze) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Tonspuren aus der Auswahlgruppe des Systems als Spuren der Engine
    func tonSpuren() async -> [TrackSummary] {
        guard let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return [] }
        var out: [TrackSummary] = []
        tonOptionen = [:]
        begleittonOptionen = []
        for (i, o) in g.options.enumerated() {
            let n = Self.tonBasis + UInt64(i)
            tonOptionen[n] = o
            let sprache = Sprachkuerzel.dreistellig(o.extendedLanguageTag ?? o.locale?.identifier ?? "und")
            let begleitton = ziel.begleittonSprachen.contains(sprache)
            out.append(TrackSummary(number: n, kind: "audio", codec: begleitton ? "E-AC-3" : "HLS", language: sprache,
                                    name: o.displayName, isDefault: g.defaultOption == o, isPlayable: true,
                                    detail: o.displayName + (begleitton ? " (HLS) · Begleitton" : " (HLS)")))
            if begleitton { begleittonOptionen.insert(n); out[out.count - 1].isBegleitton = true }
        }
        return out
    }

    func tonWaehlen(_ n: UInt64) async {
        guard let o = tonOptionen[n], let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
        item.select(o, in: g)
    }

    /// Untertitel des HLS ausschalten: die App zeigt die des Servers selbst (Bilder und Dateien, wie bei der eigenen Engine)
    func untertitelAus() async {
        if let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) { item.select(nil, in: g) }
    }

    func gewaehlterTon() -> UInt64? {
        guard let g = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
              let o = item.currentMediaSelection.selectedMediaOption(in: g) else { return nil }
        return tonOptionen.first { $0.value == o }?.key
    }

    /// Zugriffsprotokoll des Systems (letzter Eintrag): Bitrate, Stocker, verworfene Bilder; Vorrat aus den geladenen Zeiten
    struct Protokoll {
        var beobachtetMbit: Double?
        var angezeigtMbit: Double?
        var stocker = 0
        var verworfen = 0
        var bytes: Int64 = 0
        var vorratS: Double?
        var segmente = 0
    }

    func protokoll() -> Protokoll {
        var p = Protokoll()
        if let e = item.accessLog()?.events {
            p.stocker = e.reduce(0) { $0 + max(0, $1.numberOfStalls) }
            p.verworfen = e.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }
            p.bytes = e.reduce(0) { $0 + max(0, $1.numberOfBytesTransferred) }
            p.segmente = e.reduce(0) { $0 + max(0, $1.numberOfMediaRequests) }
            if let l = e.last {
                if l.observedBitrate > 0 { p.beobachtetMbit = l.observedBitrate / 1e6 }
                if l.indicatedBitrate > 0 { p.angezeigtMbit = l.indicatedBitrate / 1e6 }
            }
        }
        let jetzt = item.currentTime().seconds
        if jetzt.isFinite, let r = item.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(item.currentTime()) }) {
            p.vorratS = r.end.seconds - jetzt
        }
        return p
    }

    var beschreibung: String {
        let p = protokoll()
        var t = "HLS ueber 127.0.0.1:\(vermittler.port) -> \(ziel.hls.host ?? "?")"
        if let b = p.angezeigtMbit { t += String(format: ", Rendition %.1f Mbit/s", b) }
        if let b = p.beobachtetMbit { t += String(format: ", Netz %.1f Mbit/s", b) }
        t += ", Stocker \(p.stocker), verworfen \(p.verworfen), Anfragen \(vermittler.anfragen) (Fehler \(vermittler.fehler))"
        return t
    }
}

enum HLSFehler: Error, CustomStringConvertible {
    case item(String)
    case zeitgrenze(Double)
    var description: String {
        switch self {
        case .item(let t): "HLS: \(t)"
        case .zeitgrenze(let s): String(format: "HLS: nach %.0f s nicht spielbereit", s)
        }
    }
}

/// Sprachangabe des Systems ("de", "de-DE", "deu") als dreistelliges Kuerzel wie die Spuren der Engine ("ger")
enum Sprachkuerzel {
    static func dreistellig(_ s: String) -> String {
        let basis = s.split(separator: "-").first.map(String.init)?.lowercased() ?? s
        if basis.count == 3 { return basis == "deu" ? "ger" : basis == "fra" ? "fre" : basis }
        let tabelle = ["de": "ger", "en": "eng", "fr": "fre", "es": "spa", "it": "ita", "ja": "jpn", "nl": "dut", "pt": "por",
                       "ru": "rus", "pl": "pol", "cs": "cze", "da": "dan", "sv": "swe", "no": "nor", "nb": "nor", "fi": "fin",
                       "tr": "tur", "zh": "chi", "ko": "kor", "hu": "hun", "el": "gre", "he": "heb", "ar": "ara"]
        return tabelle[basis] ?? basis
    }
}
