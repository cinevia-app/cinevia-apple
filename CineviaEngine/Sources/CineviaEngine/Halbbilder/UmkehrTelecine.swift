import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Gemeinsame Form der zweiten Videowege (Glaettung, Telecine-Umkehr): komprimierte Bilder hinein, unkomprimierte mit
/// eigenen Zeiten heraus. Der Feeder spricht beide gleich an.
public protocol ZweiterVideoweg: AnyObject, Sendable {
    var onOutput: (@Sendable () -> Void)? { get set }
    var isReadyForMoreMediaData: Bool { get }
    var isDrained: Bool { get }
    func submit(_ sb: CMSampleBuffer)
    func finish()
    func dequeue() -> CMSampleBuffer?
    /// PTS des naechsten Ausgabebilds ohne Abholen; nil: keins bereit oder der Weg nennt es nicht (keine Vorlaufgrenze)
    var naechstePTS: CMTime? { get }
    /// Der Weg wird noch eingerichtet (`WandlerZusage`): kein Preroll, auch wenn die Warteschlange des Feeders voll ist
    var wartetAufEinrichtung: Bool { get }
    /// Vorlauf beim Renderer in Sekunden (nur mit `naechstePTS`); der Wandler rechnet ihn nach Bildgroesse (Engine 33)
    var vorlaufS: Double { get }
}

public extension ZweiterVideoweg {
    var naechstePTS: CMTime? { nil }
    var wartetAufEinrichtung: Bool { false }
    var vorlaufS: Double { Feeder.wandlerVorlaufS }
}

extension BildratenWandler: ZweiterVideoweg {}

/// Hard-Telecine als 24p (siehe `Telecine`): eigene VTDecompressionSession (8 Bit 4:2:0), Bilder nach PTS sortiert,
/// je Bild Halbbildabgleich mit Vorgaenger und Nachfolger, je fuenf Bilder ein Doppelbild weg, Ausgabe im 24p-Raster ab
/// dem ersten Bild des Zyklus. Nicht eingerastet (Video, Standbild am Anfang, Schnitt) laufen die Bilder unveraendert
/// mit ihren Zeiten durch.
public final class UmkehrTelecine: ZweiterVideoweg, @unchecked Sendable {
    public struct Statistik: Sendable, Codable, Equatable {
        public var eingereicht = 0
        public var dekodiert = 0
        public var decoderFehler = 0
        public var abgeglichen = 0
        /// Bilder mit dem unteren Halbbild eines Nachbarn (vorheriges bzw. naechstes)
        public var gewebtVorheriges = 0
        public var gewebtNaechstes = 0
        public var weggelassen = 0
        public var ausgegeben = 0
        public var zyklen = 0
        public var telecineZyklen = 0
        public var eingerastet = false
        public var msJeBild = 0.0
        public var letzterFehler: String?
    }

    public let format: VideoFormat
    public static let filmDauer = CMTime(value: 1001, timescale: 24000)
    public static let videoDauer = CMTime(value: 1001, timescale: 30000)
    static let sortiertiefe = 4
    static let maxAusgabe = 12
    static let maxDecodesInArbeit = 8

    private let session: VTDecompressionSession
    private let lock = NSLock()
    private let arbeit = DispatchQueue(label: "engine.telecine", qos: .userInitiated)
    private var stat = Statistik()
    private var generation = 0
    private var decodesInArbeit = 0
    private var eingangEnde = false
    private var ausgabe: [CMSampleBuffer] = []
    private var _onOutput: (@Sendable () -> Void)?
    private var msSumme = 0.0

