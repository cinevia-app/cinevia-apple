import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Kompakter Eingang der Glaettung (Befund 405b2b6, testmac: 864-936 MB mit kompakter Ausgabe, Ziel unter 800 MB).
///
/// hoheQualitaet nimmt nur `RGhA` (16,6 MB je 1080p-Bild). Bis hierher dekodierte der Decoder gleich in dieses Format:
/// jedes Quellbild im Sortierpuffer, in den wartenden Paaren und im Pool des Decoders lag mit 8 Byte je Bildpunkt vor,
/// am Mac rund 12 eindeutige Quellbilder (190 MB) plus der Pool des Decoders, der im Rest ausserhalb der gezaehlten
/// Halter steht. Fuer SDR mit 8 Bit 4:2:0 dekodiert der Decoder jetzt nach `420v` (3,1 MB); erst unmittelbar vor dem
/// Prozessor-Aufruf werden die zwei Bilder des Paares nach RGhA gewandelt. Das Folgebild b ist beim naechsten Paar das
/// Bild a, deshalb merkt sich die Stufe die letzten zwei Wandlungen: eine Wandlung je Quellbild, im Fluss zwei bis drei
/// RGhA-Quellbilder statt rund zwoelf. Quellbilder, die ohne Zwischenbild hinausgehen (Anlauf, Ruhe, Schnitt,
/// Aufholen), bleiben 420v und brauchen keine Wandlung mehr fuer die kompakte Ausgabe.
///
/// HDR und 10 Bit (Auftrag Engine 22, Punkt 3): der Decoder liefert `x420` (10 Bit 4:2:0, 6,2 MB je 1080p-Bild statt
/// 16,6 MB RGhA), die Wandlung nach RGhA behaelt die Kodierung (PQ/HLG bleiben PQ/HLG, nur Matrix BT.2020 nach RGB;
/// `HDRKompaktTests`: Abweichung unter 0,001 gegen die Rechnung aus den 10-Bit-Codes). Mehr als 10 Bit bleibt RGhA.
/// Farbangaben der Quelle bleiben am Puffer (der Prozessor liest sie).
/// Scheitert eine Wandlung, scheitert der Aufruf (Quellbilder statt Zwischenbilder, wie bei einem Prozessorfehler); Fehler
/// und ein Mittel ueber `grenzeMs` stehen mit Grund in der Diagnose. Das Dekoderformat steht mit
/// dem Oeffnen fest, darum gibt es kein Zurueck innerhalb einer Wiedergabe; `GLAETTUNG_EINGANGSFORMAT=RGhA` dekodiert
/// zum Vergleich wieder nach RGhA.
final class KompaktEingang: @unchecked Sendable {
    static let an = ProcessInfo.processInfo.environment["GLAETTUNG_EINGANGSFORMAT"] != "RGhA"
    /// HDR und 10 Bit kompakt (x420); `GLAETTUNG_HDR_KOMPAKT=0` laesst sie zum Vergleich bei RGhA (Eingang und Ausgabe)
    static let hdrAn = ProcessInfo.processInfo.environment["GLAETTUNG_HDR_KOMPAKT"] != "0"
    /// Decoderformat fuer SDR mit 8 Bit
    static let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    /// Decoderformat fuer HDR und 10 Bit
    static let format10 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    /// Bits je Komponente laut Formatbeschreibung (nil: nicht angegeben, gilt als 8 ausser bei HDR)
    static func bits(_ format: VideoFormat) -> Int? {
        (format.extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? NSNumber)?.intValue
    }

    /// 10-Bit-Weg (x420) fuer dieses Material? HDR (PQ, HLG) oder mehr als 8 Bit
    static func zehnBit(_ format: VideoFormat) -> Bool { format.isHDR || (bits(format) ?? 8) > 8 }

    /// Format, in das der Decoder fuer den kompakten Eingang dekodiert
    static func decoderFormat(fuer format: VideoFormat) -> OSType { zehnBit(format) ? format10 : Self.format }
    static let grenzeMs = 4.0

    typealias Stand = KompaktAusgabe.Stand

    private let lock = NSLock()
    /// Nur um die Wandlung (die Sitzung ist nicht threadfest); nie zusammen mit `lock` gehalten
    private let wandelLock = NSLock()
    /// Unter `wandelLock`; `poolLeeren` setzt eine neue ein (die alte haelt jede je beschriebene Zielflaeche fest)
    private var session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    /// Freie Puffer fluechtig (Auftrag Engine 24, Punkt 3); setzt der Wandler
    var fluechtig: FluechtigePools?
    static let poolName = "eingang"
    private var stand = Stand()
    private var msSumme = 0.0
    /// Die letzten zwei Wandlungen (Quelle gehalten, Vergleich ueber Identitaet)
    private var letzte: [(quelle: CVPixelBuffer, ziel: CVPixelBuffer)] = []

    /// nil, wenn der Eingang kompakt sein darf; sonst der Grund (dann dekodiert der Decoder ins Quellformat des Prozessors)
    static func grund(fuer format: VideoFormat, quellFormat: OSType) -> String? {
        guard an else { return "GLAETTUNG_EINGANGSFORMAT=RGhA" }
        guard quellFormat == kCVPixelFormatType_64RGBAHalf else { return "Prozessor nimmt \(DecoderProbe.fourCC(quellFormat))" }
        if let b = bits(format), b > 10 { return "\(b) Bit (bleibt RGhA)" }
        if zehnBit(format), !hdrAn { return "HDR/10 Bit (bleibt RGhA, GLAETTUNG_HDR_KOMPAKT=0)" }
        return nil
    }

