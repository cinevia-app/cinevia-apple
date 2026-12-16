import CoreMedia
import CoreVideo
import Foundation
import Halbbildrechnung
import VideoToolbox

/// Zeilensprung-MPEG-2 mit 25 Bildern/s (PAL-DVD) als progressive Bilder (docs/offen.md 0s (1)).
///
/// Ohne diesen Weg bekommt der Renderer die MPEG-2-Bilder komprimiert, dekodiert sie selbst zu 2vuy (4:2:2) und zeigt
/// beide Halbbilder gewebt: echtes 50i kaemmt, und am Mac mit 120 Hz verwarf der Renderer 5 von 25 Bildern je Sekunde.
/// Hier dekodiert eine eigene VTDecompressionSession zu 4:2:0 (420v), die Bilder kommen fertig mit festen Zeiten.
///
/// Je Bild entscheidet die Erkennung (Kammmass wie bei `Telecine`, dazu `progressive_frame` aus dem Strom):
/// - **Film** (beide Halbbilder aus demselben Moment, wie Spielfilme auf PAL-DVD): das Bild bleibt, 25p.
/// - **Video** (jedes Halbbild ein eigener Moment, 50i): je Halbbild ein Ausgabebild, 50p. Verfahren
///   `bewegungsadaptiv` (Standard): ruhige Stellen gewebt (volle Aufloesung), bewegte aus dem eigenen Halbbild
///   gemittelt; `feldverdopplung`: ueberall gemittelt.
/// In den Videomodus geht es nach zwei gekaemmten unter den letzten zwoelf Bildern, zurueck erst nach 50 Bildern
/// (2 s) ohne Kamm, damit die Ausgaberate nicht flattert.
public final class Zeilensprung: ZweiterVideoweg, @unchecked Sendable {
    public enum Verfahren: String, Sendable, Codable, CaseIterable {
        case bewegungsadaptiv, feldverdopplung
    }

    public struct Statistik: Sendable, Codable, Equatable {
        public var verfahren: Verfahren = .bewegungsadaptiv
        /// "film" (25p, gewebt), "video" (50p aus Halbbildern)
        public var modus = "film"
        public var eingereicht = 0
        public var dekodiert = 0
        public var decoderFehler = 0
        public var ausgegeben = 0
        public var bilderFilm = 0
        public var bilderVideo = 0
        /// Eingangsbilder mit deutlichem Kamm bzw. mit progressive_frame im Strom
        public var gekaemmt = 0
        public var progressivMarkiert = 0
        public var wechsel = 0
        /// Halbbildfolge aus dem Strom (top_field_first des letzten Bildes)
        public var obenZuerst: Bool?
        /// Anteil der gemittelten (bewegten) Punkte in den fehlenden Zeilen im Videomodus
        public var bewegtAnteil = 0.0
        public var ausgaberate = 25.0
        public var msJeBild = 0.0
        public var letzterFehler: String?
    }

    public let format: VideoFormat
    public let verfahren: Verfahren
    static let sortiertiefe = 4
    static let maxAusgabe = 16
    static let maxDecodesInArbeit = 8
    /// Bewegungsschwelle (Luma/Chroma, 8 Bit): darunter gilt ein Punkt als ruhig
    static let schwelle = 10

    private let session: VTDecompressionSession
    private let lock = NSLock()
    private let arbeit = DispatchQueue(label: "engine.zeilensprung", qos: .userInitiated)
    private var stat = Statistik()
    private var generation = 0
    private var decodesInArbeit = 0
    private var eingangEnde = false
    private var ausgabe: [CMSampleBuffer] = []
    private var _onOutput: (@Sendable () -> Void)?
    private var msSumme = 0.0
    private var bewegtSumme = 0.0, fehlendSumme = 0.0
    /// Halbbildangaben je PTS (aus dem Strom beim Einreichen)
    private var angaben: [CMTimeValue: Halbbildangabe] = [:]

