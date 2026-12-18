import CoreMedia
import Foundation
import VideoToolbox

/// Configuration of the frame processor as `FrameRateConverter` sets it up for a source: mode, size the processor
/// computes at (working size or source size), and number of interpolated frames per interval.
///
/// Task Engine 28, item 2: the first setup of a size takes a while because the system compiles the model for it
/// (spike 7: Mac 0.85 s at 1080p, Apple TV 1.44 s at 720x576), afterwards milliseconds, even across process launches.
/// The probe only warms its own classes (1280x720 and 1920x1080 with 2 interpolated frames); an SD source or a different
/// aspect ratio is cold on the first start. `prewarm` sets up the session once and ends it right away as soon as the
/// detail page knows the version, so the start afterwards is warm.
public struct ConverterConfiguration: Hashable, Sendable, CustomStringConvertible {
    public var mode: Smoothing
    public var width: Int
    public var height: Int
    public var interpolatedFrames: Int

    public var description: String { "\(mode.rawValue) \(width)x\(height) n=\(interpolatedFrames)" }
}

extension FrameRateConverter {
    /// Configuration for a source (as in `init`); nil if there would be no converter (mode off, 48 fps and above)
    public static func configuration(_ q: SmoothingSource, mode: Smoothing, workingSize: ResolutionClass?,
                                     raster: OutputGrid = .device) -> ConverterConfiguration? {
        guard mode != .off, q.width > 0, q.height > 0, let duration = try? outputDuration(forSourceRate: q.fps, raster: raster) else { return nil }
        let mass = workingSize.flatMap { workingDimensions(width: q.width, height: q.height, resolutionClass: $0) }
        let (w, h) = mass ?? (q.width, q.height)
        let n = mode == .lowLatency ? interpolatedFramesPerInterval(sourceRate: q.fps ?? 24, outputDuration: duration.seconds) : 0
        return ConverterConfiguration(mode: mode, width: w, height: h, interpolatedFrames: n)
    }

    /// Sets up the processor session for the configuration and ends it right away (no call, no decoder). Duration in s.
    /// Blocks; only call off the main thread.
    public static func prewarm(_ k: ConverterConfiguration) throws -> Double {
        let t0 = ProcessInfo.processInfo.systemUptime
        #if !targetEnvironment(simulator)
        // Without a call the session may end right away (as in the capability probe); the crash in VideoToolbox only
        // happened right after the completion handler of a call (spike 7)
        switch k.mode {
        case .off:
            throw SmoothingError.configuration("mode off")
        case .lowLatency:
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { throw SmoothingError.notAvailable("needs macOS/iOS/tvOS 26") }
            guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { throw SmoothingError.notAvailable("isSupported=false") }
            guard k.width * k.height <= 2_073_600,
                  let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: k.width, frameHeight: k.height,
                                                                      numberOfInterpolatedFrames: k.interpolatedFrames) else {
                throw SmoothingError.configuration("VTLowLatencyFrameInterpolationConfiguration \(k)")
            }
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw SmoothingError.processor("startSession: \(error)") }
            p.endSession()
        case .highQuality:
            #if os(macOS) || os(iOS)
            guard #available(macOS 15.4, iOS 26, *) else { throw SmoothingError.notAvailable("needs macOS 15.4 / iOS 26") }
            guard VTFrameRateConversionConfiguration.isSupported,
                  let c = VTFrameRateConversionConfiguration(frameWidth: k.width, frameHeight: k.height, usePrecomputedFlow: false,
                                                             qualityPrioritization: .normal, revision: .revision1) else {
                throw SmoothingError.configuration("VTFrameRateConversionConfiguration \(k)")
            }
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw SmoothingError.processor("startSession: \(error)") }
            p.endSession()
            #else
            throw SmoothingError.notAvailable("highQuality does not exist on tvOS")
            #endif
        }
        #else
        throw SmoothingError.notAvailable("frame processor does not exist in the simulator")
        #endif
        return ProcessInfo.processInfo.systemUptime - t0
    }
}