    /// Format der Decoderbilder, die diese Stufe wandelt (420v oder x420)
    let quellFormat: OSType
    /// Breite der Prozessorbilder (0: unbekannt)
    private let zielBreite: Int

    /// `zielAttribute`: Quellattribute des Prozessors (RGhA, Groesse); IOSurface und Metal kommen dazu. `quellFormat`:
    /// was der Decoder liefert (`decoderFormat(fuer:)`)
    ///
    /// `skalieren` (Arbeitsgroesse): das Ziel ist kleiner als die Quelle; die Sitzung mittelt beim Verkleinern
    /// (`kVTDownsamplingMode_Average` statt Auslassen), sonst flimmern feine Muster einer 4K-Quelle im 720p-Paar und der
    /// Prozessor sieht Bewegung, wo keine ist.
    init?(zielAttribute: [String: Any], quellFormat: OSType = KompaktEingang.format, skalieren: Bool = false) {
        self.quellFormat = quellFormat
        self.skalieren = skalieren
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &s) == noErr, let s else { return nil }
        if skalieren { Self.mitteln(s) }
        session = s
        var attrs = zielAttribute
        attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
        attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        guard let p else { VTPixelTransferSessionInvalidate(s); return nil }
        pool = p
        zielBreite = (zielAttribute[kCVPixelBufferWidthKey as String] as? NSNumber)?.intValue ?? 0
        stand.aktiv = true
        stand.format = DecoderProbe.fourCC(quellFormat)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    /// Verkleinert die Stufe (Arbeitsgroesse)?
    let skalieren: Bool

    private static func mitteln(_ s: VTPixelTransferSession) {
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    }

    /// Freie Puffer des Pools abgeben (Leerlauf, Ruhe; `BildratenWandler.poolsLeeren`); neue Sitzung zuerst, siehe
    /// `KompaktAusgabe.poolLeeren`. Die gemerkten Wandlungen bleiben (das Folgepaar nutzt b wieder).
    func poolLeeren() {
        var neu: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &neu) == noErr, let neu {
            if skalieren { Self.mitteln(neu) }
            let alt = wandelLock.withLock { () -> VTPixelTransferSession in let a = session; session = neu; return a }
            VTPixelTransferSessionInvalidate(alt)
        }
        CVPixelBufferPoolFlush(pool, [.excessBuffers])
    }

    var zustand: Stand {
        lock.withLock {
            var s = stand
            s.msMittel = s.bilder > 0 ? (msSumme / Double(s.bilder) * 100).rounded() / 100 : 0
            s.msMax = (s.msMax * 100).rounded() / 100
            return s
        }
    }

    /// Nach Reset und Spulen: gemerkte Wandlungen freigeben
    func leeren() { lock.withLock { letzte.removeAll() } }

    /// Bild fuer den Prozessor: 420v bzw. x420 nach RGhA, schon RGhA unveraendert; nil, wenn die Wandlung scheitert.
    ///
    /// Die Wandlung (GPU) laeuft ausserhalb der Zustandssperre, nur unter `wandelLock`. Befund f657137-2 (testmac, 16 s
    /// Hauptthread blockiert): `reset()` nahm die Sperre des Wandlers und wartete in `leeren()` auf diese Sperre, die
    /// ein anderer Thread waehrend einer Wandlung hielt, die hinter einem haengenden Prozessor-Aufruf (6,6 s) auf die
    /// GPU wartete. `leeren()` wartet jetzt nie auf eine Wandlung.
    func fuerProzessor(_ quelle: CVPixelBuffer) -> CVPixelBuffer? {
        if CVPixelBufferGetPixelFormatType(quelle) != quellFormat { return quelle }
        if skalieren, CVPixelBufferGetWidth(quelle) == zielBreite { return quelle }
        let gemerkt = lock.withLock { () -> CVPixelBuffer? in
            guard let l = letzte.first(where: { $0.quelle === quelle }) else { return nil }
            stand.wiederverwendet += 1
            return l.ziel
        }
        if let gemerkt { return gemerkt }
        let z: CVPixelBuffer?
        if let f = fluechtig { z = f.holen(Self.poolName, pool) } else {
            var n: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &n)
            z = n
        }
        guard let z else { return lock.withLock { scheitern("kein Puffer") } }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let st = wandelLock.withLock { VTPixelTransferSessionTransferImage(session, from: quelle, to: z) }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        guard st == noErr else { return lock.withLock { scheitern("VTPixelTransferSessionTransferImage \(st)") } }
        // Farbangaben und uebrige Angaben der Quelle (der Prozessor und die Zielpuffer richten sich danach)
        CVBufferPropagateAttachments(quelle, z)
        return lock.withLock { () -> CVPixelBuffer? in
            stand.bilder += 1
            msSumme += ms
            stand.msMax = max(stand.msMax, ms)
            if stand.bilder >= KompaktAusgabe.mindestBilder, msSumme / Double(stand.bilder) > Self.grenzeMs, stand.grund == nil {
                stand.grund = String(format: "langsam: %.1f ms je Bild im Mittel (Grenze %.0f ms)", msSumme / Double(stand.bilder), Self.grenzeMs)
            }
            letzte.append((quelle, z))
            if letzte.count > 2 { letzte.removeFirst() }
            return z
        }
    }

    private func scheitern(_ g: String) -> CVPixelBuffer? {
        stand.fehler += 1
        stand.grund = "Fehler: \(g)"
        return nil
    }
}
