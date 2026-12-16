import CoreMedia
import CoreVideo
import Foundation

/// Geometrie der Bilder, die in den Renderer gehen (Befund Apple TV 12.11.2026: schwarzer Balken nur links, mit
/// Glaettung, anamorph 720x576 64:45 oder 1080p in Arbeitsgroesse 720p). Der Renderer skaliert nach der
/// Formatbeschreibung des CMSampleBuffers (PAR, saubere Apertur); die Anhaengung des Pixelpuffers steht daneben, weil
/// die Formatbeschreibung aus ihr entsteht. Je Bildart das zuletzt eingereihte Bild und wie oft sich die Geometrie
/// innerhalb der Art geaendert hat.
public struct BildGeometrie: Sendable, Codable, Equatable {
    /// "quelle" (Original aus dem Wandler), "zwischen" (Zwischenbild der Glaettung), "bild" (anderes dekodiertes Bild),
    /// "strom" (komprimiert, der Renderer dekodiert selbst)
    public var art: String
    public var breite: Int
    public var hoehe: Int
    /// PAR der Formatbeschreibung ("64:45"); nil = keine Angabe (quadratisch)
    public var par: String?
    /// PAR der Anhaengung am Pixelpuffer (nur dekodierte Bilder); nil = keine
    public var parBild: String?
    /// Saubere Apertur der Formatbeschreibung ("1920x1080 @ 0,0": Breite x Hoehe @ Versatz waagrecht, senkrecht)
    public var apertur: String?
    /// Saubere Apertur am Pixelpuffer
    public var aperturBild: String?
    /// Anzeigegroesse nach PAR und Apertur (CMVideoFormatDescriptionGetPresentationDimensions): danach legt der
    /// Renderer das Bild mit `resizeAspect` in die Ebene
    public var anzeigeBreite: Double
    public var anzeigeHoehe: Double
    /// Bilder dieser Art seit dem Start der Datei
    public var anzahl: Int = 0
    /// Wie oft sich Groesse, PAR oder Apertur innerhalb der Art geaendert haben (sollte 0 sein)
    public var wechsel: Int = 0

    /// Schluessel der Anhaengung am CMSampleBuffer, mit der der Wandler die Bildart markiert
    nonisolated(unsafe) public static let artSchluessel = "FilmhortBildart" as CFString

    /// Gleiche Geometrie (ohne Zaehler)
    func gleicheForm(_ o: BildGeometrie) -> Bool {
        breite == o.breite && hoehe == o.hoehe && par == o.par && parBild == o.parBild && apertur == o.apertur
            && aperturBild == o.aperturBild
    }

    /// Neue Beobachtung je Art einordnen: Zaehler weiter, Wechsel der Form zaehlen
    static func zaehle(_ neu: BildGeometrie, in liste: inout [String: BildGeometrie]) {
        var g = neu
        if let alt = liste[neu.art] {
            g.anzahl = alt.anzahl + 1
            g.wechsel = alt.wechsel + (alt.gleicheForm(neu) ? 0 : 1)
        } else {
            g.anzahl = 1
        }
        liste[neu.art] = g
    }

    /// Geometrie des gezeigten Bildes (`displayedPixelBuffer`): ohne Formatbeschreibung, die Anzeigegroesse aus den
    /// Anhaengungen des Pixelpuffers (PAR, saubere Apertur) wie `CMVideoFormatDescriptionCreateForImageBuffer` sie uebernimmt
    public static func aus(gezeigt pb: CVPixelBuffer) -> BildGeometrie {
        let breite = CVPixelBufferGetWidth(pb), hoehe = CVPixelBufferGetHeight(pb)
        let parD = CVBufferCopyAttachment(pb, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any]
        let apD = CVBufferCopyAttachment(pb, kCVImageBufferCleanApertureKey, nil) as? [String: Any]
        var w = Double(breite), h = Double(hoehe)
        if let apD, let aw = zahl(apD[kCVImageBufferCleanApertureWidthKey as String]),
           let ah = zahl(apD[kCVImageBufferCleanApertureHeightKey as String]), aw > 0, ah > 0 {
            w = aw; h = ah
        }
        if let parD, let ph = zahl(parD[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String]),
           let pv = zahl(parD[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String]), ph > 0, pv > 0 {
            w = w * ph / pv
        }
        let par = parText(parD, h: kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String,
                          v: kCVImageBufferPixelAspectRatioVerticalSpacingKey as String)
        let ap = aperturText(apD)
        return BildGeometrie(art: "gezeigt", breite: breite, hoehe: hoehe, par: par, parBild: par, apertur: ap, aperturBild: ap,
                             anzeigeBreite: (w * 10).rounded() / 10, anzeigeHoehe: (h * 10).rounded() / 10, anzahl: 1)
    }

