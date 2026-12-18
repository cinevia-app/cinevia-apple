import AVFoundation
import CineviaEngine
import CineviaProtocol
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Position of the video layer on screen (finding Apple TV 13: wrong aspect ratio, black bar only on the left). A
/// one-sided bar means: the layer is shifted or wider than the window, or the picture carries a
/// clean aperture with an offset. Here in window points: window, frame of the layer, visible video rectangle (as
/// `resizeAspect` lays it out from the display size of the shown frame) and the margins left, right, top, bottom.
@MainActor final class VideoPlacement {
    static let shared = VideoPlacement()

    /// What the layer's view measures (per platform in VideoLayerView.swift), all in window points, origin top left
    struct MeasurementRun {
        var window: CGSize
        /// Frame of the layer in the window
        var layerView: CGRect
        /// Whether the layer is still attached to this view (a second view or picture in picture can move it)
        var isAttached: Bool
        var gravity: String
    }

    private final class Entry { weak var viewNode: AnyObject?; let measure: () -> MeasurementRun?
        init(_ a: AnyObject, _ m: @escaping () -> MeasurementRun?) { viewNode = a; measure = m } }
    private var items: [Entry] = []
    /// How often the layer's frame has changed since launch (layout), and the last one
    private(set) var frameChanges = 0
    private var lastFrameRect: CGRect?

    func register(_ viewNode: AnyObject, measure: @escaping () -> MeasurementRun?) {
        items.removeAll { $0.viewNode == nil || $0.viewNode === viewNode }
        items.append(Entry(viewNode, measure))
    }

    func unregister(_ viewNode: AnyObject) { items.removeAll { $0.viewNode == nil || $0.viewNode === viewNode } }

    /// Lay out the layer again (check picture edges: offset or size changed)
    func relayout() {
        for e in items {
            #if os(macOS)
            (e.viewNode as? NSView)?.needsLayout = true
            #else
            (e.viewNode as? UIView)?.setNeedsLayout()
            #endif
        }
    }

    /// From layout(): count frame changes (a change in the middle of playback is suspicious)
    func frameSet(_ r: CGRect) {
        if let l = lastFrameRect, l != r { frameChanges += 1 }
        lastFrameRect = r
    }

    /// Current measurement (the most recently registered live view the layer is attached to)
    func measurement() -> (MeasurementRun, views: Int)? {
        items.removeAll { $0.viewNode == nil }
        let all = items.compactMap { $0.measure() }
        guard let m = all.last(where: \.isAttached) ?? all.last else { return nil }
        return (m, all.count)
    }

    /// Visible video rectangle and margins. `display`: display size of the shown frame (PAR and aperture
    /// included); without it, the layer itself.
    struct Situation: Equatable {
        var window: CGSize
        var layerView: CGRect
        var video: CGRect
        var left, right, up, down: Double
        /// What of the video picture lies outside the window (points per side); 0 = nothing cropped
        var cropped = Cropped()
        /// Left equals right and top equals bottom within `tolerance` points
        var isCentered: Bool
        static let tolerance = 2.0
    }

    struct Cropped: Equatable {
        var left = 0.0, right = 0.0, up = 0.0, down = 0.0
        /// Below half a point (rounding)
        var isNone: Bool { max(left, right, up, down) < 0.5 }
    }

    static func situation(_ m: MeasurementRun, display: CGSize?) -> Situation {
        var video = m.layerView
        if let a = display, a.width > 0, a.height > 0, m.gravity == AVLayerVideoGravity.resizeAspect.rawValue {
            video = AVMakeRect(aspectRatio: a, insideRect: m.layerView)
        }
        // What lies outside the window is not visible: margins to the visible part
        let visible = video.intersection(CGRect(origin: .zero, size: m.window))
        let s = visible.isNull ? .zero : visible
        func r(_ x: CGFloat) -> Double { (Double(x) * 10).rounded() / 10 }
        let left = r(s.minX), right = r(m.window.width - s.maxX), up = r(s.minY), down = r(m.window.height - s.maxY)
        let fromPoint = Cropped(left: r(max(0, -video.minX)), right: r(max(0, video.maxX - m.window.width)),
                               up: r(max(0, -video.minY)), down: r(max(0, video.maxY - m.window.height)))
        return Situation(window: m.window, layerView: m.layerView, video: video, left: left, right: right, up: up, down: down,
                    cropped: fromPoint, isCentered: abs(left - right) <= Situation.tolerance && abs(up - down) <= Situation.tolerance)
    }

