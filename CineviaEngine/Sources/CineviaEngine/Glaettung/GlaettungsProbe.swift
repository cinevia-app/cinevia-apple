import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Spike 7: Was kann der VideoToolbox-Frame-Prozessor auf diesem Geraet (Bewegungsglaettung)?
/// Zwei Konfigurationen: `VTFrameRateConversionConfiguration` (hohe Qualitaet; macOS 15.4, iOS 26, nicht tvOS)
/// und `VTLowLatencyFrameInterpolationConfiguration` (niedrige Latenz; macOS/iOS/tvOS 26). Beide fehlen im Simulator.
/// Ergebnis als Zeilen fuer die PROBE-Ausgabe (App: `-glaettungsprobe`, engine-probe: `glaettungsprobe`).
public extension DecoderProbe {
    /// Eine Zeile je Konfiguration und Groesse: unterstuetzt, Pixelformate, Grenzen, Einrichtung (Dauer) oder Fehler.
    static func glaettungsProbe(sizes: [(Int, Int)] = [(1920, 1080), (3840, 2160)]) -> [String] {
        var lines: [String] = []
        lines.append("Glaettung Plattform: \(platform()) Simulator=\(isSimulator)")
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

    // MARK: - VTFrameRateConversionConfiguration (hohe Qualitaet)

    private static func frameRateConversionLines(_ sizes: [(Int, Int)]) -> [String] {
        #if (os(macOS) || os(iOS)) && !targetEnvironment(simulator)
        guard #available(macOS 15.4, iOS 26, *) else { return ["Glaettung hoheQualitaet: API fehlt (braucht macOS 15.4 / iOS 26)"] }
        var lines = ["Glaettung hoheQualitaet (VTFrameRateConversionConfiguration): isSupported=\(VTFrameRateConversionConfiguration.isSupported)"
                     + " Revisionen=\(Array(VTFrameRateConversionConfiguration.supportedRevisions)) Standard=\(VTFrameRateConversionConfiguration.defaultRevision.rawValue)"]
        if #available(macOS 26, iOS 26, *) {
            let maxD = VTFrameRateConversionConfiguration.maximumDimensions, minD = VTFrameRateConversionConfiguration.minimumDimensions
            lines.append("Glaettung hoheQualitaet Grenzen: min=\(minD.map { "\($0.width)x\($0.height)" } ?? "-") max=\(maxD.map { "\($0.width)x\($0.height)" } ?? "-")")
        }
        guard VTFrameRateConversionConfiguration.isSupported else { return lines }
        for (w, h) in sizes {
            for q in [VTFrameRateConversionConfiguration.QualityPrioritization.normal, .quality] {
                let name = q == .normal ? "normal" : "quality"
                guard let c = VTFrameRateConversionConfiguration(frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
                                                                 qualityPrioritization: q, revision: .revision1) else {
                    lines.append("Glaettung hoheQualitaet \(w)x\(h) \(name): Konfiguration abgelehnt (init nil)")
                    continue
                }
                var s = "Glaettung hoheQualitaet \(w)x\(h) \(name): Pixelformate=\(formats(c.supportedPixelFormats))"
                if #available(macOS 26, iOS 26, *) {
                    s += " vorher/nachher=\(c.previousFrameCount ?? -1)/\(c.nextFrameCount ?? -1)"
                }
                s += " Quelle=\(attrs(c.sourcePixelBufferAttributes)) Ziel=\(attrs(c.destinationPixelBufferAttributes))"
                let t0 = Date()
                let p = VTFrameProcessor()
                do {
                    try p.startSession(configuration: c)
                    s += String(format: " startSession=ok %.0f ms", Date().timeIntervalSince(t0) * 1000)
                    p.endSession()
                } catch {
                    s += " startSession=FEHLER \((error as NSError).code) \(error.localizedDescription)"
                }
                lines.append(s)
            }
        }
        return lines
        #else
        return ["Glaettung hoheQualitaet (VTFrameRateConversionConfiguration): auf dieser Plattform nicht vorhanden (tvOS/Simulator)"]
        #endif
    }

    // MARK: - VTLowLatencyFrameInterpolationConfiguration (niedrige Latenz)

    private static func lowLatencyLines(_ sizes: [(Int, Int)]) -> [String] {
        #if targetEnvironment(simulator)
        return ["Glaettung niedrigeLatenz (VTLowLatencyFrameInterpolationConfiguration): im Simulator nicht vorhanden"]
        #else
        guard #available(macOS 26, iOS 26, tvOS 26, *) else { return ["Glaettung niedrigeLatenz: API fehlt (braucht macOS/iOS/tvOS 26)"] }
        var lines = ["Glaettung niedrigeLatenz (VTLowLatencyFrameInterpolationConfiguration): isSupported=\(VTLowLatencyFrameInterpolationConfiguration.isSupported)"]
        let maxD = VTLowLatencyFrameInterpolationConfiguration.maximumDimensions, minD = VTLowLatencyFrameInterpolationConfiguration.minimumDimensions
        var grenzen = "Glaettung niedrigeLatenz Grenzen: min=\(minD.map { "\($0.width)x\($0.height)" } ?? "-") max=\(maxD.map { "\($0.width)x\($0.height)" } ?? "-")"
        if #available(macOS 27, iOS 27, tvOS 27, *) {
            let dim = VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 1)
            let px = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1)
            grenzen += " maxDimension(Skalierung 1)=\(dim.map(String.init) ?? "-") maxPixel=\(px.map(String.init) ?? "-")"
        }
        lines.append(grenzen)
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { return lines }
        for (w, h) in sizes {
            for n in [1, 2, 3, 4] {
                guard let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h, numberOfInterpolatedFrames: n) else {
                    lines.append("Glaettung niedrigeLatenz \(w)x\(h) Zwischenbilder=\(n): Konfiguration abgelehnt (init nil)")
                    continue
                }
                var s = "Glaettung niedrigeLatenz \(w)x\(h) Zwischenbilder=\(n): Pixelformate=\(formats(c.supportedPixelFormats))"
                s += " vorher/nachher=\(c.previousFrameCount ?? -1)/\(c.nextFrameCount ?? -1)"
                s += " Quelle=\(attrs(c.sourcePixelBufferAttributes)) Ziel=\(attrs(c.destinationPixelBufferAttributes))"
                let t0 = Date()
                let p = VTFrameProcessor()
                do {
                    try p.startSession(configuration: c)
                    s += String(format: " startSession=ok %.0f ms", Date().timeIntervalSince(t0) * 1000)
                    p.endSession()
                } catch {
                    s += " startSession=FEHLER \((error as NSError).code) \(error.localizedDescription)"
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