    /// Kurzform fuer HUD und Protokoll: "quelle 720x576 PAR 64:45 -> 1024x576"
    public var kurz: String {
        var s = "\(art) \(breite)x\(hoehe)"
        if let par { s += " PAR \(par)" } else if let parBild { s += " PAR(Bild) \(parBild)" }
        if let apertur, apertur != "\(breite)x\(hoehe) @ 0,0" { s += " Apertur \(apertur)" }
        s += " -> \(Int(anzeigeBreite.rounded()))x\(Int(anzeigeHoehe.rounded()))"
        if wechsel > 0 { s += " (\(wechsel) Wechsel)" }
        return s
    }

    public static func aus(_ sb: CMSampleBuffer) -> BildGeometrie? {
        guard let fd = CMSampleBufferGetFormatDescription(sb), CMFormatDescriptionGetMediaType(fd) == kCMMediaType_Video else { return nil }
        let bild = CMSampleBufferGetImageBuffer(sb)
        let art = (CMGetAttachment(sb, key: artSchluessel, attachmentModeOut: nil) as? String) ?? (bild == nil ? "strom" : "bild")
        let breite: Int, hoehe: Int
        if let bild {
            breite = CVPixelBufferGetWidth(bild); hoehe = CVPixelBufferGetHeight(bild)
        } else {
            let d = CMVideoFormatDescriptionGetDimensions(fd)
            breite = Int(d.width); hoehe = Int(d.height)
        }
        let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
        let anzeige = CMVideoFormatDescriptionGetPresentationDimensions(fd, usePixelAspectRatio: true, useCleanAperture: true)
        return BildGeometrie(
            art: art, breite: breite, hoehe: hoehe,
            par: parText(ext[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
                         h: kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String,
                         v: kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String),
            parBild: bild.flatMap { parText(CVBufferCopyAttachment($0, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any],
                                            h: kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String,
                                            v: kCVImageBufferPixelAspectRatioVerticalSpacingKey as String) },
            apertur: aperturText(ext[kCMFormatDescriptionExtension_CleanAperture as String] as? [String: Any]),
            aperturBild: bild.flatMap { aperturText(CVBufferCopyAttachment($0, kCVImageBufferCleanApertureKey, nil) as? [String: Any]) },
            anzeigeBreite: (Double(anzeige.width) * 10).rounded() / 10, anzeigeHoehe: (Double(anzeige.height) * 10).rounded() / 10)
    }

    static func zahl(_ x: Any?) -> Double? {
        if let n = x as? NSNumber { return n.doubleValue }
        if let d = x as? Double { return d }
        if let i = x as? Int { return Double(i) }
        return nil
    }

    static func parText(_ d: [String: Any]?, h: String, v: String) -> String? {
        guard let d, let ph = zahl(d[h]), let pv = zahl(d[v]), ph > 0, pv > 0 else { return nil }
        return "\(Int(ph)):\(Int(pv))"
    }

    /// Breite und Hoehe der Apertur (CMFormatDescription und CVImageBuffer nutzen dieselben Schluesselnamen)
    static func aperturText(_ d: [String: Any]?) -> String? {
        guard let d, let w = zahl(d[kCVImageBufferCleanApertureWidthKey as String]),
              let h = zahl(d[kCVImageBufferCleanApertureHeightKey as String]) else { return nil }
        let x = zahl(d[kCVImageBufferCleanApertureHorizontalOffsetKey as String]) ?? 0
        let y = zahl(d[kCVImageBufferCleanApertureVerticalOffsetKey as String]) ?? 0
        func f(_ z: Double) -> String { z == z.rounded() ? String(Int(z)) : String(format: "%.1f", z) }
        return "\(f(w))x\(f(h)) @ \(f(x)),\(f(y))"
    }

    /// Geometrie des Originals auf ein Ausgabebild uebertragen (Zwischenbild nach Prozessor und Ausgabestufe): PAR
    /// immer wie das Original (auch "keins"), die saubere Apertur nur bei gleicher Pixelgroesse, sonst keine (eine
    /// Apertur in Pixeln einer anderen Groesse verschiebt oder beschneidet das Bild). Nicht dem Weiterreichen der
    /// Anhaengungen ueberlassen: was der Prozessor mit den Anhaengungen seines Ziels macht, ist nicht zugesagt.
    public static func uebertragen(von original: CVPixelBuffer, auf ziel: CVPixelBuffer) {
        guard original !== ziel else { return }
        if let par = CVBufferCopyAttachment(original, kCVImageBufferPixelAspectRatioKey, nil) {
            CVBufferSetAttachment(ziel, kCVImageBufferPixelAspectRatioKey, par, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(ziel, kCVImageBufferPixelAspectRatioKey)
        }
        let gleicheGroesse = CVPixelBufferGetWidth(original) == CVPixelBufferGetWidth(ziel)
            && CVPixelBufferGetHeight(original) == CVPixelBufferGetHeight(ziel)
        if gleicheGroesse, let ap = CVBufferCopyAttachment(original, kCVImageBufferCleanApertureKey, nil) {
            CVBufferSetAttachment(ziel, kCVImageBufferCleanApertureKey, ap, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(ziel, kCVImageBufferCleanApertureKey)
        }
    }
}
