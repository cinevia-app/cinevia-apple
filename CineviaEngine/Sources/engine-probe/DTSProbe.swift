import DTSCore
import CineviaEngine
import Foundation

/// WAV mit 32-Bit-Float oder 16/24/32-Bit-Integer, verschraenkt; Kanalzahl und Abtastwerte als Float.
struct WAVFile {
    var channels = 0
    var sampleRate = 0
    var samples: [Float] = []

    init?(url: URL) {
        guard let d = try? Data(contentsOf: url), d.count > 44, d.prefix(4) == Data("RIFF".utf8) else { return nil }
        let b = [UInt8](d)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var i = 12, format = 0, bits = 0
        while i + 8 <= b.count {
            let id = String(bytes: b[i..<i + 4], encoding: .ascii) ?? "", size = u32(i + 4)
            if id == "fmt " {
                format = u16(i + 8); channels = u16(i + 10); sampleRate = u32(i + 12); bits = u16(i + 22)
                if format == 0xFFFE { format = u16(i + 32) }
            } else if id == "data" {
                let end = min(i + 8 + size, b.count)
                let body = d.subdata(in: (i + 8)..<end)
                switch (format, bits) {
                case (3, 32): samples = body.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                case (1, 16): samples = body.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
                case (1, 32): samples = body.withUnsafeBytes { $0.bindMemory(to: Int32.self).map { Float($0) / 2_147_483_648 } }
                case (1, 24):
                    samples = stride(from: 0, to: body.count - 2, by: 3).map { k in
                        let v = Int32(bitPattern: UInt32(body[body.startIndex + k]) << 8 | UInt32(body[body.startIndex + k + 1]) << 16 | UInt32(body[body.startIndex + k + 2]) << 24)
                        return Float(v) / 2_147_483_648
                    }
                default: return nil
                }
                return
            }
            i += 8 + size + (size & 1)
        }
        return nil
    }
}

/// SNR je Kanal in dB, beste Verschiebung im Bereich +-maxLag (nach Kanal 0 bestimmt).
func channelSNR(_ a: [Float], _ ref: [Float], channels: Int, maxLag: Int = 2048) -> (lag: Int, snr: [Double], gain: [Double]) {
    let n = min(a.count, ref.count) / channels
    func err(_ lag: Int, _ ch: Int, step: Int) -> (Double, Double, Double) {
        var e = 0.0, s = 0.0, cross = 0.0
        var i = max(0, -lag)
        while i < n - max(0, lag) {
            let x = Double(a[(i + lag) * channels + ch]), y = Double(ref[i * channels + ch])
            e += (x - y) * (x - y); s += y * y; cross += x * y
            i += step
        }
        return (e, s, cross)
    }
    // Verschiebung nach der hoechsten Korrelation im lautesten Kanal (Pegel spielt dafuer keine Rolle)
    var loud = 0, best = -1.0
    for ch in 0..<channels { let (_, s, _) = err(0, ch, step: 16); if s > best { best = s; loud = ch } }
    var lag = 0, bestCorr = -Double.infinity
    for l in -maxLag...maxLag {
        var cross = 0.0, aa = 0.0, rr = 0.0
        var i = max(0, -l)
        while i < n - max(0, l) {
            let x = Double(a[(i + l) * channels + loud]), y = Double(ref[i * channels + loud])
            cross += x * y; aa += x * x; rr += y * y
            i += 37
        }
        let c = cross / max(sqrt(aa * rr), 1e-30)
        // periodische Testtoene: kleinere Verschiebung behalten, solange eine groessere nicht deutlich besser ist
        if c > bestCorr + 1e-4 || (abs(c - bestCorr) <= 1e-4 && abs(l) < abs(lag)) { bestCorr = max(c, bestCorr); lag = l }
    }
    var snr: [Double] = [], gain: [Double] = []
    for ch in 0..<channels {
        let (e, s, cross) = err(lag, ch, step: 1)
        snr.append(s == 0 ? (e == 0 ? .infinity : -.infinity) : 10 * log10(s / max(e, 1e-30)))
        _ = cross
        gain.append(s == 0 ? 0 : cross / s)
    }
    return (lag, snr, gain)
}

