import CineviaEngine
import CineviaProtocol
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Check picture edges (finding Apple TV 15, section 0, the owner's request): be sure that nothing of the movie is
/// cut off. When active, playback shows a frame exactly at the edge of the visible video picture (as
/// `VideoPlacement` measures it from layer and display size), corner marks, optionally a test pattern with arrows whose
/// tips lie on the four edges of the picture (if a tip is missing, the TV crops: overscan), and the
/// numbers for it. As a check the layer can be moved, shrunk and enlarged; the measurement follows, the
/// edges and `cropped` then show what would really lie outside the window.
///
/// Overscan compensation (owner decision 13.11.2026): "Save" stores the correction found per device
/// (`PictureCompensation`, UserDefaults of this device); it then applies to all playback, even without the check.
/// During the check the layer shows the current values; "Close" discards what is not saved.
/// "Reset" restores the default (100 % without offset) and deletes the saved correction.
@MainActor @Observable final class FrameEdgesCheck {
    static let shared = FrameEdgesCheck()

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let g = PictureCompensation.load(defaults)
        saved = g
        current = g
    }

    var active = false {
        didSet {
            guard active != oldValue else { return }
            // Closing discards what is not saved
            if !active { current = saved }
            VideoPlacement.shared.relayout()
        }
    }
    /// Test pattern (grid, center, arrows on all four edges)
    var pattern = true
    /// Saved correction of this device (default: none)
    private(set) var saved: PictureCompensation { didSet { if saved != oldValue { VideoPlacement.shared.relayout() } } }
    /// Values of the check (from the saved correction, changed with the buttons)
    private(set) var current: PictureCompensation { didSet { if current != oldValue { VideoPlacement.shared.relayout() } } }

    /// Offset of the layer in points, x to the right, y downward
    var offsetX: Double { current.offsetX }
    var offsetY: Double { current.offsetY }
    /// Size of the layer in percent of the window (around the center)
    var size: Double { current.size }

    static let sizeRange = PictureCompensation.sizeRange
    static let offsetLimit = PictureCompensation.offsetLimit
    /// Button steps
    static let offsetStep = 4.0
    static let sizeStep = 1.0

    /// Values of the check differ from the default
    var isModified: Bool { !current.isStandard }
    /// Values of the check differ from the saved correction
    var isUnsaved: Bool { current != saved }
    /// What the layer is using right now: in the check the current values, otherwise the saved correction
    var effective: PictureCompensation { active ? current : saved }

    /// Frame of the video layer in the `bounds` of its view. `yDown`: false for AppKit (origin bottom left).
    func frame(in b: CGRect, yDown: Bool = true) -> CGRect { effective.frame(in: b, yDown: yDown) }

    func set(offsetX x: Double? = nil, offsetY y: Double? = nil, size g: Double? = nil) {
        current = current.with(offsetX: x, offsetY: y, size: g)
    }

    /// Save the current values as this device's correction
    func save() {
        saved = current
        saved.save(defaults)
    }

    /// Default (100 %, without offset), also the saved correction
    func reset() {
        current = .standard
        saved = .standard
        PictureCompensation.standard.save(defaults)
    }

    /// Short form for panel and settings: "Offset 4, -8 · Size 96 %"
    static func text(_ a: PictureCompensation) -> String {
        "Offset \(number(a.offsetX)), \(number(a.offsetY)) · Size \(number(a.size)) %"
    }

    static func json(_ a: PictureCompensation) -> JSONValue {
        .object(["offset_x": .number(a.offsetX), "offset_y": .number(a.offsetY), "size": .number(a.size),
                 "standard": .bool(a.isStandard)])
    }

    /// For the control (`get_frame_edges`/`set_frame_edges`): setting, position of layer and picture, edges,
    /// cropped parts, shown picture and screen
    func snapshot(wasShown: FrameGeometry?) -> JSONValue {
        var o: [String: JSONValue] = [
            "active": .bool(active), "pattern": .bool(pattern),
            "offset_x": .number(offsetX), "offset_y": .number(offsetY), "size": .number(size),
            "modified": .bool(isModified),
            // Overscan compensation per device (task Engine 36): saved, whether the values differ from it, what applies
            "saved": Self.json(saved), "unsaved": .bool(isUnsaved),
            "compensation_saved": .bool(!saved.isStandard), "effective": Self.json(effective),
            "screen": .text(Self.display()),
        ]
        if let g = wasShown {
            o["source"] = .text("\(g.width)x\(g.height)")
            o["par"] = .text(g.par ?? g.parFrame ?? "1:1")
            o["aperture"] = g.aperture.map { .text($0) } ?? (g.apertureImage.map { .text($0) } ?? .null)
            o["shown"] = .text(Self.number(g.displayWidth) + "x" + Self.number(g.displayHeight))
            o["shown_short"] = .text(g.short)
        } else {
            o["shown"] = .null
        }
        if let (m, _) = VideoPlacement.shared.measurement() {
            let l = VideoPlacement.situation(m, display: wasShown.map { CGSize(width: $0.displayWidth, height: $0.displayHeight) })
            o["window"] = .text("\(Int(m.window.width))x\(Int(m.window.height))")
            o["layer"] = VideoPlacement.json(m.layerView)
            o["video"] = VideoPlacement.json(l.video)
            o["edges"] = .object(["left": .number(l.left), "right": .number(l.right), "top": .number(l.up), "bottom": .number(l.down)])
            o["cropped"] = .object(["left": .number(l.cropped.left), "right": .number(l.cropped.right),
                                          "top": .number(l.cropped.up), "bottom": .number(l.cropped.down)])
            o["nothing_cropped"] = .bool(l.cropped.isNone)
            o["centered"] = .bool(l.isCentered)
        } else {
            o["layer"] = .text("no video layer in the window")
        }
        return .object(o)
    }

    /// Screen in pixels with scaling, e.g. "3840x2160 px (scaling 2)"
    static func display() -> String {
        #if os(macOS)
        guard let s = NSScreen.main else { return "-" }
        let f = s.backingScaleFactor
        return "\(Int(s.frame.width * f))x\(Int(s.frame.height * f)) px (scaling \(number(f)))"
        #else
        let s = UIScreen.main
        return "\(Int(s.nativeBounds.width))x\(Int(s.nativeBounds.height)) px (scaling \(number(s.nativeScale)))"
        #endif
    }

    static func number(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
}

/// Frame, corner marks, test pattern and panel over the video layer (during playback, while the check is active)
struct FrameEdgesView: View {
    @Environment(PlaybackEngine.self) private var engine
    @State private var wasShown: FrameGeometry?
    @State private var situation: VideoPlacement.Situation?
    @State private var measurement: VideoPlacement.MeasurementRun?
    private var p: FrameEdgesCheck { .shared }
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if let situation, let measurement {
                    // Window points (VideoLage) into points of this view
                    let video = situation.video.offsetBy(dx: -origin.x, dy: -origin.y)
                    let layerView = measurement.layerView.offsetBy(dx: -origin.x, dy: -origin.y)
                    Drawing(video: video, layerView: layerView, pattern: p.pattern, line: 1 / max(displayScale, 1))
                        .allowsHitTesting(false)
                }
                MeasurementPanel(situation: situation, measurement: measurement, wasShown: wasShown)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .task {
            // Numbers twice per second (layer, shown picture); the layer follows offset and size immediately
            while !Task.isCancelled {
                let d = await engine.diagnostics()
                wasShown = d.displayedGeometry
                measurement = VideoPlacement.shared.measurement()?.0
                situation = measurement.map { VideoPlacement.situation($0, display: wasShown.map { CGSize(width: $0.displayWidth, height: $0.displayHeight) }) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Frame 1 pixel inside the edge of the video picture, corner marks, layer dashed, test pattern
    struct Drawing: View {
        let video: CGRect
        let layerView: CGRect
        let pattern: Bool
        let line: CGFloat
        static let color = Color(red: 1, green: 0.2, blue: 0.8)
        static let corner: CGFloat = 60

        var body: some View {
            Canvas { k, _ in
                // Layer (dashed) if it differs from the picture (bars with a different aspect ratio)
                if abs(layerView.width - video.width) > 1 || abs(layerView.height - video.height) > 1 {
                    k.stroke(Path(layerView.insetBy(dx: line / 2, dy: line / 2)), with: .color(.gray),
                             style: StrokeStyle(lineWidth: line * 2, dash: [8, 6]))
                }
                if pattern {
                    var raster = Path()
                    for i in 1..<10 {
                        let x = video.minX + video.width * CGFloat(i) / 10
                        let y = video.minY + video.height * CGFloat(i) / 10
                        raster.move(to: CGPoint(x: x, y: video.minY)); raster.addLine(to: CGPoint(x: x, y: video.maxY))
                        raster.move(to: CGPoint(x: video.minX, y: y)); raster.addLine(to: CGPoint(x: video.maxX, y: y))
                    }
                    k.stroke(raster, with: .color(.white.opacity(0.35)), lineWidth: line)
                    // Arrows: tip exactly on the edge, three per side (center and quarters)
                    let l = min(video.width, video.height) * 0.06
                    for t in [0.25, 0.5, 0.75] as [CGFloat] {
                        let x = video.minX + video.width * t, y = video.minY + video.height * t
                        // White with black outline: visible on any picture content
                        for p in [Self.arrow(peak: CGPoint(x: x, y: video.minY), direction: CGVector(dx: 0, dy: -1), length: l),
                                  Self.arrow(peak: CGPoint(x: x, y: video.maxY), direction: CGVector(dx: 0, dy: 1), length: l),
                                  Self.arrow(peak: CGPoint(x: video.minX, y: y), direction: CGVector(dx: -1, dy: 0), length: l),
                                  Self.arrow(peak: CGPoint(x: video.maxX, y: y), direction: CGVector(dx: 1, dy: 0), length: l)] {
                            k.fill(p, with: .color(.white))
                            k.stroke(p, with: .color(.black), lineWidth: line * 2)
                        }
                    }
                    var middle = Path()
                    middle.move(to: CGPoint(x: video.midX - l, y: video.midY)); middle.addLine(to: CGPoint(x: video.midX + l, y: video.midY))
                    middle.move(to: CGPoint(x: video.midX, y: video.midY - l)); middle.addLine(to: CGPoint(x: video.midX, y: video.midY + l))
                    k.stroke(middle, with: .color(Self.color), lineWidth: line * 2)
                }
                // Frame inside at the edge: the outer pixel row of the picture, behind it a black row (contrast)
                k.stroke(Path(video.insetBy(dx: line * 1.5, dy: line * 1.5)), with: .color(.black), lineWidth: line)
                k.stroke(Path(video.insetBy(dx: line / 2, dy: line / 2)), with: .color(Self.color), lineWidth: line)
                // Corner marks (thick, inside)
                let e = min(Self.corner, video.width / 4, video.height / 4), d = line * 4
                var corners = Path()
                for (x, y, sx, sy) in [(video.minX, video.minY, 1.0, 1.0), (video.maxX, video.minY, -1.0, 1.0),
                                       (video.minX, video.maxY, 1.0, -1.0), (video.maxX, video.maxY, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                    corners.addRect(CGRect(x: sx > 0 ? x : x - e, y: sy > 0 ? y : y - d, width: e, height: d))
                    corners.addRect(CGRect(x: sx > 0 ? x : x - d, y: sy > 0 ? y : y - e, width: d, height: e))
                }
                k.fill(corners, with: .color(Self.color))
                k.stroke(corners, with: .color(.black), lineWidth: line)
            }
        }

        static func arrow(peak s: CGPoint, direction r: CGVector, length l: CGFloat) -> Path {
            // Triangle with the tip at s, base l behind the tip (inward)
            let b = CGPoint(x: s.x - r.dx * l, y: s.y - r.dy * l)
            let q = CGVector(dx: -r.dy * l * 0.45, dy: r.dx * l * 0.45)
            var p = Path()
            p.move(to: s)
            p.addLine(to: CGPoint(x: b.x + q.dx, y: b.y + q.dy))
            p.addLine(to: CGPoint(x: b.x - q.dx, y: b.y - q.dy))
            p.closeSubpath()
            return p
        }
    }

    /// Numbers and buttons (remote: focus and click; touch; mouse)
    struct MeasurementPanel: View {
        let situation: VideoPlacement.Situation?
        let measurement: VideoPlacement.MeasurementRun?
        let wasShown: FrameGeometry?
        private var p: FrameEdgesCheck { .shared }

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Check picture edges").font(.headline)
                ForEach(lines, id: \.self) { Text(verbatim: $0) }
                    .font(.system(.caption, design: .monospaced))
                Text("If all arrowheads are visible, nothing is cut off. If one is missing, the screen crops the picture (overscan). “Save” keeps the correction for all playback on this device.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                buttonList
            }
            .padding(16)
            .frame(maxWidth: Self.width)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .identifier("frame_edges")
            #if os(tvOS)
            .onExitCommand { p.active = false }
            #endif
        }

        #if os(tvOS)
        static let width: CGFloat = 900
        #else
        static let width: CGFloat = 460
        #endif

        var lines: [String] {
            var z: [String] = []
            func f(_ x: CGFloat) -> String { FrameEdgesCheck.number(Double(x)) }
            if let g = wasShown {
                z.append("Source \(g.width)×\(g.height) · PAR \(g.par ?? g.parFrame ?? "1:1") · aperture \(g.aperture ?? g.apertureImage ?? "-")")
                z.append("Shown \(FrameEdgesCheck.number(g.displayWidth))×\(FrameEdgesCheck.number(g.displayHeight))")
            } else {
                z.append("No picture shown yet")
            }
            if let m = measurement, let l = situation {
                z.append("Window \(f(m.window.width))×\(f(m.window.height)) · layer \(f(m.layerView.width))×\(f(m.layerView.height)) @ \(f(m.layerView.minX)),\(f(m.layerView.minY))")
                z.append("Video \(f(l.video.width))×\(f(l.video.height)) @ \(f(l.video.minX)),\(f(l.video.minY))")
                z.append("Edges l\(f(l.left)) r\(f(l.right)) t\(f(l.up)) b\(f(l.down))")
                let a = l.cropped
                z.append(a.isNone ? "Cropped: nothing"
                         : "CROPPED l\(f(a.left)) r\(f(a.right)) t\(f(a.up)) b\(f(a.down))")
            } else {
                z.append("No video layer in the window")
            }
            z.append("Screen \(FrameEdgesCheck.display())")
            z.append(FrameEdgesCheck.text(p.current))
            // Overscan compensation per device: what is saved and whether the values differ from it
            z.append((p.saved.isStandard ? "Saved: nothing (100 %)" : "Saved: " + FrameEdgesCheck.text(p.saved))
                     + (p.isUnsaved ? " · CHANGE NOT SAVED" : ""))
            return z
        }

        var buttonList: some View {
            let s = FrameEdgesCheck.offsetStep, g = FrameEdgesCheck.sizeStep
            return VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    buttonNode("arrow.left", "Move left", "frame_edges_links") { p.set(offsetX: p.offsetX - s) }
                    buttonNode("arrow.right", "Move right", "frame_edges_right") { p.set(offsetX: p.offsetX + s) }
                    buttonNode("arrow.up", "Move up", "frame_edges_high") { p.set(offsetY: p.offsetY - s) }
                    buttonNode("arrow.down", "Move down", "frame_edges_down") { p.set(offsetY: p.offsetY + s) }
                    buttonNode("minus.magnifyingglass", "Smaller", "frame_edges_smaller") { p.set(size: p.size - g) }
                    buttonNode("plus.magnifyingglass", "Larger", "frame_edges_larger") { p.set(size: p.size + g) }
                }
                HStack(spacing: 8) {
                    Button(p.pattern ? "Pattern off" : "Pattern on") { p.pattern.toggle() }
                        .identifier("frame_edges_pattern")
                    Button("Save") { p.save() }
                        .disabled(!p.isUnsaved)
                        .identifier("frame_edges_save")
                    Button("Reset") { p.reset() }
                        .disabled(!p.isModified && p.saved.isStandard)
                        .identifier("frame_edges_reset")
                    Button("Close") { p.active = false }
                        .identifier("frame_edges_quit")
                }
            }
        }

        func buttonNode(_ image: String, _ name: LocalizedStringKey, _ id: String, _ tun: @escaping () -> Void) -> some View {
            Button(action: tun) { Image(systemName: image) }
                .accessibilityLabel(Text(name))
                .identifier(id)
                #if os(macOS)
                .buttonRepeatBehavior(.enabled)
                #endif
        }
    }
}
