import CoreMedia
import CoreVideo
import Foundation

/// Geometry of the frames that go into the renderer (finding Apple TV 12.11.2026: black bar only on the left, with
/// smoothing, anamorphic 720x576 64:45 or 1080p at working size 720p). The renderer scales by the CMSampleBuffer's
/// format description (PAR, clean aperture); the pixel buffer's attachment is listed next to it because the format
/// description is derived from it. Per frame kind the most recently enqueued frame and how often the geometry changed
/// within that kind.
public struct FrameGeometry: Sendable, Codable, Equatable {
    /// "source" (original from the converter), "between" (interpolated frame of the smoothing), "image" (other decoded
    /// frame), "stream" (compressed, the renderer decodes itself)
    public var kind: String
    public var width: Int
    public var height: Int
    /// PAR of the format description ("64:45"); nil = not specified (square)
    public var par: String?
    /// PAR of the attachment on the pixel buffer (decoded frames only); nil = none
    public var parFrame: String?
    /// Clean aperture of the format description ("1920x1080 @ 0,0": width x height @ offset horizontal, vertical)
    public var aperture: String?
    /// Clean aperture on the pixel buffer
    public var apertureImage: String?
    /// Display size after PAR and aperture (CMVideoFormatDescriptionGetPresentationDimensions): the renderer places the
    /// frame into the layer with `resizeAspect` according to it
    public var displayWidth: Double
    public var displayHeight: Double
    /// Frames of this kind since the start of the file
    public var count: Int = 0
    /// How often size, PAR or aperture changed within the kind (should be 0)
    public var change: Int = 0

    /// Key of the CMSampleBuffer attachment with which the converter marks the frame kind
    nonisolated(unsafe) public static let kindKey = "CineviaFrameKind" as CFString

    /// Same geometry (without counters)
    func sameShape(_ o: FrameGeometry) -> Bool {
        width == o.width && height == o.height && par == o.par && parFrame == o.parFrame && aperture == o.aperture
            && apertureImage == o.apertureImage
    }

    /// Sort a new observation by kind: advance the counter, count changes of shape
    static func count(_ new: FrameGeometry, in list: inout [String: FrameGeometry]) {
        var g = new
        if let old = list[new.kind] {
            g.count = old.count + 1
            g.change = old.change + (old.sameShape(new) ? 0 : 1)
        } else {
            g.count = 1
        }
        list[new.kind] = g
    }

    /// Geometry of the displayed frame (`displayedPixelBuffer`): without a format description, the display size from the
    /// pixel buffer's attachments (PAR, clean aperture) as `CMVideoFormatDescriptionCreateForImageBuffer` adopts them
    public static func off(wasShown pb: CVPixelBuffer) -> FrameGeometry {
        let width = CVPixelBufferGetWidth(pb), height = CVPixelBufferGetHeight(pb)
        let parD = CVBufferCopyAttachment(pb, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any]
        let apD = CVBufferCopyAttachment(pb, kCVImageBufferCleanApertureKey, nil) as? [String: Any]
        var w = Double(width), h = Double(height)
        if let apD, let aw = number(apD[kCVImageBufferCleanApertureWidthKey as String]),
           let ah = number(apD[kCVImageBufferCleanApertureHeightKey as String]), aw > 0, ah > 0 {
            w = aw; h = ah
        }
        if let parD, let ph = number(parD[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String]),
           let pv = number(parD[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String]), ph > 0, pv > 0 {
            w = w * ph / pv
        }
        let par = parText(parD, h: kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String,
                          v: kCVImageBufferPixelAspectRatioVerticalSpacingKey as String)
        let ap = apertureText(apD)
        return FrameGeometry(kind: "shown", width: width, height: height, par: par, parFrame: par, aperture: ap, apertureImage: ap,
                             displayWidth: (w * 10).rounded() / 10, displayHeight: (h * 10).rounded() / 10, count: 1)
    }

    /// Short form for HUD and log: "source 720x576 PAR 64:45 -> 1024x576"
    public var short: String {
        var s = "\(kind) \(width)x\(height)"
        if let par { s += " PAR \(par)" } else if let parFrame { s += " PAR(frame) \(parFrame)" }
        if let aperture, aperture != "\(width)x\(height) @ 0,0" { s += " aperture \(aperture)" }
        s += " -> \(Int(displayWidth.rounded()))x\(Int(displayHeight.rounded()))"
        if change > 0 { s += " (\(change) changes)" }
        return s
    }

