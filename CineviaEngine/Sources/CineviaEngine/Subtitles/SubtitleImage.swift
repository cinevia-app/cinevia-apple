import CoreGraphics
import Foundation

/// A bitmap subtitle to display: all objects of a PGS display set in one image, positioned in the
/// stream's coordinate space (PGS: video_width × video_height, origin top left). The UI
/// scales `canvas` to the video's picture rectangle.
public struct SubtitleImage: @unchecked Sendable, Equatable {
    public let image: CGImage
    public let frame: CGRect
    public let canvas: CGSize
    /// Start of the display set (to detect a change)
    public let time: Nanoseconds

    public static func == (a: SubtitleImage, b: SubtitleImage) -> Bool {
        a.time == b.time && a.frame == b.frame && a.canvas == b.canvas
    }

    /// Finished image (server bitmap subtitles: PNG positioned in the `canvas` space)
    public init(image: CGImage, frame: CGRect, canvas: CGSize, time: Nanoseconds) {
        self.image = image
        self.frame = frame
        self.canvas = canvas
        self.time = time
    }

    /// nil for an empty display set (clear)
    public init?(_ set: PGSDisplaySet) {
        let parts = set.bitmaps.filter { $0.width > 0 && $0.height > 0 && $0.rgba.count >= $0.width * $0.height * 4 }
        guard !parts.isEmpty else { return nil }
        let minX = parts.map(\.x).min()!, minY = parts.map(\.y).min()!
        let maxX = parts.map { $0.x + $0.width }.max()!, maxY = parts.map { $0.y + $0.height }.max()!
        let w = maxX - minX, h = maxY - minY
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        for b in parts {
            b.rgba.withUnsafeBytes { src in
                let s = src.bindMemory(to: UInt8.self)
                for row in 0..<b.height {
                    let d0 = ((b.y - minY + row) * w + (b.x - minX)) * 4, s0 = row * b.width * 4
                    for col in 0..<b.width {
                        let si = s0 + col * 4, di = d0 + col * 4
                        let a = Int(s[si + 3])
                        if a == 0 { continue }
                        // "source over" with premultiplied alpha (objects rarely overlap)
                        for k in 0..<4 { buf[di + k] = UInt8(min(255, Int(s[si + k]) + Int(buf[di + k]) * (255 - a) / 255)) }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(buf) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        image = img
        frame = CGRect(x: minX, y: minY, width: w, height: h)
        canvas = CGSize(width: max(set.videoWidth, 1), height: max(set.videoHeight, 1))
        time = set.time
    }
}
