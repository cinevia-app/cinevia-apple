import CineviaProtocol
import CineviaControl
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

// Where is what in the window (task Engine 47, build 12): `get_view` reports the frame of the focused element
// (`fokus_rahmen`) and, where the view reports it, `frame` per element. With that a cockpit can draw the focus into the
// screenshot and map clicks in the screenshot to an element; `fokus_bewegen` uses it to find the neighbor in a direction.

/// Frames of the elements in the window (points, origin top left). Every element with an identifier puts an empty,
/// invisible marker (UIView/NSView) behind itself; the store holds them weakly and only queries their position when
/// reading. That way the frame is also correct in lists that UIKit scrolls (SwiftUI does not report a changed position
/// there), and nothing is computed while scrolling.
@MainActor
final class ViewFrameStore {
    static let shared = ViewFrameStore()
    private var markers: [String: [WeakMarker]] = [:]
    private var sinceCleanup = 0

    private struct WeakMarker { weak var marker: ViewFrameMarker.Surface? }

    func report(_ id: String, _ marker: ViewFrameMarker.Surface) {
        var l = (markers[id] ?? []).filter { $0.marker != nil && $0.marker !== marker }
        l.append(WeakMarker(marker: marker))
        markers[id] = l
        sinceCleanup += 1
        if sinceCleanup > 500 {
            sinceCleanup = 0
            markers = markers.compactMapValues { l in
                let rest = l.filter { $0.marker != nil }
                return rest.isEmpty ? nil : rest
            }
        }
    }

    /// Frame of the element in the `get_view_image` window if it is there (at least 2 points visible). If the identifier
    /// exists more than once (page under a card), the marker in the topmost shown view wins.
    func frame(_ id: String) -> CGRect? {
        var best: CGRect?
        for m in markers[id] ?? [] {
            guard let v = m.marker, let (r, up) = v.inWindow() else { continue }
            if up { return r }
            best = best ?? r
        }
        return best
    }

    #if os(tvOS)
    /// Asks the element itself to take focus (its own FocusState), for views without focus syncing. Whether tvOS
    /// grants the focus is only shown by the focus engine.
    func setFocus(_ id: String) {
        var fallback: (() -> Void)?
        for m in markers[id] ?? [] {
            guard let v = m.marker, let (_, up) = v.inWindow() else { continue }
            if up { v.takeFocus?(); return }
            fallback = fallback ?? v.takeFocus
        }
        fallback?()
    }
    #endif

    /// All identifiers with a frame in the topmost shown view, including those `get_view` does not list.
    func allOnTop() -> [(String, ViewState.ViewFrame)] {
        var off: [(String, ViewState.ViewFrame)] = []
        for (id, l) in markers {
            for m in l {
                guard let v = m.marker, let (r, up) = v.inWindow(), up else { continue }
                off.append((id, ViewState.ViewFrame(x: r.minX, y: r.minY, width: r.width, height: r.height)))
                break
            }
        }
        return off
    }

    func visible(_ id: String) -> ViewState.ViewFrame? {
        frame(id).map { ViewState.ViewFrame(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    }
}

/// Empty marker behind an element: takes on its size, draws nothing, accepts no input and no focus.
struct ViewFrameMarker {
    let id: String
    var takeFocus: (() -> Void)?

    #if os(macOS)
    final class Surface: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }

        /// Frame in the window's content (origin top left) and whether the marker lies in the topmost view.
        func inWindow() -> (CGRect, Bool)? {
            guard let w = window, w.isVisible, let content = w.contentView, !isHiddenOrHasHiddenAncestor,
                  bounds.width > 0, bounds.height > 0 else { return nil }
            let r = convert(bounds, to: nil), i = content.convert(content.bounds, to: nil)
            let k = CGRect(x: r.minX - i.minX, y: i.maxY - r.maxY, width: r.width, height: r.height)
            let s = k.intersection(CGRect(origin: .zero, size: i.size))
            guard !s.isNull, s.width >= 2, s.height >= 2 else { return nil }
            return (k, w.attachedSheet == nil)
        }
    }
    #else
    final class Surface: UIView {
        var takeFocus: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("code only") }

        /// Frame in the window and whether the marker lies in the topmost shown view.
        func inWindow() -> (CGRect, Bool)? {
            guard let w = window, bounds.width > 0, bounds.height > 0 else { return nil }
            var v: UIView? = self
            while let x = v {
                if x.isHidden || x.alpha < 0.01 { return nil }
                v = x.superview
            }
            let r = convert(bounds, to: w)
            let s = r.intersection(w.bounds)
            guard !s.isNull, s.width >= 2, s.height >= 2 else { return nil }
            var vc = w.rootViewController
            while let up = vc?.presentedViewController, !up.isBeingDismissed { vc = up }
            return (r, vc?.viewIfLoaded.map { isDescendant(of: $0) } ?? true)
        }
    }
    #endif
}

