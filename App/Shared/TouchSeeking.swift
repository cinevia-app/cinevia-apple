import CineviaEngine
import SwiftUI

// Seeking with the Siri Remote's touch surface (tvOS), as in Apple's TV app, while the control bar is not visible:
// - Click on the right/left edge of the surface (or ring): +/- skip interval (default 10 s)
// - Swipe right/left: the same
// - Press and hold the edge: seeks with acceleration (30, 60, 120, 240, 480 s per second, twice as fast every 1.5 s)
//   with a preview of the target time; releasing jumps there
// - Swipe down: chapter bar; in it the arrows move the focus, a click jumps to the chapter
// Active only when nothing else needs the arrows (bar, tracks, chapters, "Next Episode" card); then the
// invisible touch surface in playback holds the focus.

@Observable @MainActor
final class TouchSeeking {
    static let shared = TouchSeeking()

    /// Target time while holding (preview); nil otherwise
    private(set) var preview: Double?
    /// Direction of the hold: +1 forward, -1 back
    private(set) var direction = 0
    /// Current speed while holding (seconds of film per second)
    private(set) var tempo: Double = 0
    /// Last gesture (for get_view and tests): "click+", "swipe-", "hold+ 2:10" …
    private(set) var last: String?
    @ObservationIgnored var active = false
    @ObservationIgnored weak var engine: PlaybackEngine?
    @ObservationIgnored var step: () -> Int = { 10 }
    @ObservationIgnored private var tick: Task<Void, Never>?

    func step(_ r: Int, touchGesture: String) {
        jump(r, seconds: step(), touchGesture: touchGesture)
    }

    /// Last jump (display, get_view jump, HUD): direction, total seconds, gesture; several in a row
    /// in the same direction add up ("+30 s"). Name from the time when it existed only for the double tap.
    private(set) var doubleTap: DoubleTapState?
    /// For the HUD: the last jump with time of day (remains after the display is hidden)
    private(set) var lastJump: (snapshot: DoubleTapState, scheduled_at: Date)?
    @ObservationIgnored private var doubleTapHide: Task<Void, Never>?

    /// Double tap (iOS) left/right: skip interval
    func handleDoubleTap(_ r: Int, step: Int) {
        jump(r, seconds: step, touchGesture: "double_tap")
    }

    /// A jump by `seconds` in direction `r`, the same on all platforms: click and swipe on the touch surface
    /// (tvOS), double tap (iOS), arrow key and Shift-arrow (Mac, iPad with keyboard). Shows "+10 s" at the side
    /// (shown for 1.2 s), several in a row add up.
    func jump(_ r: Int, seconds: Int, touchGesture: String) {
        guard let engine, r != 0, seconds > 0 else { return }
        engine.skip(by: Double(r * seconds))
        last = "\(touchGesture)\(r > 0 ? "+" : "-")"
        let sum = (doubleTap?.direction == r ? doubleTap!.seconds : 0) + seconds
        let new = DoubleTapState(direction: r, seconds: sum, touchGesture: touchGesture)
        withAnimation(.easeOut(duration: 0.15)) { doubleTap = new }
        lastJump = (new, Date())
        doubleTapHide?.cancel()
        doubleTapHide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation { self?.doubleTap = nil }
        }
    }

    /// For HUD and get_view: "+10 s (key)"
    static func text(_ d: DoubleTapState) -> String {
        "\(d.direction > 0 ? "+" : "−")\(d.seconds) s (\(d.touchGesture))"
    }

    /// Swiping on the picture (iOS): the target time follows the finger, releasing jumps
    func move(_ target: Double, from start: Double) {
        guard let engine else { return }
        preview = min(max(0, target), max(0, engine.duration - 1))
        direction = target >= start ? 1 : -1
        tempo = 0
    }

    func dragEnded() {
        guard let v = preview, let engine else { return }
        let d = v - engine.currentTime
        engine.seek(to: v)
        last = "swipe\(d >= 0 ? "+" : "-") \(TimeFormat.text(abs(d)))"
        preview = nil
        direction = 0
    }

    func holdBegins(_ r: Int) {
        guard let engine else { return }
        direction = r
        preview = engine.currentTime
        tempo = 30
        tick?.cancel()
        let beginning = Date()
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let v = self.preview, let engine = self.engine else { return }
                let t = Date().timeIntervalSince(beginning)
                self.tempo = min(480, 30 * pow(2, (t / 1.5).rounded(.down)))
                self.preview = min(max(0, v + Double(self.direction) * self.tempo * 0.1), max(0, engine.duration - 1))
            }
        }
    }

    func holdEnds(cancel: Bool = false) {
        tick?.cancel()
        tick = nil
        guard let v = preview, let engine else { preview = nil; return }
        let d = v - engine.currentTime
        if !cancel { engine.seek(to: v) }
        last = "hold\(direction > 0 ? "+" : "-") \(TimeFormat.text(abs(d)))"
        preview = nil
        direction = 0
        tempo = 0
    }
}

