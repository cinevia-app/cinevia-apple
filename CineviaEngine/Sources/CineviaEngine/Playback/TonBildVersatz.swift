import Accelerate
import Foundation

/// Ton-Bild-Versatz des Begleittons messen (Auftrag Engine 54, Punkt 5).
///
/// Die Originalspur der Disc (DTS) liegt im selben Transportstrom wie das Bild und traegt dieselbe Uhr: ihre Zeitstempel
/// sind per Definition lippensynchron. Der Begleitton ist aus ihr umgerechnet. Die Engine dekodiert an der Messstelle
/// beide (DTS ueber den eigenen Kern-Decoder, E-AC-3 ueber AudioToolbox), legt die Abtastwerte nach ihren Zeitstempeln
/// so, wie die Engine sie dem Renderer gibt (Encoder-Verzoegerung abgezogen), auf eine Zeitachse und sucht den Versatz
/// per Kreuzkorrelation. Positiv heisst: der Begleitton erklingt spaeter als das Bild.
///
/// Der geschaetzte Praediktor des DTS-Kerns (6 dB Fehlerabstand) stoert die Korrelation nicht: die Spitze steht weit
/// ueber dem Rest (`guete`, normierte Korrelation 0 bis 1).
public struct TonBildVersatzMessung: Sendable, Codable, Equatable {
    /// Stelle der Messung (Sekunden der Playlist)
    public var position: Double
    /// Versatz in ms (positiv = Ton spaeter als das Bild); nil, wenn nicht messbar
    public var versatzMs: Double?
    /// Normierte Korrelation an der Spitze (0 bis 1); unter 0,3 gilt die Messung als unsicher
    public var guete: Double?
    /// `begleitton_gegen_original`, `selber_strom` (Ton aus der Datei des Bildes: kein Versatz moeglich),
    /// `ohne_bezug` (keine Originalspur), `fehler`
    public var methode: String
    public var fehler: String?

    public init(position: Double, versatzMs: Double? = nil, guete: Double? = nil, methode: String, fehler: String? = nil) {
        self.position = position; self.versatzMs = versatzMs; self.guete = guete; self.methode = methode; self.fehler = fehler
    }

    /// Ziel des Auftrags: hoechstens 20 ms
    public static let grenzeMs = 20.0
    public static let mindestGuete = 0.3

    /// Messung taugt und haelt die Grenze (nil: nicht anwendbar, etwa Ton aus derselben Datei)
    public var imZiel: Bool? {
        guard methode == "begleitton_gegen_original" else { return methode == "fehler" ? false : nil }
        guard let v = versatzMs, let g = guete, g >= Self.mindestGuete else { return false }
        return abs(v) <= Self.grenzeMs
    }
}

enum TonBildVersatz {
    /// Versatz von `b` gegen `o` (beide mono, gleiche Rate, gleicher Anfang): Lag in Abtastwerten, um den `b` spaeter
    /// liegt, mit normierter Korrelation. Erst grob auf 1/6 der Rate (Mittel aus 6), dann fein an der Spitze.
    static func versatz(begleitton b: [Float], original o: [Float], rate: Double, maxMs: Double = 250,
                        fenster: Range<Int>? = nil) -> (lag: Double, guete: Double)? {
        let n = min(b.count, o.count)
        let maxLag = Int(rate * maxMs / 1000)
        // Fenster im Original; mit Rand fuer die Lags in beide Richtungen
        let f = fenster ?? (maxLag..<(n - maxLag))
        guard f.lowerBound >= maxLag, f.upperBound <= n - maxLag, f.count > Int(rate / 4) else { return nil }
        let teiler = 6
        func grob(_ x: [Float]) -> [Float] {
            var y = [Float](repeating: 0, count: x.count / teiler)
            for i in y.indices { var s: Float = 0; for k in 0..<teiler { s += x[i * teiler + k] }; y[i] = s / Float(teiler) }
            return y
        }
        let og = grob(o), bg = grob(b)
        let fg = (f.lowerBound / teiler)..<(f.upperBound / teiler)
        let lg = maxLag / teiler
        func korrelation(_ a: [Float], _ c: [Float], _ fen: Range<Int>, _ lag: Int) -> Double {
            var dot: Float = 0, ea: Float = 0, ec: Float = 0
            a.withUnsafeBufferPointer { pa in
                c.withUnsafeBufferPointer { pc in
                    let pA = pa.baseAddress! + fen.lowerBound, pC = pc.baseAddress! + fen.lowerBound + lag
                    vDSP_dotpr(pA, 1, pC, 1, &dot, vDSP_Length(fen.count))
                    vDSP_svesq(pA, 1, &ea, vDSP_Length(fen.count))
                    vDSP_svesq(pC, 1, &ec, vDSP_Length(fen.count))
                }
            }
            let nenner = sqrt(Double(ea) * Double(ec))
            return nenner > 0 ? Double(dot) / nenner : 0
        }
        var werte: [(lag: Int, k: Double)] = []
        for lag in -lg...lg { werte.append((lag, korrelation(og, bg, fg, lag))) }
        guard let hoechste = werte.map(\.k).max(), hoechste > 0 else { return nil }
        // Periodischer Ton (Testsignale aus Sinustoenen) hat mehrere gleich hohe Spitzen: die naechste an 0 nehmen
        let beste = werte.filter { $0.k >= hoechste * 0.98 }.min { abs($0.lag) < abs($1.lag) }!
        // Fein: volle Rate um die grobe Spitze, dann Parabel durch die drei besten
        let mitte = beste.lag * teiler
        var fein: [(Int, Double)] = []
        for lag in max(-maxLag, mitte - teiler - 1)...min(maxLag, mitte + teiler + 1) {
            fein.append((lag, korrelation(o, b, f, lag)))
        }
        guard let i = fein.indices.max(by: { fein[$0].1 < fein[$1].1 }) else { return nil }
        var lag = Double(fein[i].0)
        if i > 0, i < fein.count - 1 {
            let (y0, y1, y2) = (fein[i - 1].1, fein[i].1, fein[i + 1].1)
            let d = y0 - 2 * y1 + y2
            if d < 0 { lag += 0.5 * (y0 - y2) / d }
        }
        return (lag, fein[i].1)
    }

