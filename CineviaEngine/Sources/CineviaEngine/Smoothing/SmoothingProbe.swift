import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Spike 7: what can the VideoToolbox frame processor do on this device (motion smoothing)?
/// Two configurations: `VTFrameRateConversionConfiguration` (high quality; macOS 15.4, iOS 26, not tvOS)
/// and `VTLowLatencyFrameInterpolationConfiguration` (low latency; macOS/iOS/tvOS 26). Both are missing in the
/// Simulator.
/// Result as lines for the PROBE output (app: `-smoothing-probe`, engine-probe: `smoothing_probe`).
public extension DecoderProbe {
    /// One line per configuration and size: supported, pixel formats, limits, setup (duration) or error.
    static func smoothingProbe(sizes: [(Int, Int)] = [(1920, 1080), (3840, 2160)]) -> [String] {
        var lines: [String] = []
        lines.append("Smoothing platform: \(platform()) Simulator=\(isSimulator)")
        lines.append(contentsOf: frameRateConversionLines(sizes))
        lines.append(contentsOf: lowLatencyLines(sizes))
        return lines
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    private static func platform() -> String {
        #if os(tvOS)
        "tvOS"
        #elseif os(iOS)
        "iOS"
        #elseif os(macOS)
        "macOS"
        #else
        "?"
        #endif
    }

    private static func formats(_ list: [OSType]) -> String { list.map(fourCC).joined(separator: ",") }

    // MARK: - VTFrameRateConversionConfiguration (high quality)

    private static func frameRateConversionLines(_ sizes: [(Int, Int)]) -> [String] {
        #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
        guard #available(macOS 15.4, iOS 26, *) else { return ["Smoothing highQuality: API missing (needs macOS 15.4 / iOS 26)"] }
        var lines = ["Smoothing highQuality (VTFrameRateConversionConfiguration): isSupported=\(VTFrameRateConversionConfiguration.isSupported)"
                     + " Revisions=\(Array(VTFrameRateConversionConfiguration.supportedRevisions)) Default=\(VTFrameRateConversionConfiguration.defaultRevision.rawValue)"]
        if #available(macOS 26, iOS 26, *) {
            let maxD = VTFrameRateConversionConfiguration.maximumDimensions, minD = VTFrameRateConversionConfiguration.minimumDimensions
            lines.append("Smoothing highQuality limits: min=\(minD.map { "\($0.width)x\($0.height)" } ?? "-") max=\(maxD.map { "\($0.width)x\($0.height)" } ?? "-")")
        }
        guard VTFrameRateConversionConfiguration.isSupported else { return lines }
        for (w, h) in sizes {
            for q in [VTFrameRateConversionConfiguration.QualityPrioritization.normal, .quality] {
                let name = q == .normal ? "normal" : "quality"
                guard let c = VTFrameRateConversionConfiguration(frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
                                                                 qualityPrioritization: q, revision: .revision1) else {
                    lines.append("Smoothing highQuality \(w)x\(h) \(name): configuration rejected (init nil)")
                    continue
                }
                var s = "Smoothing highQuality \(w)x\(h) \(name): PixelFormats=\(formats(c.supportedPixelFormats))"
                if #available(macOS 26, iOS 26, *) {
                    s += " previous/next=\(c.previousFrameCount ?? -1)/\(c.nextFrameCount ?? -1)"
                }
                s += " Source=\(attrs(c.sourcePixelBufferAttributes)) Target=\(attrs(c.destinationPixelBufferAttributes))"
                let t0 = Date()
                let p = VTFrameProcessor()
                do {
                    try p.startSession(configuration: c)
                    s += String(format: " startSession=ok %.0f ms", Date().timeIntervalSince(t0) * 1000)
                    p.endSession()
                } catch {
                    s += " startSession=ERROR \((error as NSError).code) \(error.localizedDescription)"
                }
                lines.append(s)
            }
        }
        return lines
        #else
        return ["Smoothing highQuality (VTFrameRateConversionConfiguration): not available on this platform (tvOS/Simulator)"]
        #endif
    }

    // MARK: - VTLowLatencyFrameInterpolationConfiguration (low latency)

    private static func lowLatencyLines(_ sizes: [(Int, Int)]) -> [String] {
        #if targetEnvironment(simulator)
        return ["Smoothing lowLatency (VTLowLatencyFrameInterpolationConfiguration): not available in the Simulator"]
        #else
        guard #available(macOS 26, iOS 26, tvOS 26, *) else { return ["Smoothing lowLatency: API missing (needs macOS/iOS/tvOS 26)"] }
        var lines = ["Smoothing lowLatency (VTLowLatencyFrameInterpolationConfiguration): isSupported=\(VTLowLatencyFrameInterpolationConfiguration.isSupported)"]
        let maxD = VTLowLatencyFrameInterpolationConfiguration.maximumDimensions, minD = VTLowLatencyFrameInterpolationConfiguration.minimumDimensions
        var limits = "Smoothing lowLatency limits: min=\(minD.map { "\($0.width)x\($0.height)" } ?? "-") max=\(maxD.map { "\($0.width)x\($0.height)" } ?? "-")"
        if #available(macOS 27, iOS 27, tvOS 27, *) {
            let dim = VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 1)
            let px = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1)
            limits += " maxDimension(scale 1)=\(dim.map(String.init) ?? "-") maxPixel=\(px.map(String.init) ?? "-")"
        }
        lines.append(limits)
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { return lines }
        for (w, h) in sizes {
            for n in [1, 2, 3, 4] {
                guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: n) else {
                    lines.append("Smoothing lowLatency \(w)x\(h) InterpolatedFrames=\(n): configuration rejected (init nil)")
                    continue
                }
                var s = "Smoothing lowLatency \(w)x\(h) InterpolatedFrames=\(n): PixelFormats=\(formats(c.supportedPixelFormats))"
                s += " previous/next=\(c.previousFrameCount ?? -1)/\(c.nextFrameCount ?? -1)"
                s += " Source=\(attrs(c.sourcePixelBufferAttributes)) Target=\(attrs(c.destinationPixelBufferAttributes))"
                let t0 = Date()
                let p = VTFrameProcessor()
                do {
                    try p.startSession(configuration: c)
                    s += String(format: " startSession=ok %.0f ms", Date().timeIntervalSince(t0) * 1000)
                    p.endSession()
                } catch {
                    s += " startSession=ERROR \((error as NSError).code) \(error.localizedDescription)"
                }
                lines.append(s)
            }
        }
        return lines
        #endif
    }

    private static func attrs(_ d: [String: Any]) -> String {
        d.sorted { $0.key < $1.key }.map { k, v in
            let key = k.replacingOccurrences(of: "PixelBuffer", with: "").replacingOccurrences(of: "Key", with: "")
            if let arr = v as? [NSNumber] { return "\(key)=[\(arr.map { fourCC($0.uint32Value) }.joined(separator: ","))]" }
            if let n = v as? NSNumber, key.contains("PixelFormat") { return "\(key)=\(fourCC(n.uint32Value))" }
            return "\(key)=\("\(v)".replacingOccurrences(of: "\n", with: " ").prefix(60))"
        }.joined(separator: " ")
    }
}