    // Nur auf `arbeit`
    private struct Bild { let buffer: CVPixelBuffer; let pts: CMTime; let dauer: CMTime; let angabe: Halbbildangabe? }
    private var sortierpuffer: [Bild] = []
    private var letztePTS = CMTime.invalid
    private var vorher: CVPixelBuffer?
    private var kaemme: [Bool] = []
    private var ohneKamm = 0
    private var video = false
    private var pool: CVPixelBufferPool?
    private var formatBeschreibung: CMVideoFormatDescription?

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }

    /// Fuer MPEG-2 mit 25 Bildern/s gedacht (PAL); prueft das nicht selbst.
    public init(format: VideoFormat, verfahren: Verfahren = .bewegungsadaptiv) throws {
        self.format = format
        self.verfahren = verfahren
        stat.verfahren = verfahren
        let attribute: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ]
        var s: VTDecompressionSession?
        let st = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format.formatDescription,
                                              decoderSpecification: nil, imageBufferAttributes: attribute as CFDictionary,
                                              outputCallback: nil, decompressionSessionOut: &s)
        guard st == noErr, let s else { throw GlaettungFehler.decoder(st) }
        session = s
    }

    deinit { invalidate() }

    public func invalidate() {
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
    }

    public var statistik: Statistik {
        lock.withLock {
            var s = stat
            s.msJeBild = stat.dekodiert > 0 ? msSumme / Double(max(1, stat.bilderFilm + stat.bilderVideo)) : 0
            s.bewegtAnteil = fehlendSumme > 0 ? (bewegtSumme / fehlendSumme * 1000).rounded() / 1000 : 0
            return s
        }
    }

    public var isReadyForMoreMediaData: Bool {
        lock.withLock { !eingangEnde && decodesInArbeit < Self.maxDecodesInArbeit && ausgabe.count < Self.maxAusgabe }
    }

    public var isDrained: Bool {
        lock.withLock { eingangEnde && ausgabe.isEmpty && decodesInArbeit == 0 }
    }

    /// Spulen: alles verwerfen; der Modus bleibt (gleicher Film), die Bewegung beginnt ohne Vorbild.
    public func reset() {
        lock.withLock {
            generation += 1
            decodesInArbeit = 0
            ausgabe.removeAll()
            angaben.removeAll()
            eingangEnde = false
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        arbeit.sync {
            sortierpuffer.removeAll(); vorher = nil; letztePTS = .invalid
        }
    }

    // MARK: - Eingang

    public func submit(_ sb: CMSampleBuffer) {
        let versteckt = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let angabe = Self.halbbildangabe(sb)
        let pts = sb.presentationTimeStamp
        let dauer = sb.duration
        let gen = lock.withLock { () -> Int in
            decodesInArbeit += 1
            stat.eingereicht += 1
            if let angabe, pts.isValid { angaben[CMTimeConvertScale(pts, timescale: 90000, method: .roundHalfAwayFromZero).value] = angabe }
            return generation
        }
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.dekodiert(gen: gen, status: status, image: image, pts: pts, dauer: dauer, versteckt: versteckt)
        }
        if st != noErr {
            lock.withLock { decodesInArbeit = max(0, decodesInArbeit - 1); stat.decoderFehler += 1; stat.letzterFehler = "DecodeFrame \(st)" }
        }
    }

    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        arbeit.sync {
            while !sortierpuffer.isEmpty { verarbeite(sortierpuffer.removeFirst()) }
        }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in eingangEnde = true; return _onOutput }
        cb?()
    }

    private func dekodiert(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, dauer: CMTime, versteckt: Bool) {
        let angabe = lock.withLock { () -> Halbbildangabe?? in
            guard gen == generation else { return nil }
            decodesInArbeit = max(0, decodesInArbeit - 1)
            if status != noErr || image == nil {
                if status != kVTVideoDecoderReferenceMissingErr { stat.decoderFehler += 1; stat.letzterFehler = "Decoder-Callback \(status)" }
                return nil
            }
            stat.dekodiert += 1
            return .some(angaben.removeValue(forKey: CMTimeConvertScale(pts, timescale: 90000, method: .roundHalfAwayFromZero).value))
        }
        guard let angabe, let image, !versteckt else { return }
        let d = dauer.isValid && dauer.seconds > 0 ? dauer : CMTime(value: 1, timescale: 25)
        let bild = Bild(buffer: image, pts: pts, dauer: d, angabe: angabe)
        arbeit.async { [weak self] in
            guard let self, self.lock.withLock({ gen == self.generation }) else { return }
            let i = self.sortierpuffer.firstIndex { $0.pts > pts } ?? self.sortierpuffer.endIndex
            self.sortierpuffer.insert(bild, at: i)
            while self.sortierpuffer.count > Self.sortiertiefe { self.verarbeite(self.sortierpuffer.removeFirst()) }
        }
    }

    // MARK: - Erkennung und Ausgabe (auf `arbeit`)

    private func verarbeite(_ b: Bild) {
        if letztePTS.isValid, CMTimeCompare(b.pts, letztePTS) <= 0 { return }
        letztePTS = b.pts
        let t0 = Date()
        let progressiv = b.angabe?.progressiv == true
        var gekaemmt = false
        if !progressiv {
            CVPixelBufferLockBaseAddress(b.buffer, .readOnly)
            if let e = Self.ebene(b.buffer) {
                let stichproben = (e.breite / Telecine.spaltenschritt) * e.hoehe
                // deutlicher Kamm: ueber 1/60 der Stichproben (progressiv etwa 1/140 aus feinen Kanten, gekaemmt 1/23)
                gekaemmt = Telecine.kamm(oben: e, unten: e) * 60 > stichproben
            }
            CVPixelBufferUnlockBaseAddress(b.buffer, .readOnly)
        }
        kaemme.append(gekaemmt)
        if kaemme.count > 12 { kaemme.removeFirst(kaemme.count - 12) }
        ohneKamm = gekaemmt ? 0 : ohneKamm + 1
        let warVideo = video
        if !video, kaemme.filter({ $0 }).count >= 2 { video = true }
        if video, ohneKamm >= 50 { video = false }
        let obenZuerst = b.angabe?.obenZuerst ?? true
        lock.withLock {
            if gekaemmt { stat.gekaemmt += 1 }
            if progressiv { stat.progressivMarkiert += 1 }
            if warVideo != video { stat.wechsel += 1 }
            stat.modus = video ? "video" : "film"
            stat.obenZuerst = b.angabe?.obenZuerst ?? stat.obenZuerst
            stat.ausgaberate = video ? 2 / b.dauer.seconds : 1 / b.dauer.seconds
            if video { stat.bilderVideo += 1 } else { stat.bilderFilm += 1 }
        }
        if video, !progressiv {
            let halb = CMTimeMultiplyByRatio(b.dauer, multiplier: 1, divisor: 2)
            let erstes = obenZuerst ? 0 : 1
            if let a = halbbild(b.buffer, vorher: vorher, paritaet: erstes) { gib(a, pts: b.pts, dauer: halb) }
            if let z = halbbild(b.buffer, vorher: vorher, paritaet: 1 - erstes) { gib(z, pts: CMTimeAdd(b.pts, halb), dauer: halb) }
        } else {
            gib(b.buffer, pts: b.pts, dauer: b.dauer)
        }
        vorher = b.buffer
        lock.withLock { msSumme += Date().timeIntervalSince(t0) * 1000 }
    }

    private static func ebene(_ pb: CVPixelBuffer) -> Telecine.Ebene? {
        guard CVPixelBufferGetPlaneCount(pb) >= 1, let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
        return Telecine.Ebene(basis: UnsafePointer(p.assumingMemoryBound(to: UInt8.self)),
                              zeilenabstand: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                              breite: CVPixelBufferGetWidthOfPlane(pb, 0), hoehe: CVPixelBufferGetHeightOfPlane(pb, 0))
    }

    /// Ein Halbbild als Vollbild in einen Puffer aus dem Pool (alle Ebenen; die Farbebene wechselt bei 4:2:0 im
    /// Zeilensprung ebenfalls zeilenweise das Halbbild)
    private func halbbild(_ bild: CVPixelBuffer, vorher: CVPixelBuffer?, paritaet: Int) -> CVPixelBuffer? {
        if pool == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(bild),
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(bild),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(bild),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 12] as CFDictionary,
                                    attrs as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var ziel: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &ziel)
        guard let ziel, CVPixelBufferGetPlaneCount(ziel) == CVPixelBufferGetPlaneCount(bild) else { return nil }
        let v = verfahren == .bewegungsadaptiv ? vorher : nil
        CVPixelBufferLockBaseAddress(bild, .readOnly)
        if let v { CVPixelBufferLockBaseAddress(v, .readOnly) }
        CVPixelBufferLockBaseAddress(ziel, [])
        defer {
            CVPixelBufferUnlockBaseAddress(ziel, [])
            if let v { CVPixelBufferUnlockBaseAddress(v, .readOnly) }
            CVPixelBufferUnlockBaseAddress(bild, .readOnly)
        }
        var bewegt = 0, fehlend = 0
        for e in 0..<CVPixelBufferGetPlaneCount(ziel) {
            guard let z = CVPixelBufferGetBaseAddressOfPlane(ziel, e), let a = CVPixelBufferGetBaseAddressOfPlane(bild, e) else { return nil }
            let h = CVPixelBufferGetHeightOfPlane(ziel, e)
            let n = min(CVPixelBufferGetBytesPerRowOfPlane(ziel, e), CVPixelBufferGetBytesPerRowOfPlane(bild, e),
                        CVPixelBufferGetWidthOfPlane(ziel, e) * (e == 0 ? 1 : 2))
            let vp = v.flatMap { CVPixelBufferGetBaseAddressOfPlane($0, e) }
            bewegt += Halbbildrechnung.halbbild(
                ziel: z.assumingMemoryBound(to: UInt8.self), zielAbstand: CVPixelBufferGetBytesPerRowOfPlane(ziel, e),
                aktuell: UnsafePointer(a.assumingMemoryBound(to: UInt8.self)), aktuellAbstand: CVPixelBufferGetBytesPerRowOfPlane(bild, e),
                vorher: vp.map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) },
                vorherAbstand: v.map { CVPixelBufferGetBytesPerRowOfPlane($0, e) } ?? 0,
                bytesJeZeile: n, hoehe: h, paritaet: paritaet, schwelle: v == nil ? -1 : Self.schwelle)
            fehlend += n * (h / 2)
        }
        CVBufferPropagateAttachments(bild, ziel)
        CVBufferSetAttachment(ziel, kCVImageBufferFieldCountKey, 1 as CFNumber, .shouldPropagate)
        lock.withLock { bewegtSumme += Double(bewegt); fehlendSumme += Double(fehlend) }
        return ziel
    }

    private func gib(_ pb: CVPixelBuffer, pts: CMTime, dauer: CMTime) {
        if formatBeschreibung == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatBeschreibung!, imageBuffer: pb) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &f)
            formatBeschreibung = f
        }
        guard let fd = formatBeschreibung else { return }
        var timing = CMSampleTimingInfo(duration: dauer, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { lock.withLock { stat.letzterFehler = "CMSampleBufferCreateReadyWithImageBuffer" }; return }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in
            ausgabe.append(sb)
            return _onOutput
        }
        cb?()
    }

    public func dequeue() -> CMSampleBuffer? {
        lock.withLock {
            guard !ausgabe.isEmpty else { return nil }
            stat.ausgegeben += 1
            return ausgabe.removeFirst()
        }
    }

    // MARK: - Angaben aus dem Strom

    /// Aus der Bildkodierungs-Erweiterung (MPEG-2): oberes Halbbild zuerst, Bild progressiv
    public struct Halbbildangabe: Sendable, Equatable {
        public var obenZuerst: Bool
        public var progressiv: Bool
    }

    /// Sucht die Bildkodierungs-Erweiterung (00 00 01 B5, Kennung 8) im Bild
    public static func halbbildangabe(_ daten: [UInt8]) -> Halbbildangabe? {
        var i = 0
        while i + 9 <= daten.count {
            if daten[i] == 0, daten[i + 1] == 0, daten[i + 2] == 1, daten[i + 3] == 0xB5, daten[i + 4] >> 4 == 8 {
                return Halbbildangabe(obenZuerst: daten[i + 7] >> 7 == 1, progressiv: daten[i + 8] >> 7 == 1)
            }
            // Ab dem ersten Slice (00 00 01 01..AF) kommt keine Erweiterung mehr
            if daten[i] == 0, daten[i + 1] == 0, daten[i + 2] == 1, daten[i + 3] >= 0x01, daten[i + 3] <= 0xAF { return nil }
            i += 1
        }
        return nil
    }

    static func halbbildangabe(_ sb: CMSampleBuffer) -> Halbbildangabe? {
        guard let bb = sb.dataBuffer else { return nil }
        let n = min(CMBlockBufferGetDataLength(bb), 512)
        var kopf = [UInt8](repeating: 0, count: n)
        guard CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n, destination: &kopf) == noErr else { return nil }
        return halbbildangabe(kopf)
    }
}