#if os(macOS)
extension ViewFrameMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        ViewFrameStore.shared.report(id, v)
        return v
    }

    func updateNSView(_ v: Surface, context: Context) { ViewFrameStore.shared.report(id, v) }
}
#else
extension ViewFrameMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        v.takeFocus = takeFocus
        ViewFrameStore.shared.report(id, v)
        return v
    }

    func updateUIView(_ v: Surface, context: Context) {
        v.takeFocus = takeFocus
        ViewFrameStore.shared.report(id, v)
    }
}
#endif

private struct ViewFrameReporter: ViewModifier {
    let id: String
    #if os(tvOS)
    /// Own focus per element, only for setting by `fokus_bewegen` (the focus is read from the focus engine).
    /// No observation of the UI: the request comes via the marker, otherwise every step would recompute everything.
    @FocusState private var hasFocus: Bool
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.focused($hasFocus)
            .background { ViewFrameMarker(id: id, takeFocus: { hasFocus = true }).accessibilityHidden(true).allowsHitTesting(false) }
        #else
        content.background { ViewFrameMarker(id: id).accessibilityHidden(true).allowsHitTesting(false) }
        #endif
    }
}

extension View {
    /// Reports the frame of this element under its identifier from `get_view`.
    func reportViewFrame(_ id: String) -> some View { modifier(ViewFrameReporter(id: id)) }

    /// Identifier for accessibility and UI tests, plus the frame for `get_view`.
    func identifier(_ id: String) -> some View { accessibilityIdentifier(id).reportViewFrame(id) }
}

extension AppFacade {
    /// The window that `get_view_image` shows: size in points.
    func windowSize() -> CGSize {
        #if os(macOS)
        return NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView?.bounds.size ?? .zero
        #else
        return primaryWindow()?.bounds.size ?? .zero
        #endif
    }

    #if !os(macOS)
    func primaryWindow() -> UIWindow? {
        let scenePhaseChanged = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scenePhaseChanged?.windows.first(where: \.isKeyWindow) ?? scenePhaseChanged?.windows.first
    }
    #endif

    /// Enter frames and window size into the view (at the end of `viewNode()`).
    func withFrames(_ viewNode: ViewState) -> ViewState {
        var v = viewNode
        let window = windowSize()
        guard window.width > 0, window.height > 0 else { return v }
        v.windowWidth = Double(window.width)
        v.windowHeight = Double(window.height)
        for i in v.elements.indices { v.elements[i].frame = ViewFrameStore.shared.visible(v.elements[i].id) }
        // The marker's frame is exact; the focus engine (tvOS) also reports elements without an identifier, but in grids
        // offset by the safe area (80 points in the Simulator), hence only as a fallback
        if let id = v.focus ?? v.selection { v.focusFrame = v.elements.first { $0.id == id }?.frame }
        #if os(tvOS)
        if v.focusFrame == nil, let f = primaryWindow(), let r = FocusEngine.focusedRect(in: f) {
            v.focusFrame = ViewState.ViewFrame(x: r.minX, y: r.minY, width: r.width, height: r.height)
            // Views without their own focus syncing (settings, cards): the element that overlaps most with the focus
            // engine's frame is the focused one; the remembered focus of the previous page does not apply here
            var best: (String, Double)?
            let known = v.elements.compactMap { e in e.frame.map { (e.id, $0) } }
            for (id, m) in known + ViewFrameStore.shared.allOnTop().map({ ($0.0, $0.1) }) {
                let b = min(m.x + m.width, r.maxX) - max(m.x, r.minX), h = min(m.y + m.height, r.maxY) - max(m.y, r.minY)
                guard b > 0, h > 0 else { continue }
                let fraction = b * h / max(1, min(m.width * m.height, r.width * r.height))
                // With equal overlap the first one listed wins: the view's elements before the other identifiers
                if fraction > 0.5, best == nil || fraction > best!.1 { best = (id, fraction) }
            }
            v.focus = best?.0 ?? (v.elements.contains { $0.id == v.focus } ? v.focus : nil)
        }
        #endif
        return v
    }