    static func json(_ r: CGRect) -> JSONValue {
        func z(_ x: CGFloat) -> JSONValue { .number((Double(x) * 10).rounded() / 10) }
        return .object(["x": z(r.minX), "y": z(r.minY), "width": z(r.width), "height": z(r.height)])
    }

    /// For diagnose ("geometry") and the HUD
    func snapshot(wasShown: FrameGeometry?, kinds: [FrameGeometry]?) -> JSONValue {
        var o: [String: JSONValue] = [:]
        if let g = wasShown {
            o["shown"] = (try? JSONValue.off(g)) ?? .null
            o["shown_short"] = .text(g.short)
        }
        if let kinds {
            o["kinds"] = .list(kinds.map { (try? JSONValue.off($0)) ?? .null })
            o["kinds_short"] = .list(kinds.map { .text($0.short) })
            // Interpolated frames with a different display size than the originals: the renderer scales them differently
            if let q = kinds.first(where: { $0.kind == "source" }), let z = kinds.first(where: { $0.kind == "between" }) {
                o["between_as_source"] = .bool(abs(q.displayWidth - z.displayWidth) < 0.5 && abs(q.displayHeight - z.displayHeight) < 0.5
                                                   && q.aperture == z.aperture)
            }
            o["switch_within_kind"] = .whole(kinds.reduce(0) { $0 + $1.change })
        }
        guard let (m, n) = measurement() else {
            o["layer"] = .text("no video layer in the window")
            return .object(o)
        }
        let a = wasShown.map { CGSize(width: $0.displayWidth, height: $0.displayHeight) }
        let l = Self.situation(m, display: a)
        o["screen_pt"] = .text("\(Int(m.window.width))x\(Int(m.window.height))")
        o["layer_frame"] = Self.json(m.layerView)
        o["video_rect"] = Self.json(l.video)
        o["video_rect_source"] = .text(a == nil ? "layer (no shown frame)" : "resizeAspect from the display size of the shown frame")
        o["edges"] = .object(["left": .number(l.left), "right": .number(l.right), "top": .number(l.up), "bottom": .number(l.down)])
        o["centered"] = .bool(l.isCentered)
        o["cropped"] = .object(["left": .number(l.cropped.left), "right": .number(l.cropped.right),
                                      "top": .number(l.cropped.up), "bottom": .number(l.cropped.down)])
        o["frame_edges_check"] = .bool(FrameEdgesCheck.shared.active)
        // Overscan compensation per device (task Engine 36): what the layer is currently using
        o["frame_compensation"] = FrameEdgesCheck.json(FrameEdgesCheck.shared.effective)
        o["layer_attached"] = .bool(m.isAttached)
        o["views_with_layer"] = .whole(n)
        o["gravity"] = .text(m.gravity)
        o["frame_switch"] = .whole(frameChanges)
        return .object(o)
    }

    /// One line for the HUD: "Layer 1920x1080 @ 0,0 · Video 1920x1080 · Margins 0/0/0/0"
    func hudLine(wasShown: FrameGeometry?) -> String? {
        guard let (m, n) = measurement() else { return nil }
        let l = Self.situation(m, display: wasShown.map { CGSize(width: $0.displayWidth, height: $0.displayHeight) })
        func f(_ x: CGFloat) -> String { String(Int(x.rounded())) }
        func g(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
        var s = "Window \(f(m.window.width))×\(f(m.window.height)) · Layer \(f(m.layerView.width))×\(f(m.layerView.height)) @ \(f(m.layerView.minX)),\(f(m.layerView.minY))"
            + " · Video \(f(l.video.width))×\(f(l.video.height)) · Margins l\(g(l.left)) r\(g(l.right)) t\(g(l.up)) b\(g(l.down))"
        if !l.isCentered { s += " · NOT CENTERED" }
        if !m.isAttached { s += " · layer elsewhere" }
        if n > 1 { s += " · \(n) views" }
        return s
    }
}
