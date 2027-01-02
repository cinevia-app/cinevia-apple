import Foundation

/// Numbers out of a media file. A damaged file can hold any value in any field, and Swift ends the process when a conversion
/// or a sum does not fit. Every reader therefore takes times, positions and dimensions from the file through these functions.
enum FileNumbers {
    /// Largest time that counts as one (about 36 years); a few of them still add up without overflow
    static let maxTime: Nanoseconds = 1 << 60
    /// Largest picture dimension and most channels passed on; CoreMedia takes both as 32 bits
    static let maxDimension = 1 << 20, maxChannels = 255

    /// `ticks` × `scale` ns, nil if that is no usable time
    static func time(_ ticks: Int64, scale: UInt64 = 1) -> Nanoseconds? {
        guard let scale = Int64(exactly: scale) else { return nil }
        let (t, overflow) = ticks.multipliedReportingOverflow(by: scale)
        return !overflow && t >= -maxTime && t <= maxTime ? t : nil
    }
    static func time(_ ticks: UInt64, scale: UInt64 = 1) -> Nanoseconds? { Int64(exactly: ticks).flatMap { time($0, scale: scale) } }
    static func time(_ ns: Double) -> Nanoseconds? { ns.isFinite && abs(ns) <= Double(maxTime) ? Nanoseconds(ns) : nil }

    /// Position `by` bytes behind `base`, nil beyond 2^63
    static func position(_ base: Int64, plus by: UInt64) -> Int64? {
        guard let by = Int64(exactly: by) else { return nil }
        let (p, overflow) = base.addingReportingOverflow(by)
        return overflow ? nil : p
    }

    static func dimension(_ v: UInt64) -> Int { Int(min(v, UInt64(maxDimension))) }
    static func channels(_ v: UInt64) -> Int { Int(min(v, UInt64(maxChannels))) }
    static func bitDepth(_ v: UInt64) -> Int { Int(min(v, 64)) }
    /// Sample rate in Hz, nil if it cannot be one
    static func sampleRate(_ v: Double) -> Double? { v.isFinite && v >= 1 && v <= 10_000_000 ? v : nil }
}
