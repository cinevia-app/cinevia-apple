import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Kompakte Ausgabe der Glaettung (Befund 671e162, testmac: Speicher 1,2-1,35 GB mit Glaettung, 670 MB in der Ruhe).
///
/// hoheQualitaet nimmt und liefert nur `RGhA` (64 Bit Half-Float RGBA, 16,6 MB je 1080p-Bild; spike-7). Bis hierher
/// warteten alle Ausgabebilder in diesem Format: bis zu 16 im Wandler und rund 24 beim Renderer (400 ms bei 59,94), also
/// rund 40 Bilder oder 660 MB nur fuer den Vorlauf. Fuer SDR mit 8 Bit 4:2:0 (die Quelle hat nicht mehr) wandelt diese
/// Stufe jedes Ausgabebild vor der Warteschlange nach `420v` (3,1 MB): dieselben Puffer (Ausgabe 16, Vorlauf 400 ms,
/// 6 Dekodierungen wie 68af257), ein Fuenftel des Speichers. Die RGhA-Puffer gehen sofort an Decoder und Zielpool zurueck.
///
/// HDR und 10 Bit (Auftrag Engine 22, Punkt 3): nach `x420` (10 Bit 4:2:0, 6,2 MB je 1080p-Bild statt 16,6 MB), Matrix,
/// Primaerfarben und Transfer wie die Quelle (PQ bleibt PQ, HLG bleibt HLG), HDR-Angaben (Mastering, CLL) wandern mit;
/// `GLAETTUNG_HDR_KOMPAKT=0` laesst RGhA. Mehr als 10 Bit bleibt RGhA (Dolby Vision glaettet der Wandler nicht). Die Wandlung laeuft ueber
/// `VTPixelTransferSession` (GPU bzw. Skalierer), Matrix, Primaerfarben und Transfer wie die Quelle, also ohne
/// Farbraumwechsel. Zeit je Bild steht in der Diagnose (`kompakt.ms_mittel`); braucht sie im Mittel ueber
/// `grenzeMs` (nach `mindestBilder`) oder scheitert sie, schaltet sie sich fuer diese Wiedergabe ab und es bleibt RGhA.
/// `GLAETTUNG_AUSGABEFORMAT=RGhA` schaltet sie zum Vergleich ganz ab.
final class KompaktAusgabe: @unchecked Sendable {
    static let an = ProcessInfo.processInfo.environment["GLAETTUNG_AUSGABEFORMAT"] != "RGhA"
    static let grenzeMs = 4.0
    static let mindestBilder = 120

    struct Stand: Sendable, Codable, Equatable {
        var aktiv = false
        var format = ""
        var bilder = 0
        var msMittel = 0.0
        var msMax = 0.0
        var fehler = 0
        var wiederverwendet = 0
        /// Warum sie aus ist (HDR, Umgebung, zu langsam, Fehler)
        var grund: String?
    }

    private let lock = NSLock()
    /// Nur um die Wandlung (die Sitzung ist nicht threadfest); nie zusammen mit `lock` gehalten
    private let wandelLock = NSLock()
    /// Unter `wandelLock`; `poolLeeren` setzt eine neue ein (die alte haelt jede je beschriebene Zielflaeche fest)
    private var session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    /// Freie Puffer fluechtig (Auftrag Engine 24, Punkt 3); setzt der Wandler
    var fluechtig: FluechtigePools?
    static let poolName = "kompakt"
    private let zielFormat: OSType
    /// Zielgroesse; ein Puffer im Zielformat mit anderer Groesse wird skaliert (Arbeitsgroesse der Glaettung)
    let breite: Int
    /// Arbeitsgroesse: schaltet sich nicht wegen Langsamkeit ab (siehe `init`)
    let pflicht: Bool
    private let farbe: [CFString: Any]
    private var stand = Stand()
    private var msSumme = 0.0
    /// Letzte Wandlung (ein Quellbild steht beim Wiederholen und Aufholen mehrmals auf dem Raster). Die Quelle bleibt
    /// gehalten, damit ihre Adresse nicht an einen neuen Puffer geht (Vergleich ueber Identitaet).
    private var letzte: (quelle: CVPixelBuffer, ziel: CVPixelBuffer)?

