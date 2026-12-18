import CoreMedia

/// Carry audio timestamps forward: Matroska rounds to 1 ms, a DTS frame lasts 10.667 ms, AAC 21.333 ms. With the
/// container's PTS there was a 0.33 ms gap or 0.67 ms overlap between every packet; the renderer fills in silence or
/// cuts off, every 10 ms: crackling (Owner finding 09.11.2026, Apple TV; `engine-probe tonpts`). So each packet starts
/// at the exact end of the previous one as long as the container deviates from it by at most `rounding`; more is a real
/// jump (cut, seam, gap in the stream), where the container's PTS applies again.
public struct AudioContinuity: Sendable {
    public static let rounding = CMTime(value: 2, timescale: 1000)
    public private(set) var next: CMTime?
    public private(set) var retimed = 0
    public private(set) var jumps = 0
    public private(set) var largestCorrectionMs = 0.0

    public init() {}

    /// Presentation time for a packet with this container PTS
    public mutating func pts(forValue container: CMTime) -> CMTime {
        guard let n = next else { return container }
        let deviations = CMTimeSubtract(container, n)
        guard CMTimeCompare(CMTimeAbsoluteValue(deviations), Self.rounding) <= 0 else {
            jumps += 1
            return container
        }
        if CMTimeCompare(deviations, .zero) != 0 {
            retimed += 1
            largestCorrectionMs = max(largestCorrectionMs, abs(deviations.seconds) * 1000)
        }
        return n
    }

    /// For tests: state with this end of the previous buffer
    static func after(_ a: AudioContinuity, end: CMTime) -> AudioContinuity {
        var b = a
        b.next = end
        return b
    }

    /// After building the buffer: its end is the start of the next one
    public mutating func built(_ sb: CMSampleBuffer) {
        let d = sb.duration
        next = d.isValid && d > .zero ? CMTimeAdd(sb.presentationTimeStamp, d) : nil
    }
}