func dtsProbe(_ path: String, reference: String?) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let h = DTSFrameHeader.findCore(in: data) else { print("kein DTS-Core gefunden"); return }
    print("Kopf: AMODE \(h.amode), \(h.channels) Kanaele (LFF \(h.lff)), \(h.sampleRate) Hz, \(h.samplesPerFrame) Abtastwerte/Rahmen, "
          + "Rahmen \(h.frameSize) B, RATE \(h.rateCode), FILTS \(h.perfectReconstruction ? 1 : 0), ASPF \(h.syncEverySubsubframe ? 1 : 0), "
          + "HFLAG \(h.predictorHistory ? 1 : 0), SUMF \(h.frontSumDifference ? 1 : 0), SUMS \(h.surroundSumDifference ? 1 : 0), EXT \(h.extAudio ? "\(h.extAudioID)" : "-"), Bitmap 0x\(String(DTSCoreDecoder.channelBitmap(h), radix: 16))")
    let dec = DTSCoreDecoder()
    var out: [Float] = []
    let t0 = Date()
    let n = dec.decode(data, into: &out)
    let wall = Date().timeIntervalSince(t0)
    let s = dec.statistics
    let audioSeconds = Double(n) / Double(h.sampleRate)
    let cpu = Double(s.decodeNanoseconds) / 1e9
    print(String(format: "Rahmen %d, Abtastwerte %d (%.3f s), DSYNC-Fehler %d, ungueltige Rahmen %d, Blockcode-Fehler %d", s.frames, n, audioSeconds, s.dsyncErrors, s.invalidFrames, s.blockCodeErrors))
    print(String(format: "ADPCM-Subbaender %d (ohne Tabelle %d), HF-VQ-Subbaender %d (ohne Tabelle %d)", s.adpcmSubbands, s.adpcmWithoutTable, s.hfvqSubbands, s.hfvqWithoutTable))
    print(String(format: "Rechenzeit %.3f s (Wand %.3f s) fuer %.1f s Ton: %.2f %% eines Kerns, %.0f-fach Echtzeit", cpu, wall, audioSeconds, 100 * cpu / audioSeconds, audioSeconds / cpu))
    print("Subbandbloecke: Huffman \(s.huffmanBands), Blockcode \(s.blockBands), direkt \(s.plainBands), Joint-Kanalrahmen \(s.jointChannels)")
    if let path = ProcessInfo.processInfo.environment["DTS_WAV"] { writeWAV(out, channels: h.channels, rate: h.sampleRate, to: path) }
    print("ADPCM je Subband: \(s.adpcmBySubband)")
    if let e = dec.lastError { print("letzter Fehler: \(e)") }
    let ch = h.channels
    var peak = [Float](repeating: 0, count: ch)
    for i in 0..<(out.count / ch) { for c in 0..<ch { peak[c] = max(peak[c], abs(out[i * ch + c])) } }
    print("Spitze je Kanal: " + peak.map { String(format: "%.3f", $0) }.joined(separator: " "))
    let k = knackMass(out, channels: ch)
    print("Knackmass Decoder: \(k.beschreibung)")
    if let ref = reference, let wav = WAVFile(url: URL(fileURLWithPath: ref)) {
        guard wav.channels == ch else { print("Referenz hat \(wav.channels) Kanaele, Decoder \(ch)"); return }
        let refSamples = wav.samples.count / wav.channels
        print("Referenz: \(refSamples) Abtastwerte (\(String(format: "%.3f", Double(refSamples) / Double(wav.sampleRate))) s), Differenz \(n - refSamples)")
        let (lag, snr, gain) = channelSNR(out, wav.samples, channels: ch)
        print("Verschiebung \(lag) Abtastwerte")
        print("SNR je Kanal (dB): " + snr.map { String(format: "%.1f", $0) }.joined(separator: " "))
        print("Verstaerkung zur Referenz: " + gain.map { String(format: "%.6g", $0) }.joined(separator: " "))
        print("Knackmass Referenz: \(knackMass(wav.samples, channels: ch).beschreibung)")
        // Rahmen (512 Abtastwerte), in denen der Fehler groesser ist als das Signal: Ausreisser statt gleichmaessiger Abweichung
        var schlecht = 0, rahmen = 0, schlimmster = (db: Double.infinity, zeit: 0.0)
        let frames = min(out.count, wav.samples.count) / ch / 512
        for f in 0..<frames {
            var e = 0.0, s = 0.0
            for i in (f * 512 * ch)..<((f + 1) * 512 * ch) { let d = Double(out[i] - wav.samples[i]); e += d * d; s += Double(wav.samples[i] * wav.samples[i]) }
            guard s > 1e-6 else { continue }
            rahmen += 1
            let db = 10 * log10(s / max(e, 1e-30))
            if db < 0 { schlecht += 1 }
            if db < schlimmster.db { schlimmster = (db, Double(f * 512) / Double(h.sampleRate)) }
        }
        print(String(format: "Rahmen mit Ton %d, davon Fehler > Signal %d, schlimmster %.1f dB bei %.2f s", rahmen, schlecht, schlimmster.db, schlimmster.zeit))
    }
}

/// Hinweise auf Knacken in dekodiertem Ton: Abtastwerte an der Grenze (|x| >= 1, die Ausgabe schneidet ab) und Spruenge,
/// bei denen die zweite Differenz weit ueber ihrem Mittel in der Umgebung (1024 Werte) liegt.
func knackMass(_ s: [Float], channels: Int) -> (uebersteuert: Int, spruenge: Int, spitze: Float, beschreibung: String) {
    let n = s.count / channels
    var over = 0, jumps = 0, peak: Float = 0
    for c in 0..<channels {
        var d2 = [Float](repeating: 0, count: n)
        for i in 2..<max(2, n) {
            let x = s[i * channels + c]
            peak = max(peak, abs(x))
            if abs(x) >= 1 { over += 1 }
            d2[i] = abs(x - 2 * s[(i - 1) * channels + c] + s[(i - 2) * channels + c])
        }
        var i = 0
        while i < n {
            let lo = max(0, i - 512), hi = min(n, i + 512)
            var mean: Float = 0
            for j in lo..<hi { mean += d2[j] }
            mean /= Float(hi - lo)
            let blockEnd = min(n, i + 256)
            for j in i..<blockEnd where d2[j] > 0.02 && d2[j] > 12 * mean { jumps += 1 }
            i = blockEnd
        }
    }
    return (over, jumps, peak, String(format: "uebersteuert %d, Spruenge %d, Spitze %.3f", over, jumps, peak))
}

func writeWAV(_ s: [Float], channels: Int, rate: Int, to path: String) {
    var d = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append(Data("RIFF".utf8)); u32(36 + s.count * 4); d.append(Data("WAVEfmt ".utf8))
    u32(16); u16(3); u16(channels); u32(rate); u32(rate * channels * 4); u16(channels * 4); u16(32)
    d.append(Data("data".utf8)); u32(s.count * 4)
    s.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
    try? d.write(to: URL(fileURLWithPath: path))
}