struct DoubleTapState: Equatable {
    var direction: Int
    var seconds: Int
    /// klick, wisch, doppeltipp, taste, taste_umschalt
    var touchGesture = "double_tap"
}

/// Preview while holding: target time large, below it the distance and the speed. Identifier `spul_vorschau`.
struct ScrubPreview: View {
    @Environment(PlaybackEngine.self) private var engine
    let target: Double
    let direction: Int
    let tempo: Double

    var body: some View {
        let d = target - engine.currentTime
        VStack(spacing: 8) {
            Label(TimeFormat.text(target), systemImage: direction > 0 ? "forward.fill" : "backward.fill")
                .font(.system(size: 64, weight: .semibold).monospacedDigit())
            Group {
                if tempo > 0 {
                    Text("\(d >= 0 ? "+" : "−")\(TimeFormat.text(abs(d))) · \(Int(tempo))×")
                } else {
                    Text(verbatim: "\(d >= 0 ? "+" : "−")\(TimeFormat.text(abs(d)))")
                }
            }
                .font(.title3.monospacedDigit())
                .foregroundStyle(.secondaryText)
        }
        .padding(.horizontal, 40).padding(.vertical, 24)
        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .identifier("seek_preview")
    }
}

#if os(tvOS)
/// Recognizer on the window for holding left/right. Click and swipe arrive at playback as a move command
/// (`onMoveCommand`; a tap recognizer on the window did not get the arrows in the Simulator)
@MainActor
final class TouchSeekRecognizer: NSObject, UIGestureRecognizerDelegate {
    private var recognizers: [UIGestureRecognizer] = []

    func append(_ window: UIWindow) {
        detach()
        for (key, r) in [(UIPress.PressType.rightArrow, 1), (.leftArrow, -1)] {
            let hold = UILongPressGestureRecognizer(target: self, action: r > 0 ? #selector(holdRight(_:)) : #selector(holdLeft(_:)))
            hold.allowedPressTypes = [NSNumber(value: key.rawValue)]
            hold.minimumPressDuration = 0.5
            for g in [hold] as [UIGestureRecognizer] {
                g.delegate = self
                window.addGestureRecognizer(g)
                recognizers.append(g)
            }
        }
    }

    func detach() {
        for g in recognizers { g.view?.removeGestureRecognizer(g) }
        recognizers = []
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { TouchSeeking.shared.active }

    @objc private func holdRight(_ g: UILongPressGestureRecognizer) { hold(g, 1) }
    @objc private func holdLeft(_ g: UILongPressGestureRecognizer) { hold(g, -1) }

    private func hold(_ g: UILongPressGestureRecognizer, _ r: Int) {
        let t = TouchSeeking.shared
        switch g.state {
        case .began:
            t.holdBegins(r)
        case .ended: t.holdEnds()
        case .cancelled, .failed: t.holdEnds(cancel: true)
        default: break
        }
    }
}
#endif