    /// Wofuer gilt die Stufe? nil mit Grund, wenn nicht (dann bleibt RGhA)
    static func grund(fuer format: VideoFormat, quellFormat: OSType) -> String? {
        guard an else { return "GLAETTUNG_AUSGABEFORMAT=RGhA" }
        guard quellFormat == kCVPixelFormatType_64RGBAHalf else { return nil }
        if let b = KompaktEingang.bits(format), b > 10 { return "\(b) Bit (bleibt RGhA)" }
        if KompaktEingang.zehnBit(format), !KompaktEingang.hdrAn { return "HDR/10 Bit (bleibt RGhA, GLAETTUNG_HDR_KOMPAKT=0)" }
        return nil
    }

    /// Zielformat fuer dieses Material: x420 bei HDR und 10 Bit, sonst 420v
    static func zielFormat(fuer format: VideoFormat) -> OSType { KompaktEingang.decoderFormat(fuer: format) }

    /// `pflicht` (Arbeitsgroesse): ohne diese Stufe passten die Zwischenbilder nicht zu den Originalen; sie schaltet sich
    /// deshalb nicht wegen Langsamkeit ab (die Zeit steht in der Diagnose und zaehlt in der laufenden Messung der Zeile
    /// "2160p@…"). Scheitert eine Wandlung, verwirft der Wandler die Zwischenbilder des Paares.
    init?(breite: Int, hoehe: Int, formatDescription: CMFormatDescription,
          zielFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, pflicht: Bool = false) {
        self.pflicht = pflicht
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &s) == noErr, let s else { return nil }
        self.zielFormat = zielFormat
        self.breite = breite
        // Farbangaben wie die Quelle (Formatbeschreibung), sonst BT.709 (HD) bzw. BT.601 (SD); bei 10 Bit mit PQ/HLG
        // ohne Angabe BT.2020
        let ext = CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any] ?? [:]
        let hd = hoehe >= 720
        let tf = ext[kCVImageBufferTransferFunctionKey] as? String
        let hdr = tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) || tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        var f: [CFString: Any] = [:]
        f[kCVImageBufferYCbCrMatrixKey] = ext[kCVImageBufferYCbCrMatrixKey]
            ?? (hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : hd ? kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4)
        f[kCVImageBufferColorPrimariesKey] = ext[kCVImageBufferColorPrimariesKey]
            ?? (hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : hd ? kCVImageBufferColorPrimaries_ITU_R_709_2 : kCVImageBufferColorPrimaries_SMPTE_C)
        f[kCVImageBufferTransferFunctionKey] = ext[kCVImageBufferTransferFunctionKey] ?? kCVImageBufferTransferFunction_ITU_R_709_2
        farbe = f
        Self.farbeSetzen(s, f)
        session = s
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: zielFormat,
            kCVPixelBufferWidthKey as String: breite, kCVPixelBufferHeightKey as String: hoehe,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey as String: true]
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        guard let p else { VTPixelTransferSessionInvalidate(s); return nil }
        pool = p
        stand.aktiv = true
        stand.format = DecoderProbe.fourCC(zielFormat)
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    private static func farbeSetzen(_ s: VTPixelTransferSession, _ f: [CFString: Any]) {
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: f[kCVImageBufferYCbCrMatrixKey] as CFTypeRef?)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: f[kCVImageBufferColorPrimariesKey] as CFTypeRef?)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: f[kCVImageBufferTransferFunctionKey] as CFTypeRef?)
    }

    /// Freie Puffer des Pools abgeben (Leerlauf, Ruhe; `BildratenWandler.poolsLeeren`). Erst eine neue Sitzung, dann der
    /// Pool: eine `VTPixelTransferSession` haelt jede Zielflaeche, die sie je beschrieben hat, bis sie selbst freigegeben
    /// wird (`invalidate` reicht nicht; `SpeicherBereicheTests.transferSessionHaeltZiele`). Ohne neue Sitzung gaebe das
    /// Leeren nichts frei, und neu angelegte Puffer kaemen noch dazu.
    func poolLeeren() {
        var neu: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &neu) == noErr, let neu {
            Self.farbeSetzen(neu, farbe)
            let alt = wandelLock.withLock { () -> VTPixelTransferSession in let a = session; session = neu; return a }
            VTPixelTransferSessionInvalidate(alt)
        }
        lock.withLock { letzte = nil }
        CVPixelBufferPoolFlush(pool, [.excessBuffers])
    }

    var aktiv: Bool { lock.withLock { stand.aktiv } }
    var zustand: Stand {
        lock.withLock {
            var s = stand
            s.msMittel = s.bilder > 0 ? (msSumme / Double(s.bilder) * 100).rounded() / 100 : 0
            s.msMax = (s.msMax * 100).rounded() / 100
            return s
        }
    }

    /// Wandelt ein RGhA-Bild; nil, wenn die Stufe aus ist oder scheitert (dann gilt das Original).
    ///
    /// Die Wandlung (GPU) laeuft ausserhalb der Zustandssperre, nur unter `wandelLock` (die Sitzung ist nicht
    /// threadfest). Befund f657137-2: wer nur nachsehen wollte (ein Bild schon 420v, unter der Sperre des Wandlers),
    /// wartete sonst hinter einer Wandlung, die hinter einem haengenden Prozessor-Aufruf auf die GPU wartete.
    func wandle(_ quelle: CVPixelBuffer) -> CVPixelBuffer? {
        // Schon im Zielformat und in der Zielgroesse (Quellbild mit kompaktem Eingang, Original bei Arbeitsgroesse): ohne Sperre
        if CVPixelBufferGetPixelFormatType(quelle) == zielFormat, CVPixelBufferGetWidth(quelle) == breite { return quelle }
        let weiter = lock.withLock { () -> CVPixelBuffer?? in
            guard stand.aktiv else { return .some(nil) }
            if let l = letzte, l.quelle === quelle { stand.wiederverwendet += 1; return .some(l.ziel) }
            return .none
        }
        if let w = weiter { return w }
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
        // Propagierbare Angaben der Quelle (Feld, Seitenverhaeltnis ...), dann die Farbangaben des Ziels
        CVBufferPropagateAttachments(quelle, z)
        for (k, v) in farbe { CVBufferSetAttachment(z, k, v as CFTypeRef, .shouldPropagate) }
        return lock.withLock { () -> CVPixelBuffer? in
            stand.bilder += 1
            msSumme += ms
            stand.msMax = max(stand.msMax, ms)
            if !pflicht, stand.bilder >= Self.mindestBilder, msSumme / Double(stand.bilder) > Self.grenzeMs {
                stand.aktiv = false
                stand.grund = String(format: "zu langsam: %.1f ms je Bild im Mittel (Grenze %.0f ms)", msSumme / Double(stand.bilder), Self.grenzeMs)
            }
            letzte = (quelle, z)
            return z
        }
    }

    private func scheitern(_ g: String) -> CVPixelBuffer? {
        stand.fehler += 1
        if !pflicht { stand.aktiv = false }
        stand.grund = "Fehler: \(g)"
        return nil
    }

    /// Bytes eines Pixelpuffers (IOSurface, sonst Datenlaenge)
    static func bytes(_ pb: CVPixelBuffer) -> Int {
        if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() { return IOSurfaceGetAllocSize(s) }
        return CVPixelBufferGetDataSize(pb)
    }
}
