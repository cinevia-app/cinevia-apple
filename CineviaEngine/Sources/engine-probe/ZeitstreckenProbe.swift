import AVFoundation
import CineviaEngine
import Foundation

/// Spike AC-3 (Knacken am Apple TV): Was macht ein Time-Pitch-Algorithmus bei Rate 1,0 mit dem Ton?
///
/// Der Audio-Renderer der Engine laeuft mit `audioTimePitchAlgorithm = .spectral`. Ob AVFoundation den Algorithmus bei
/// Rate 1,0 ueberbrueckt, steht nirgends. Der Renderer selbst gibt seine Ausgabe nicht heraus; gemessen wird deshalb mit
/// den Audio Units, die AVFoundation fuer die drei Algorithmen anbietet (offline, AVAudioEngine im Handbetrieb):
/// `.spectral` ~ AUNewTimePitch (AVAudioUnitTimePitch), `.timeDomain` ~ AUTimePitch, `.varispeed` ~ AUVarispeed.
/// Je Algorithmus: Verzoegerung, SNR gegen den Eingang (nach Verschiebung), Knackmass des Ergebnisses gegen das des
/// Eingangs. Eingang: WAV (Float), etwa mit ffmpeg aus der AC-3-Spur dekodiert.
func zeitstreckenProbe(_ pfad: String, sekunden: Double) throws {
    guard let wav = WAVFile(url: URL(fileURLWithPath: pfad)), wav.channels > 0 else { print("kein WAV: \(pfad)"); return }
    let ch = wav.channels, rate = Double(wav.sampleRate)
    let n = min(wav.samples.count / ch, Int(sekunden * rate))
    let eingang = Array(wav.samples.prefix(n * ch))
    print(String(format: "Eingang: %d Kanaele, %.0f Hz, %.1f s", ch, rate, Double(n) / rate))
    print("Knackmass Eingang: \(knackMass(eingang, channels: ch).beschreibung)")
    let varianten: [(String, () -> AVAudioNode?)] = [
        ("spectral (AUNewTimePitch)", { let u = AVAudioUnitTimePitch(); u.rate = 1; u.pitch = 0; return u }),
        ("timeDomain (AUTimePitch)", {
            let d = AudioComponentDescription(componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_TimePitch,
                                              componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
            guard AudioComponentFindNext(nil, [d]) != nil else { return nil }
            let u = AVAudioUnitTimeEffect(audioComponentDescription: d)
            AudioUnitSetParameter(u.audioUnit, kTimePitchParam_Rate, kAudioUnitScope_Global, 0, 1, 0)
            return u
        }),
        ("varispeed (AUVarispeed)", { let u = AVAudioUnitVarispeed(); u.rate = 1; return u }),
    ]
    for (name, mache) in varianten {
        guard let knoten = mache() else { print("\(name): nicht vorhanden"); continue }
        // Stereo-Paare: nicht jede Unit nimmt 5.1; je Paar (bei ungerader Zahl der letzte allein) rechnen
        var ausgang = [Float](repeating: 0, count: n * ch)
        var latenzen: [Int] = []
        var kanal = 0
        do {
            while kanal < ch {
                let k = min(2, ch - kanal)
                let teil = (0..<n).flatMap { i in (0..<k).map { eingang[i * ch + kanal + $0] } }
                let erg = try offlineRendern(teil, kanaele: k, rate: rate, knoten: kanal == 0 ? knoten : mache()!)
                let (lag, _, _) = channelSNR(erg, teil, channels: k, maxLag: 8192)
                latenzen.append(lag)
                for i in 0..<n where i + lag >= 0 && i + lag < n {
                    for c in 0..<k { ausgang[i * ch + kanal + c] = erg[(i + lag) * k + c] }
                }
                kanal += k
            }
        } catch {
            print("\(name): \(error)"); continue
        }
        // Rand (Verzoegerung, Ein- und Ausschwingen) nicht werten
        let rand = Int(rate * 0.5)
        let a = Array(ausgang[(rand * ch)..<((n - rand) * ch)]), e = Array(eingang[(rand * ch)..<((n - rand) * ch)])
        let (_, snr, gain) = channelSNR(a, e, channels: ch, maxLag: 0)
        let km = knackMass(a, channels: ch)
        var maxFehler: Float = 0
        for i in 0..<a.count { maxFehler = max(maxFehler, abs(a[i] - e[i])) }
        print(String(format: "%@: Verzoegerung %@ Samples, SNR %@ dB, Verstaerkung %@, groesster Fehler %.4f, Knackmass %@",
                     name, latenzen.map(String.init).joined(separator: "/"),
                     snr.map { $0.isInfinite ? "inf" : String(format: "%.1f", $0) }.joined(separator: "/"),
                     gain.map { String(format: "%.3f", $0) }.joined(separator: "/"), maxFehler, km.beschreibung))
    }
}

/// Verschraenkte Float-Werte durch eine Unit (Rate 1) rendern; gleich viele Werte zurueck, Verzoegerung nicht entfernt.
private func offlineRendern(_ s: [Float], kanaele: Int, rate: Double, knoten: AVAudioNode) throws -> [Float] {
    let n = s.count / kanaele
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(kanaele))!
    let engine = AVAudioEngine(), spieler = AVAudioPlayerNode()
    engine.attach(spieler); engine.attach(knoten)
    engine.connect(spieler, to: knoten, format: format)
    engine.connect(knoten, to: engine.mainMixerNode, format: format)
    let block: AVAudioFrameCount = 4096
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
    try engine.start()
    // Eingang plus 1 s Stille, damit die Verzoegerung der Unit herauskommt
    let gesamt = n + Int(rate)
    let puffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(gesamt))!
    puffer.frameLength = AVAudioFrameCount(gesamt)
    for c in 0..<kanaele {
        let z = puffer.floatChannelData![c]
        for i in 0..<gesamt { z[i] = i < n ? s[i * kanaele + c] : 0 }
    }
    spieler.scheduleBuffer(puffer, completionHandler: nil)
    spieler.play()
    var aus = [Float](); aus.reserveCapacity(n * kanaele)
    let ziel = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: block)!
    var gerendert = 0
    while gerendert < n {
        let st = try engine.renderOffline(min(block, AVAudioFrameCount(gesamt - gerendert)), to: ziel)
        guard st == .success else { break }
        for i in 0..<Int(ziel.frameLength) { for c in 0..<kanaele { aus.append(ziel.floatChannelData![c][i]) } }
        gerendert += Int(ziel.frameLength)
    }
    engine.stop()
    // Die letzten Werte (Verzoegerung der Unit) fehlen hinten; der Vergleich laesst den Rand ohnehin weg
    return Array(aus.prefix(n * kanaele)) + [Float](repeating: 0, count: max(0, n * kanaele - aus.count))
}
