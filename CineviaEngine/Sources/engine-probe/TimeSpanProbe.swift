import AVFoundation
import CineviaEngine
import Foundation

/// Spike AC-3 (crackling on the Apple TV): what does a time-pitch algorithm do to the audio at rate 1.0?
///
/// The engine's audio renderer runs with `audioTimePitchAlgorithm = .spectral`. Whether AVFoundation bypasses the
/// algorithm at rate 1.0 is documented nowhere. The renderer itself does not hand out its output; so the measurement uses
/// the audio units that AVFoundation offers for the three algorithms (offline, AVAudioEngine in manual rendering mode):
/// `.spectral` ~ AUNewTimePitch (AVAudioUnitTimePitch), `.timeDomain` ~ AUTimePitch, `.varispeed` ~ AUVarispeed.
/// Per algorithm: latency, SNR against the input (after shifting), crackle measure of the result against that of the
/// input. Input: WAV (float), e.g. decoded from the AC-3 track with ffmpeg.
func timeSpanProbe(_ path: String, seconds: Double) throws {
    guard let wav = WAVFile(url: URL(fileURLWithPath: path)), wav.channels > 0 else { print("no WAV: \(path)"); return }
    let ch = wav.channels, rate = Double(wav.sampleRate)
    let n = min(wav.samples.count / ch, Int(seconds * rate))
    let intake = Array(wav.samples.prefix(n * ch))
    print(String(format: "Input: %d channels, %.0f Hz, %.1f s", ch, rate, Double(n) / rate))
    print("Crackle measure input: \(crackleMeasure(intake, channels: ch).description)")
    let variants: [(String, () -> AVAudioNode?)] = [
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
    for (name, maker) in variants {
        guard let node = maker() else { print("\(name): not available"); continue }
        // Stereo pairs: not every unit accepts 5.1; compute per pair (with an odd count the last one alone)
        var origin = [Float](repeating: 0, count: n * ch)
        var latencies: [Int] = []
        var channel = 0
        do {
            while channel < ch {
                let k = min(2, ch - channel)
                let part = (0..<n).flatMap { i in (0..<k).map { intake[i * ch + channel + $0] } }
                let erg = try offlineRender(part, channels: k, rate: rate, node: channel == 0 ? node : maker()!)
                let (lag, _, _) = channelSNR(erg, part, channels: k, maxLag: 8192)
                latencies.append(lag)
                for i in 0..<n where i + lag >= 0 && i + lag < n {
                    for c in 0..<k { origin[i * ch + channel + c] = erg[(i + lag) * k + c] }
                }
                channel += k
            }
        } catch {
            print("\(name): \(error)"); continue
        }
        // Do not evaluate the edge (latency, attack and decay)
        let rand = Int(rate * 0.5)
        let a = Array(origin[(rand * ch)..<((n - rand) * ch)]), e = Array(intake[(rand * ch)..<((n - rand) * ch)])
        let (_, snr, gain) = channelSNR(a, e, channels: ch, maxLag: 0)
        let km = crackleMeasure(a, channels: ch)
        var maxError: Float = 0
        for i in 0..<a.count { maxError = max(maxError, abs(a[i] - e[i])) }
        print(String(format: "%@: latency %@ samples, SNR %@ dB, gain %@, largest error %.4f, crackle measure %@",
                     name, latencies.map(String.init).joined(separator: "/"),
                     snr.map { $0.isInfinite ? "inf" : String(format: "%.1f", $0) }.joined(separator: "/"),
                     gain.map { String(format: "%.3f", $0) }.joined(separator: "/"), maxError, km.description))
    }
}

/// Render interleaved float values through a unit (rate 1); returns as many values, latency not removed.
private func offlineRender(_ s: [Float], channels: Int, rate: Double, node: AVAudioNode) throws -> [Float] {
    let n = s.count / channels
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
    let engine = AVAudioEngine(), attachPlayer = AVAudioPlayerNode()
    engine.attach(attachPlayer); engine.attach(node)
    engine.connect(attachPlayer, to: node, format: format)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    let block: AVAudioFrameCount = 4096
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
    try engine.start()
    // Input plus 1 s of silence so that the unit's latency comes out
    let total = n + Int(rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total))!
    buffer.frameLength = AVAudioFrameCount(total)
    for c in 0..<channels {
        let z = buffer.floatChannelData![c]
        for i in 0..<total { z[i] = i < n ? s[i * channels + c] : 0 }
    }
    attachPlayer.scheduleBuffer(buffer, completionHandler: nil)
    attachPlayer.play()
    var off = [Float](); off.reserveCapacity(n * channels)
    let target = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: block)!
    var rendered = 0
    while rendered < n {
        let st = try engine.renderOffline(min(block, AVAudioFrameCount(total - rendered)), to: target)
        guard st == .success else { break }
        for i in 0..<Int(target.frameLength) { for c in 0..<channels { off.append(target.floatChannelData![c][i]) } }
        rendered += Int(target.frameLength)
    }
    engine.stop()
    // The last values (the unit's latency) are missing at the end; the comparison leaves out the edge anyway
    return Array(off.prefix(n * channels)) + [Float](repeating: 0, count: max(0, n * channels - off.count))
}
