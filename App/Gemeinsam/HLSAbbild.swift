import FilmhortProtokoll
import Foundation

/// UHD aus Blu-ray-Abbildern ueber HLS (Auftrag Engine 52, Teil 2; Server `hls_abbild`, Auftrag Server 69).
///
/// Die App meldet `img`/`iso` als eigenen Container (die Engine liest Abbilder selbst); dann bietet der Server kein
/// HLS-Remux an. Ist die gewaehlte Fassung ein Abbild mit mehr als 1100 Zeilen (UHD), fragt die App ein zweites Mal mit
/// Faehigkeiten fuer den System-Player: `hls` statt `img`/`iso`, Ton ohne LPCM und DTS (spielt HLS nicht). Bietet der
/// Server fuer dieselbe Datei `art: remux` an, spielt die Engine sie ueber AVPlayer; das Abbild bleibt der Rueckfall.
/// Ausschalten (Vergleich, Messung): `-app.hls_abbild NO` bzw. Einstellung `app.hls_abbild` false.
enum HLSAbbild {
    /// Ab so vielen Zeilen gilt eine Fassung als UHD (Auftrag: "ueber 1100 Zeilen")
    static let zeilenAb = 1100

    /// `bool(forKey:)` statt `as? Bool`: aus dem Startargument `-app.hls_abbild NO` kommt der Text "NO", kein Bool
    /// (bis Engine 53 blieb HLS damit an)
    static var eingeschaltet: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "app.hls_abbild") == nil ? true : d.bool(forKey: "app.hls_abbild")
    }

    /// Kommt die gewaehlte Fassung fuer HLS in Frage? Abbild (Container oder Dateiart) mit UHD
    static func kommtInFrage(_ a: Angebot, datei d: Datei?) -> Bool {
        guard a.protokoll == .range, a.art != .remux else { return false }
        let abbild = [Container.img, .iso].contains(a.container ?? d?.technik.container ?? Container(rawValue: ""))
            || d.map { [DateiArt.img, .iso].contains($0.art) } == true
        guard abbild, let h = d?.technik.video?.hoehe else { return false }
        return h > zeilenAb
    }

    /// Faehigkeiten fuer das zweite Aushandeln
    static func faehigkeiten(_ f: Faehigkeiten) -> Faehigkeiten {
        var g = f
        g.container = f.container.filter { ![Container.img, .iso].contains($0) } + [.hls]
        g.audio = f.audio.filter { ![AudioCodec.pcm, .dts].contains($0) }
        return g
    }

    /// Das Remux-Angebot derselben Datei aus der zweiten Antwort
    static func angebot(_ antwort: AushandelnAntwort, datei: String) -> Angebot? {
        antwort.angebote.first { $0.art == .remux && $0.protokoll == .hls && $0.dateiId == datei }
    }
}
