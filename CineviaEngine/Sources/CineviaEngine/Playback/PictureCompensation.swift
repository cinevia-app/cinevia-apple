import CoreGraphics
import Foundation

/// Overscan compensation per device (Owner decision 13.11.2026, task Engine 36): the video layer correction found in
/// the "check picture edges" screen, offset in points and size in percent of the window around the center.
/// Default is 100 % without offset. Stored in this device's UserDefaults (not shared via iCloud: every TV crops
/// differently) and applies to all playback on this device.
public struct PictureCompensation: Sendable, Codable, Equatable {
    /// Points to the right (negative: left)
    public private(set) var offsetX: Double
    /// Points down (negative: up)
    public private(set) var offsetY: Double
    /// Percent of the window
    public private(set) var size: Double

    public static let standard = PictureCompensation()
    public static let sizeRange = 50.0...150.0
    public static let offsetLimit = 500.0
    /// Key in UserDefaults
    public static let key = "app.frame_compensation"

    /// Values outside the limits are clamped to the limit, invalid ones (NaN, infinite) set to the default
    public init(offsetX: Double = 0, offsetY: Double = 0, size: Double = 100) {
        func limited(_ x: Double, _ r: ClosedRange<Double>, _ s: Double) -> Double { x.isFinite ? min(max(x, r.lowerBound), r.upperBound) : s }
        let v = -Self.offsetLimit...Self.offsetLimit
        self.offsetX = limited(offsetX, v, 0)
        self.offsetY = limited(offsetY, v, 0)
        self.size = limited(size, Self.sizeRange, 100)
    }

    public var isStandard: Bool { self == .standard }

    /// The same correction with individual new values (clamped like `init`)
    public func with(offsetX x: Double? = nil, offsetY y: Double? = nil, size g: Double? = nil) -> PictureCompensation {
        PictureCompensation(offsetX: x ?? offsetX, offsetY: y ?? offsetY, size: g ?? size)
    }

    /// Frame of the video layer in `b` (bounds of its view). `yDown`: false for AppKit (origin bottom left).
    /// Default: exactly `b`.
    public func frame(in b: CGRect, yDown: Bool = true) -> CGRect {
        guard !isStandard else { return b }
        let s = size / 100
        let w = b.width * s, h = b.height * s
        let y = yDown ? b.midY - h / 2 + offsetY : b.midY - h / 2 - offsetY
        return CGRect(x: b.midX - w / 2 + offsetX, y: y, width: w, height: h)
    }

    /// Stored correction of this device; if missing or unreadable: default
    public static func load(_ d: UserDefaults) -> PictureCompensation {
        guard let data = d.data(forKey: key),
              let a = try? JSONDecoder().decode(PictureCompensation.self, from: data) else { return .standard }
        // Clamp via `init` (a file edited by hand or from another version)
        return PictureCompensation(offsetX: a.offsetX, offsetY: a.offsetY, size: a.size)
    }

    /// Stores the correction; the default deletes the entry
    public func save(_ d: UserDefaults) {
        if isStandard {
            d.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(self) {
            d.set(data, forKey: Self.key)
        }
    }

    enum CodingKeys: String, CodingKey { case offsetX = "offset_x", offsetY = "offset_y", size }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(offsetX: try c.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0,
                  offsetY: try c.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0,
                  size: try c.decodeIfPresent(Double.self, forKey: .size) ?? 100)
    }
}