    // Nur auf `arbeit`
    private struct Bild { let buffer: CVPixelBuffer; let pts: CMTime }
    private struct Abgeglichen { let oben: CVPixelBuffer; let unten: CVPixelBuffer; let pts: CMTime; let differenz: Int; let kamm: Bool }
    private var sortierpuffer: [Bild] = []
    private var fenster: [Bild] = []
    private var anfangVerarbeitet = false
    private var letztePTS = CMTime.invalid
    private var zyklus: [Abgeglichen] = []
    private var letztes: (oben: CVPixelBuffer, unten: CVPixelBuffer)?
    private var erkennung = Telecine.Erkennung()
    private var pool: CVPixelBufferPool?
    private var formatBeschreibung: CMVideoFormatDescription?

    public var onOutput: (@Sendable () -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }

    /// Nur fuer MPEG-2 mit 29,97 Bildern/s gedacht; prueft das nicht selbst.
    public init(format: VideoFormat) throws {
        self.format = format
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
            s.msJeBild = stat.abgeglichen > 0 ? msSumme / Double(stat.abgeglichen) : 0
            return s
        }
    }

    public var isReadyForMoreMediaData: Bool {
        lock.withLock { !eingangEnde && decodesInArbeit < Self.maxDecodesInArbeit && ausgabe.count < Self.maxAusgabe }
    }

    public var isDrained: Bool {
        lock.withLock { eingangEnde && ausgabe.isEmpty && decodesInArbeit == 0 }
    }

    /// Spulen: alles verwerfen; die Erkennung rastet neu ein (zwei Zyklen, etwa ein Drittel Sekunde mit 29,97).
    public func reset() {
        lock.withLock {
            generation += 1
            decodesInArbeit = 0
            ausgabe.removeAll()
            eingangEnde = false
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        arbeit.sync {
            sortierpuffer.removeAll(); fenster.removeAll(); zyklus.removeAll(); letztes = nil
            anfangVerarbeitet = false; letztePTS = .invalid
            erkennung.zuruecksetzen()
            lock.withLock { stat.eingerastet = false }
        }
    }

    // MARK: - Eingang

    public func submit(_ sb: CMSampleBuffer) {
        let versteckt = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?
            .first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
        let gen = lock.withLock { decodesInArbeit += 1; stat.eingereicht += 1; return generation }
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                   infoFlagsOut: &info) { [weak self] status, _, image, pts, _ in
            self?.dekodiert(gen: gen, status: status, image: image, pts: pts, versteckt: versteckt)
        }
        if st != noErr {
            lock.withLock { decodesInArbeit = max(0, decodesInArbeit - 1); stat.decoderFehler += 1; stat.letzterFehler = "DecodeFrame \(st)" }
        }
    }

    public func finish() {
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        arbeit.sync {
            while !sortierpuffer.isEmpty { weiter(sortierpuffer.removeFirst()) }
            if fenster.count >= 2 {
                verarbeite(vorher: fenster[fenster.count - 2], bild: fenster[fenster.count - 1], nachher: nil)
            } else if fenster.count == 1, !anfangVerarbeitet {
                verarbeite(vorher: nil, bild: fenster[0], nachher: nil)
            }
            fenster.removeAll()
            // Angefangener Zyklus: unveraendert mit den Zeiten der Quelle
            for a in zyklus { gib(a.oben, unten: a.oben, pts: a.pts, dauer: Self.videoDauer) }
            zyklus.removeAll()
        }
        let cb = lock.withLock { () -> (@Sendable () -> Void)? in eingangEnde = true; return _onOutput }
        cb?()
    }

    private func dekodiert(gen: Int, status: OSStatus, image: CVImageBuffer?, pts: CMTime, versteckt: Bool) {
        let gilt = lock.withLock { () -> Bool in
            guard gen == generation else { return false }
            decodesInArbeit = max(0, decodesInArbeit - 1)
            if status != noErr || image == nil {
                if status != kVTVideoDecoderReferenceMissingErr { stat.decoderFehler += 1; stat.letzterFehler = "Decoder-Callback \(status)" }
                return false
            }
            stat.dekodiert += 1
            return true
        }
        guard gilt, let image, !versteckt else { return }
        let bild = Bild(buffer: image, pts: pts)
        arbeit.async { [weak self] in
            guard let self, self.lock.withLock({ gen == self.generation }) else { return }
            let i = self.sortierpuffer.firstIndex { $0.pts > pts } ?? self.sortierpuffer.endIndex
            self.sortierpuffer.insert(bild, at: i)
            while self.sortierpuffer.count > Self.sortiertiefe { self.weiter(self.sortierpuffer.removeFirst()) }
        }
    }

    // MARK: - Abgleich (auf `arbeit`)

    private func weiter(_ b: Bild) {
        if letztePTS.isValid, CMTimeCompare(b.pts, letztePTS) <= 0 { return }
        letztePTS = b.pts
        fenster.append(b)
        if fenster.count == 2, !anfangVerarbeitet {
            verarbeite(vorher: nil, bild: fenster[0], nachher: fenster[1])
            anfangVerarbeitet = true
        } else if fenster.count == 3 {
            verarbeite(vorher: fenster[0], bild: fenster[1], nachher: fenster[2])
            fenster.removeFirst()
        }
    }

    private static func ebene(_ pb: CVPixelBuffer) -> Telecine.Ebene? {
        guard CVPixelBufferGetPlaneCount(pb) >= 1, let p = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return nil }
        return Telecine.Ebene(basis: UnsafePointer(p.assumingMemoryBound(to: UInt8.self)),
                              zeilenabstand: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                              breite: CVPixelBufferGetWidthOfPlane(pb, 0), hoehe: CVPixelBufferGetHeightOfPlane(pb, 0))
    }

    private func verarbeite(vorher: Bild?, bild: Bild, nachher: Bild?) {
        let t0 = Date()
        var puffer = [bild.buffer]
        if let v = vorher { puffer.append(v.buffer) }
        if let n = nachher { puffer.append(n.buffer) }
        if let l = letztes { puffer += [l.oben, l.unten] }
        for p in puffer { CVPixelBufferLockBaseAddress(p, .readOnly) }
        defer { for p in puffer { CVPixelBufferUnlockBaseAddress(p, .readOnly) } }
        guard let e = Self.ebene(bild.buffer) else { return }
        let ev = vorher.flatMap { Self.ebene($0.buffer) }, en = nachher.flatMap { Self.ebene($0.buffer) }
        let kc = Telecine.kamm(oben: e, unten: e)
        let kp = ev.map { Telecine.kamm(oben: e, unten: $0) }
        let kn = en.map { Telecine.kamm(oben: e, unten: $0) }
        // Mindestens 0,1 % der Stichproben, sonst gilt das Bild als glatt
        let stichproben = (e.breite / Telecine.spaltenschritt) * e.hoehe
        let wahl = Telecine.waehle(eigen: kc, vorheriges: kp, naechstes: kn, mindest: stichproben / 1000)
        let unten: CVPixelBuffer
        switch wahl {
        case .eigen: unten = bild.buffer
        case .vorheriges: unten = vorher!.buffer
        case .naechstes: unten = nachher!.buffer
        }
        let eu = Self.ebene(unten) ?? e
        var diff = Int.max / 8
        if let l = letztes, let lo = Self.ebene(l.oben), let lu = Self.ebene(l.unten) {
            diff = Telecine.differenz((e, eu), (lo, lu))
        }
        letztes = (bild.buffer, unten)
        zyklus.append(Abgeglichen(oben: bild.buffer, unten: unten, pts: bild.pts, differenz: diff, kamm: wahl != .eigen))
        lock.withLock {
            stat.abgeglichen += 1
            if wahl == .vorheriges { stat.gewebtVorheriges += 1 }
            if wahl == .naechstes { stat.gewebtNaechstes += 1 }
            msSumme += Date().timeIntervalSince(t0) * 1000
        }
        if zyklus.count == 5 { schliesseZyklus(stichproben: stichproben) }
    }

    private func schliesseZyklus(stichproben: Int) {
        // Bewegung: im Mittel mehr als ein halber Helligkeitswert je Stichprobe (darunter Rauschen der Kodierung)
        let weg = erkennung.zyklus(differenzen: zyklus.map(\.differenz), kaemme: zyklus.filter(\.kamm).count,
                                   bewegung: stichproben / 2)
        lock.withLock {
            stat.zyklen = erkennung.zyklen; stat.telecineZyklen = erkennung.telecineZyklen; stat.eingerastet = erkennung.eingerastet
        }
        if let weg {
            let anfang = zyklus[0].pts
            var k: Int32 = 0
            for (i, a) in zyklus.enumerated() where i != weg {
                gib(a.oben, unten: a.unten, pts: CMTimeAdd(anfang, CMTimeMultiply(Self.filmDauer, multiplier: k)), dauer: Self.filmDauer)
                k += 1
            }
            lock.withLock { stat.weggelassen += 1 }
        } else {
            for a in zyklus { gib(a.oben, unten: a.oben, pts: a.pts, dauer: Self.videoDauer) }
        }
        zyklus.removeAll()
    }

    // MARK: - Ausgang

    /// Bild aus oberem und unterem Halbbild (gleicher Puffer: unveraendert) als CMSampleBuffer in die Ausgabe
    private func gib(_ oben: CVPixelBuffer, unten: CVPixelBuffer, pts: CMTime, dauer: CMTime) {
        var pb = oben
        if unten !== oben, let neu = webe(oben, unten) { pb = neu }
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

    /// Neues Bild: gerade Zeilen (je Ebene) aus `oben`, ungerade aus `unten`. Auch die Farbebene wechselt zeilenweise,
    /// wie bei 4:2:0 im Zeilensprung (jede Farbzeile gehoert zu einem Halbbild).
    private func webe(_ oben: CVPixelBuffer, _ unten: CVPixelBuffer) -> CVPixelBuffer? {
        if pool == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(oben),
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(oben),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(oben),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 8] as CFDictionary,
                                    attrs as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var ziel: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &ziel)
        guard let ziel, CVPixelBufferGetPlaneCount(ziel) == CVPixelBufferGetPlaneCount(oben) else { return nil }
        CVPixelBufferLockBaseAddress(oben, .readOnly); CVPixelBufferLockBaseAddress(unten, .readOnly)
        CVPixelBufferLockBaseAddress(ziel, [])
        defer {
            CVPixelBufferUnlockBaseAddress(ziel, [])
            CVPixelBufferUnlockBaseAddress(unten, .readOnly); CVPixelBufferUnlockBaseAddress(oben, .readOnly)
        }
        for ebene in 0..<CVPixelBufferGetPlaneCount(ziel) {
            guard let z = CVPixelBufferGetBaseAddressOfPlane(ziel, ebene), let o = CVPixelBufferGetBaseAddressOfPlane(oben, ebene),
                  let u = CVPixelBufferGetBaseAddressOfPlane(unten, ebene) else { return nil }
            let zb = CVPixelBufferGetBytesPerRowOfPlane(ziel, ebene), ob = CVPixelBufferGetBytesPerRowOfPlane(oben, ebene)
            let ub = CVPixelBufferGetBytesPerRowOfPlane(unten, ebene)
            let n = min(zb, ob, ub)
            for y in 0..<CVPixelBufferGetHeightOfPlane(ziel, ebene) {
                if y & 1 == 0 { memcpy(z + y * zb, o + y * ob, n) } else { memcpy(z + y * zb, u + y * ub, n) }
            }
        }
        CVBufferPropagateAttachments(oben, ziel)
        return ziel
    }

    public func dequeue() -> CMSampleBuffer? {
        lock.withLock {
            guard !ausgabe.isEmpty else { return nil }
            stat.ausgegeben += 1
            return ausgabe.removeFirst()
        }
    }
}
