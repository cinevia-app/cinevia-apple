import Foundation

/// MPEG-1/2/2.5 Audio Layer III (MP3) Rahmenkopf (ISO/IEC 11172-3 2.4.1.3, 13818-3): Rate, Kanaele, Abtastwerte je
/// Rahmen und Rahmengroesse. Dekodiert wird ueber AudioToolbox (`kAudioFormatMPEGLayer3`), wie AC-3 und AAC; die Engine
/// zerlegt nur in einzelne Rahmen, weil je Paketbeschreibung genau ein Rahmen stehen muss (Auftrag Engine 37, Punkt 3).
public struct MPEGAudioHeader: Sendable, Equatable {
    /// 1 = MPEG-1, 2 = MPEG-2, 25 = MPEG-2.5
    public var version: Int
    public var sampleRate: Int
    public var channels: Int
    /// 1152 (MPEG-1), 576 (MPEG-2 und 2.5)
    public var samplesPerFrame: Int
    /// Rahmengroesse in Byte (mit Fuellbyte)
    public var frameSize: Int
    public var bitrateKbps: Int

    static let bitratenV1: [Int] = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    static let bitratenV2: [Int] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    static let ratenV1: [Int] = [44100, 48000, 32000]

    /// Kopf ab `i`; nil ohne Sync, bei anderer Schicht als III, freiem Format (Bitrate 0) oder ungueltigen Feldern
    public static func parse(_ b: [UInt8], at i: Int = 0) -> MPEGAudioHeader? {
        guard i >= 0, i + 4 <= b.count, b[i] == 0xFF, b[i + 1] & 0xE0 == 0xE0 else { return nil }
        let v = Int(b[i + 1] >> 3) & 3          // 0 = 2.5, 1 = reserviert, 2 = 2, 3 = 1
        let layer = Int(b[i + 1] >> 1) & 3      // 1 = Schicht III
        let bitIndex = Int(b[i + 2] >> 4), rateIndex = Int(b[i + 2] >> 2) & 3, fuell = Int(b[i + 2] >> 1) & 1
        guard v != 1, layer == 1, bitIndex > 0, bitIndex < 15, rateIndex < 3 else { return nil }
        let version = v == 3 ? 1 : v == 2 ? 2 : 25
        let rate = ratenV1[rateIndex] / (version == 1 ? 1 : version == 2 ? 2 : 4)
        let kbps = (version == 1 ? bitratenV1 : bitratenV2)[bitIndex]
        let proRahmen = version == 1 ? 1152 : 576
        let groesse = (proRahmen / 8) * kbps * 1000 / rate + fuell
        let mono = (b[i + 3] >> 6) == 3
        return MPEGAudioHeader(version: version, sampleRate: rate, channels: mono ? 1 : 2, samplesPerFrame: proRahmen,
                               frameSize: groesse, bitrateKbps: kbps)
    }

    public static func parse(_ d: Data) -> MPEGAudioHeader? { erster([UInt8](d.prefix(4096))).map(\.1) }

    /// Erster gueltiger Kopf (vorn etwa ein ID3-Rest), bestaetigt durch den Folgekopf, wenn der Puffer ihn enthaelt
    static func erster(_ b: [UInt8]) -> (Int, MPEGAudioHeader)? {
        var i = 0
        while i + 4 <= b.count {
            if let h = parse(b, at: i) {
                let n = i + h.frameSize
                if n + 4 > b.count || parse(b, at: n) != nil { return (i, h) }
            }
            i += 1
        }
        return nil
    }

    /// Zerlegt einen Puffer in Rahmen. Bytes ohne Sync werden uebersprungen; ein Rest ohne vollstaendigen Rahmen bleibt
    /// als eigener Teil (der Decoder verwirft ihn), damit keine Daten verschwinden. Kein Kopf: der ganze Puffer.
    public static func splitFrames(_ b: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i + 4 <= b.count {
            guard let h = parse(b, at: i), h.frameSize >= 4 else { i += 1; continue }
            let ende = min(i + h.frameSize, b.count)
            out.append(i..<ende)
            i = ende
        }
        return out.isEmpty ? (b.isEmpty ? [] : [0..<b.count]) : out
    }

    /// Je Paket ein Rahmen: Container-Pakete mit mehreren MP3-Rahmen (MKV ohne Lacing, MP4 mit Sammelproben) zerlegen
    public static func einzelrahmen(_ frames: [Data]) -> [Data] {
        var aus: [Data] = []
        aus.reserveCapacity(frames.count)
        for f in frames {
            let b = [UInt8](f)
            let teile = splitFrames(b)
            if teile.count == 1, teile[0] == 0..<b.count { aus.append(f) } else { aus += teile.map { Data(b[$0]) } }
        }
        return aus
    }
}