    public static func off(_ sb: CMSampleBuffer) -> FrameGeometry? {
        guard let fd = CMSampleBufferGetFormatDescription(sb), CMFormatDescriptionGetMediaType(fd) == kCMMediaType_Video else { return nil }
        let image = CMSampleBufferGetImageBuffer(sb)
        let kind = (CMGetAttachment(sb, key: kindKey, attachmentModeOut: nil) as? String) ?? (image == nil ? "stream" : "image")
        let width: Int, height: Int
        if let image {
            width = CVPixelBufferGetWidth(image); height = CVPixelBufferGetHeight(image)
        } else {
            let d = CMVideoFormatDescriptionGetDimensions(fd)
            width = Int(d.width); height = Int(d.height)
        }
        let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
        let display = CMVideoFormatDescriptionGetPresentationDimensions(fd, usePixelAspectRatio: true, useCleanAperture: true)
        return FrameGeometry(
            kind: kind, width: width, height: height,
            par: parText(ext[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
                         h: kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String,
                         v: kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String),
            parFrame: image.flatMap { parText(CVBufferCopyAttachment($0, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any],
                                            h: kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String,
                                            v: kCVImageBufferPixelAspectRatioVerticalSpacingKey as String) },
            aperture: apertureText(ext[kCMFormatDescriptionExtension_CleanAperture as String] as? [String: Any]),
            apertureImage: image.flatMap { apertureText(CVBufferCopyAttachment($0, kCVImageBufferCleanApertureKey, nil) as? [String: Any]) },
            displayWidth: (Double(display.width) * 10).rounded() / 10, displayHeight: (Double(display.height) * 10).rounded() / 10)
    }

    static func number(_ x: Any?) -> Double? {
        if let n = x as? NSNumber { return n.doubleValue }
        if let d = x as? Double { return d }
        if let i = x as? Int { return Double(i) }
        return nil
    }

    static func parText(_ d: [String: Any]?, h: String, v: String) -> String? {
        guard let d, let ph = number(d[h]), let pv = number(d[v]), ph > 0, pv > 0 else { return nil }
        return "\(Int(ph)):\(Int(pv))"
    }

    /// Width and height of the aperture (CMFormatDescription and CVImageBuffer use the same key names)
    static func apertureText(_ d: [String: Any]?) -> String? {
        guard let d, let w = number(d[kCVImageBufferCleanApertureWidthKey as String]),
              let h = number(d[kCVImageBufferCleanApertureHeightKey as String]) else { return nil }
        let x = number(d[kCVImageBufferCleanApertureHorizontalOffsetKey as String]) ?? 0
        let y = number(d[kCVImageBufferCleanApertureVerticalOffsetKey as String]) ?? 0
        func f(_ z: Double) -> String { z == z.rounded() ? String(Int(z)) : String(format: "%.1f", z) }
        return "\(f(w))x\(f(h)) @ \(f(x)),\(f(y))"
    }

    /// Transfer the original's geometry onto an output frame (interpolated frame after processor and output stage): PAR
    /// always as in the original (including "none"), the clean aperture only at the same pixel size, otherwise none (an
    /// aperture in pixels of a different size shifts or crops the picture). Do not leave this to the propagation of
    /// attachments: what the processor does with the attachments of its destination is not guaranteed.
    public static func transfer(from original: CVPixelBuffer, on target: CVPixelBuffer) {
        guard original !== target else { return }
        if let par = CVBufferCopyAttachment(original, kCVImageBufferPixelAspectRatioKey, nil) {
            CVBufferSetAttachment(target, kCVImageBufferPixelAspectRatioKey, par, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(target, kCVImageBufferPixelAspectRatioKey)
        }
        let sameSize = CVPixelBufferGetWidth(original) == CVPixelBufferGetWidth(target)
            && CVPixelBufferGetHeight(original) == CVPixelBufferGetHeight(target)
        if sameSize, let ap = CVBufferCopyAttachment(original, kCVImageBufferCleanApertureKey, nil) {
            CVBufferSetAttachment(target, kCVImageBufferCleanApertureKey, ap, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(target, kCVImageBufferCleanApertureKey)
        }
    }
}