    /// Pakete einer Spur dekodieren und mono nach ihren Zeitstempeln auf eine Zeitachse ab `t0` legen
    final class Spur {
        let track: MediaTrack
        let rate: Double
        let t0: Nanoseconds
        var mono: [Float]
        private var decoder: (any AudioPacketDecoder)?
        private var kanaele = 0
        private(set) var pakete = 0
        private var naechster: Int?

        init(track: MediaTrack, rate: Double, t0: Nanoseconds, dauer: Double) {
            self.track = track
            self.rate = rate
            self.t0 = t0
            mono = [Float](repeating: 0, count: Int(rate * dauer))
        }

        func nimm(_ p: MediaPacket) throws {
            if decoder == nil {
                let f = try AudioFormatFactory.make(for: track, firstFrame: p.frames.first, ac3SelbstDekodieren: true)
                guard let make = f.makeDecoder else { throw BegleittonAusfall(grund: "\(track.codecID) nicht dekodierbar") }
                decoder = make()
                kanaele = max(1, f.channels)
            }
            let pcm = decoder!.decode(p.frames)
            guard !pcm.isEmpty else { return }
            pakete += 1
            var start = Int((Double(p.timestamp - t0) / 1e9 * rate).rounded())
            // Wie `TonAnschluss` in der Wiedergabe: Matroska rundet auf 1 ms (DTS-Rahmen 10,67 ms); bis 2 ms an das Ende
            // des vorigen Pakets anschliessen, sonst zitterte die Zeitachse und die Korrelation verschmierte
            if let n = naechster, abs(start - n) <= Int(rate * 0.002) { start = n }
            let rahmenZahl = pcm.count / 4 / kanaele
            naechster = start + rahmenZahl
            pcm.withUnsafeBytes { roh in
                let w = roh.bindMemory(to: Float.self)
                let rahmen = w.count / kanaele
                for i in 0..<rahmen {
                    let z = start + i
                    guard z >= 0, z < mono.count else { continue }
                    var s: Float = 0
                    for k in 0..<kanaele { s += w[i * kanaele + k] }
                    mono[z] = s
                }
            }
        }
    }

    /// Misst an `ab` (Sekunden): liest `dauer` Sekunden Bildstrom samt Originalspur und Begleitton aus `d` (eigener
    /// Demuxer, nicht der der Wiedergabe), dekodiert beide und korreliert in der Mitte (Anfang: Decoder schwingen ein).
    static func messen(_ d: BegleittonDemuxer, begleitton: MediaTrack, original: MediaTrack, ab: Double,
                       dauer: Double = 4) async throws -> TonBildVersatzMessung {
        let rate = original.audio?.samplingFrequency ?? 48000
        await d.waehleTon(begleitton.number)
        let ziel = Nanoseconds.from(seconds: max(0, ab))
        let gelandet = try await d.seek(to: ziel, track: nil)
        // Zeitachse ab der Landestelle (davor fehlt das Original), Rand von 1 s fuer Einschwingen und Lags
        let t0 = gelandet
        let b = Spur(track: begleitton, rate: rate, t0: t0, dauer: dauer + 1)
        let o = Spur(track: original, rate: rate, t0: t0, dauer: dauer + 1)
        let ende = t0 + Nanoseconds.from(seconds: dauer + 1)
        var bildEnde = false, tonEnde = false
        while !(bildEnde && tonEnde) {
            guard let p = try await d.nextPacket() else { break }
            if p.track == begleitton.number {
                if p.timestamp >= ende { tonEnde = true; continue }
                try b.nimm(p)
            } else if p.track == original.number {
                if p.timestamp >= ende { bildEnde = true; continue }
                try o.nimm(p)
            } else if p.timestamp >= ende + 2_000_000_000 {
                break
            }
            if let a = await d.ausfall { throw a }
        }
        let pos = gelandet.seconds
        guard b.pakete > 10, o.pakete > 10 else {
            return TonBildVersatzMessung(position: pos, methode: "fehler",
                                         fehler: "zu wenig Ton (Begleitton \(b.pakete), Original \(o.pakete) Pakete)")
        }
        let rand = Int(rate * 0.75)
        let fenster = rand..<(Int(rate * (dauer + 1)) - Int(rate * 0.25))
        guard let r = versatz(begleitton: b.mono, original: o.mono, rate: rate, maxMs: 250, fenster: fenster) else {
            return TonBildVersatzMessung(position: pos, methode: "fehler", fehler: "keine Korrelation")
        }
        return TonBildVersatzMessung(position: pos, versatzMs: (r.lag / rate * 1000 * 100).rounded() / 100,
                                     guete: (r.guete * 1000).rounded() / 1000, methode: "begleitton_gegen_original")
    }
}

