import CoreGraphics
import Foundation

/// Ein Bild-Untertitel zum Darstellen: alle Objekte eines PGS-Bildsatzes in einem Bild, mit Lage im
/// Koordinatenraum des Stroms (PGS: video_width × video_height, Ursprung oben links). Die Oberflaeche
/// skaliert `canvas` auf das Bildrechteck des Videos.
public struct SubtitleImage: @unchecked Sendable, Equatable {
    public let image: CGImage
    public let frame: CGRect
    public let canvas: CGSize
    /// Beginn des Bildsatzes (zum Erkennen eines Wechsels)
    public let time: Nanoseconds

    public static func == (a: SubtitleImage, b: SubtitleImage) -> Bool {
        a.time == b.time && a.frame == b.frame && a.canvas == b.canvas
    }

    /// Fertiges Bild (Server-Bilduntertitel: PNG mit Lage im Raum `canvas`)
    public init(image: CGImage, frame: CGRect, canvas: CGSize, time: Nanoseconds) {
        self.image = image
        self.frame = frame
        self.canvas = canvas
        self.time = time
    }

    /// nil fuer einen leeren Bildsatz (Loeschen)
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
                        // "source over" mit vormultipliziertem Alpha (Objekte ueberlappen selten)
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