    /// The neighbor in the direction among the view's elements that report a frame in the window; if there is none
    /// (the list would have to scroll first), the next or previous element in order. Then the focus request:
    /// tvOS via the view's FocusState (the focus engine decides, the answer reports it honestly), Mac and iPad
    /// like `navigate` with `focus` and `selection`.
    func moveFocus(_ direction: String) async throws -> JSONValue {
        guard ["left", "right", "up", "down"].contains(direction) else {
            throw ControlError("invalid_request", "direction: left, right, up or down.", status: 400)
        }
        ui.input()
        let v = viewNode()
        let previous = v.focus ?? v.selection
        var o: [String: JSONValue] = ["direction": .text(direction), "before": previous.map(JSONValue.text) ?? .null]
        func done(_ method: String, _ hint: String?) -> JSONValue {
            let n = viewNode()
            let now = n.focus ?? n.selection
            o["mode"] = .text(method)
            o["focus"] = now.map(JSONValue.text) ?? .null
            o["moved"] = .bool(now != previous)
            if let hint { o["hint"] = .text(hint) }
            if let r = n.focusFrame, let j = try? JSONValue.off(r) { o["focus_frame"] = j }
            return .object(o)
        }
        let isSelectable = v.elements.filter { $0.active && $0.kind != "text" }
        guard !isSelectable.isEmpty else { return done("order", "No elements.") }
        var withFrames = isSelectable.compactMap { e in e.frame.map { (e.id, $0) } }
        #if os(tvOS)
        // Plus identifiers in the window that get_view does not list (further rows of the settings): without them
        // the focus would stay put there. Non-selectable elements of the view (texts) stay out.
        let listed = Set(v.elements.map(\.id))
        withFrames += ViewFrameStore.shared.allOnTop().filter { !listed.contains($0.0) }
        #endif
        // Starting point: the frame of the focused element; on tvOS otherwise the frame from the focus engine (element
        // without identifier)
        var origin = v.elements.first { $0.id == previous }?.frame ?? withFrames.first { $0.0 == previous }?.1
        #if os(tvOS)
        if origin == nil { origin = v.focusFrame }
        #endif
        var targets: [String] = []
        var method = "frame"
        var hint: String?
        if let origin {
            // The best neighbor first, then the next best (tvOS does not accept every element)
            var rest = withFrames.filter { $0.0 != previous }
            while targets.count < 3, let n = origin.neighbor(direction, under: rest) {
                targets.append(n)
                rest.removeAll { $0.0 == n }
            }
        } else if let first = withFrames.min(by: { ($0.1.y, $0.1.x) < ($1.1.y, $1.1.x) }) {
            targets = [first.0]
            hint = "There was no focus with a known frame; first element in the window."
        }
        // By the order of the elements (the list scrolls there), only elements outside the window; per group
        // (identifier up to the colon) the next one: if tvOS does not accept a group, the next one gets its turn
        func inOrder() -> [String] {
            let forward = direction == "right" || direction == "down"
            let inWindow = Set(withFrames.map(\.0))
            var i = isSelectable.firstIndex { $0.id == previous }
            // Focus on an element the view does not list (such as chapter_list:<file>): its place via the frames of
            // the listed ones (the last one above); without a frame do not guess from the start (otherwise `back` came
            // next)
            if i == nil, let a = origin {
                guard let j = isSelectable.lastIndex(where: { $0.frame.map { $0.y <= a.y } ?? false }) else { return [] }
                i = j
            }
            guard let i else { return [] }
            let episode = forward ? Array(isSelectable[(i + 1)...]) : Array(isSelectable[..<(isSelectable[i].id == previous ? i : i + 1)].reversed())
            var groups = Set<String>()
            return episode.filter { !inWindow.contains($0.id) && groups.insert(String($0.id.prefix { $0 != ":" })).inserted }
                .prefix(3).map(\.id)
        }
        if targets.isEmpty {
            targets = inOrder()
            guard !targets.isEmpty else { return done("frame", "No element in direction \(direction).") }
            method = "order"
            hint = "Nothing in the window in direction \(direction); next element in order."
        }
        #if os(tvOS)
        // If tvOS accepts no neighbor in the window (text rows with identifier, scrolled list), continue in order
        if method == "frame" { targets += inOrder().filter { !targets.contains($0) } }
        var rejected: [String] = []
        for id in targets {
            // Two ways: the view's focus syncing (also scrolls there), and the element itself
            ui.focusTarget = id
            ViewFrameStore.shared.setFocus(id)
            var present = false
            for i in 0..<(method == "order" ? 24 : 12) {
                present = ui.focus == id || viewNode().focus == id
                if present { break }
                try? await Task.sleep(for: .milliseconds(50))
                if i == 5 { ViewFrameStore.shared.setFocus(id) }
            }
            if present { break }
            rejected.append(id)
        }
        if !rejected.isEmpty {
            hint = [hint, "tvOS did not accept the focus on \(rejected.joined(separator: ", "))"
                       + (rejected.count == targets.count ? " (real arrow keys only exist from outside, in the cockpit via --pyatv)." : ".")]
                .compactMap { $0 }.joined(separator: " ")
        }
        // While the list is still scrolling, the frame moves: wait until it stops (at most 0.8 s)
        var last: CGRect?
        for _ in 0..<16 {
            let r = viewNode().focusFrame.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            if r != nil, r == last { break }
            last = r
            try? await Task.sleep(for: .milliseconds(50))
        }
        return done(rejected.count == targets.count ? method : "focus_request", hint)
        #else
        _ = try await navigate(Navigation(selection: targets[0], focus: targets[0]))
        return done(method, hint)
        #endif
    }
}

#if os(tvOS)
/// The tvOS focus engine: frame of the focused element, even if it carries no identifier (system dialogs,
/// views without a marker). Attempt 24.11.2026 in the Simulator: tvOS does not accept `UIFocusSystem.requestFocusUpdate(to:)`
/// on a single focus item (only environments that already contain the focus); the change therefore goes through
/// the view's FocusState (`focusTarget`).
@MainActor
enum FocusEngine {
    static func focusedRect(in window: UIWindow) -> CGRect? {
        guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return nil }
        if let v = item as? UIView { return v.convert(v.bounds, to: window) }
        guard let room = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
        return room.convert(item.frame, to: window.coordinateSpace)
    }
}
#endif