extension PlaybackEngine {
    /// Ton-Bild-Versatz an der Stelle `bei` (Sekunden, sonst die aktuelle) messen, ohne die Wiedergabe zu stoeren: eigener
    /// Demuxer fuer Abbild und Tondatei (liest rund 4 s Bildstrom; nur fuer Messlaeufe). Im HLS-Weg misst sie die Tondatei,
    /// aus der der Server die Renditions packt, gegen das Original im Abbild.
    public func tonBildVersatzMessen(bei: Double? = nil) async -> TonBildVersatzMessung {
        let pos = bei ?? currentTime
        let weg = tonweg
        guard weg == .begleittonEigene || weg == .begleittonHLS else {
            return TonBildVersatzMessung(position: pos, methode: weg == .ohne ? "ohne_ton" : "selber_strom")
        }
        // Gewaehlte Begleitton-Spur und ihre Quelle: eigene Engine aus den Spuren, HLS nach der Sprache der Rendition
        let oeffnen: @Sendable () async throws -> any MediaDemuxer
        let spuren: [BegleittonSpur], kopf: [String: String], sitzung: URLSession?
        var sprache: String?
        if let h = hls {
            let z = h.ziel
            spuren = z.begleitton; kopf = z.kopf; sitzung = z.sitzung
            oeffnen = { try await MediaOpener.open(url: z.rueckfall, headers: z.kopf, session: z.sitzung, playlist: z.playlist) }
            sprache = tracks.first { $0.number == selectedAudioTrack }?.language
        } else {
            guard let a = begleittonAngebot, let neu = winkelOeffnen else {
                return TonBildVersatzMessung(position: pos, methode: "fehler", fehler: "kein Begleitton-Angebot")
            }
            spuren = a.spuren; kopf = a.kopf; sitzung = a.sitzung
            let w = winkel
            oeffnen = { try await neu(w) }
        }
        let gewaehlt = selectedAudioTrack
        do {
            let d = try await BegleittonDemuxer.open(haupt: try await oeffnen(), spuren: spuren, headers: kopf, session: sitzung)
            let alle = await d.tracks
            let b: MediaTrack? = if let sprache {
                alle.first { $0.begleitton && AudioTrackChoice.languageCode(of: $0) == AudioTrackChoice.languageCode(sprache) }
            } else {
                alle.first { $0.number == gewaehlt && $0.begleitton }
            }
            guard let b else { return TonBildVersatzMessung(position: pos, methode: "fehler", fehler: "Begleitton-Spur nicht gefunden") }
            guard let q = b.abgeleitetVon, let o = alle.first(where: { $0.number == q }), AudioTrackChoice.isPlayable(o) else {
                return TonBildVersatzMessung(position: pos, methode: "ohne_bezug")
            }
            return try await TonBildVersatz.messen(d, begleitton: b, original: o, ab: pos)
        } catch {
            return TonBildVersatzMessung(position: pos, methode: "fehler", fehler: "\(error)")
        }
    }

    /// Abstand zwischen erstem Tonpaket und erstem sichtbaren Bild nach dem letzten Aufsetzen (ms, positiv = Ton beginnt
    /// spaeter); Zeitstempel so, wie die Engine sie den Renderern gibt (mit Tonversatz der Fassung)
    public var tonStartAbstandMs: Double? {
        guard let s = feeder?.snapshot, let a = s.firstAudioPTS, let b = s.erstesSichtbar else { return nil }
        return ((a.seconds - b.pts) * 1000 * 10).rounded() / 10
    }

    /// Grenzen der Clips einer Blu-ray-Playlist (Sekunden, ohne die 0): dort wechselt der Strom, der Messlauf misst den
    /// Versatz auch dort
    public var clipGrenzen: [Double] {
        get async {
            let d: (any MediaDemuxer)? = if let b = demuxer as? BegleittonDemuxer { b.haupt } else { demuxer }
            guard let p = d as? BlurayPlaylistDemuxer else { return [] }
            var summe: Nanoseconds = 0, out: [Double] = []
            for i in p.playlist.items.dropLast() { summe += i.duration; out.append(summe.seconds) }
            return out
        }
    }
}
