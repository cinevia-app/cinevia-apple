#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Darwin
import CineviaProtocol
import CineviaControl
import Foundation

/// Numbers for large catalogs (task Engine 25, item 3: 10,000 titles): launch to first tile, catalog from
/// disk and server, posters (loaded, evicted from memory, skipped, queue), scrolling. Under
/// `diagnose.library_last`; checked with `scripts/catalog-load-check.py`.
@MainActor
enum CatalogLoad {
    /// Milliseconds from process start (kernel, so including dyld and app launch) to the first visible tile
    private(set) static var firstTileMs: Double?
    /// Where the first tile came from: "disk" (cache) or "Server"
    private(set) static var firstTileFrom: String?
    private(set) static var tilesAppeared = 0

    /// Process start time according to the kernel (`kinfo_proc.p_starttime`)
    nonisolated static let processStart: Date? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000)
    }()

    /// A tile of the grid appears (onAppear)
    static func tileAppeared(list: TitleList) {
        tilesAppeared += 1
        Speed.mark(.tile)
        guard firstTileMs == nil else { return }
        firstTileMs = processStart.map { (Date().timeIntervalSince($0) * 10_000).rounded() / 10 }
        firstTileFrom = list.measurement == nil && list.measurementOnDisk != nil ? "disk" : "server"
        LaunchArguments.log("CATALOG first tile after \(firstTileMs.map { String(format: "%.0f ms", $0) } ?? "?") (\(firstTileFrom!))")
    }

    // MARK: Scrolling (control navigate scroll)

    struct ScrollJob: Equatable {
        var pointsPerS: Double
        var seconds: Double
        var nr: Int
    }

    /// Result of the last scroll job
    struct ScrollState {
        var nr = 0
        var running = false
        var seconds = 0.0
        var points = 0.0
        var atEnd = false
        /// Why the job ended: time, at_end, canceled (view task ended), none_scroll_view
        var reason: String?
        /// At the end: position, largest position and content height of the scrolled view (Mac abort, Engine 30)
        var end: String?
    }

    static var scrollState = ScrollState()

    #if os(macOS) || os(iOS)
    /// Scroll evenly until the time is up or the end is reached. Scrolls the window's largest scroll view
    /// (the grid) directly via AppKit/UIKit, like a hand: SwiftUI does not recompute any body, only the
    /// tiles that appear. Fluidity is measured as when scrolling by hand.
    static func scroll(_ a: ScrollJob) async {
        guard let r = ScrollTarget.find() else {
            scrollState.running = false
            scrollState.reason = "none_scroll_view"
            LaunchArguments.log("CATALOG scroll: no scroll view")
            return
        }
        let clock = ContinuousClock(), beginning = clock.now
        let y0 = r.y
        var atEnd = false
        // Longest gap between two steps: if the main thread stalls (Engine 30: diagnose on the Mac 1.3 s), the job's
        // time runs out without scrolling; then this records how long
        var gap = 0.0, before = 0.0
        Fluidity.shared.scroll(true)
        while !Task.isCancelled {
            let t = (clock.now - beginning) / .seconds(1)
            gap = max(gap, t - before)
            before = t
            if t >= a.seconds { break }
            let y = min(max(r.up, y0 + a.pointsPerS * t), r.atMost)
            r.y = y
            scrollState.seconds = t
            scrollState.points = abs(y - y0)
            if (a.pointsPerS > 0 && y >= r.atMost - 1) || (a.pointsPerS < 0 && y <= r.up) {
                atEnd = true
                break
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        Fluidity.shared.scroll(false)
        let reason = Task.isCancelled ? "canceled" : atEnd ? "at_end" : "time"
        let end = String(format: "y %.0f of %.0f, content %.0f, longest gap %.0f ms, %@", r.y, r.atMost, r.content,
                          gap * 1000, r.description)
        LaunchArguments.log("CATALOG scroll \(a.nr) end: \(reason) after \(String(format: "%.2f", scrollState.seconds)) s, \(end)")
        if scrollState.nr == a.nr {
            scrollState.running = false
            scrollState.atEnd = atEnd
            scrollState.reason = reason
            scrollState.end = end
        }
    }

    /// The scroll view with the tallest content in the front window
    @MainActor
    final class ScrollTarget {
        #if os(macOS)
        let viewNode: NSScrollView
        init(_ a: NSScrollView) { viewNode = a }

        static func find() -> ScrollTarget? {
            let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
            var best: NSScrollView?
            func search(_ v: NSView) {
                if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? 0) { best = s }
                for u in v.subviews { search(u) }
            }
            if let c = window?.contentView { search(c) }
            return best.map(ScrollTarget.init)
        }

        var content: CGFloat { viewNode.documentView?.frame.height ?? 0 }
        var description: String { "\(type(of: viewNode)) \(ObjectIdentifier(viewNode).hashValue & 0xffff)" + (viewNode.window == nil ? " without window" : "") }
        var up: CGFloat { -viewNode.contentInsets.top }
        var atMost: CGFloat { max(up, (viewNode.documentView?.frame.height ?? 0) - viewNode.contentView.bounds.height) }
        var y: CGFloat {
            get { viewNode.contentView.bounds.origin.y }
            set {
                viewNode.contentView.scroll(to: NSPoint(x: viewNode.contentView.bounds.origin.x, y: newValue))
                viewNode.reflectScrolledClipView(viewNode.contentView)
            }
        }
        #else
        let viewNode: UIScrollView
        init(_ a: UIScrollView) { viewNode = a }

        static func find() -> ScrollTarget? {
            let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            var best: UIScrollView?
            func search(_ v: UIView) {
                if let s = v as? UIScrollView, s.contentSize.height > (best?.contentSize.height ?? 0) { best = s }
                for u in v.subviews { search(u) }
            }
            for f in window where f.isKeyWindow { search(f) }
            return best.map(ScrollTarget.init)
        }

        var content: CGFloat { viewNode.contentSize.height }
        var description: String { "\(type(of: viewNode)) \(ObjectIdentifier(viewNode).hashValue & 0xffff)" + (viewNode.window == nil ? " without window" : "") }
        var up: CGFloat { -viewNode.adjustedContentInset.top }
        var atMost: CGFloat {
            max(up, viewNode.contentSize.height - viewNode.bounds.height + viewNode.adjustedContentInset.bottom)
        }
        var y: CGFloat {
            get { viewNode.contentOffset.y }
            set { viewNode.setContentOffset(CGPoint(x: viewNode.contentOffset.x, y: newValue), animated: false) }
        }
        #endif
    }
    #endif

    static func json(list: TitleList, poster: PosterCache?) -> JSONValue {
        func r(_ x: Double?) -> JSONValue { x.map { .number(($0 * 10).rounded() / 10) } ?? .null }
        func measurement(_ m: CatalogMeasurement?) -> JSONValue {
            guard let m else { return .null }
            return .object(["source": .text(m.source), "title": .whole(m.title), "pages": .whole(m.pages),
                            "laden_ms": r(m.loadMs), "group_ms": r(m.groupingMs), "disk_ms": r(m.diskMs)])
        }
        var o: [String: JSONValue] = [
            "first_tile_ms": r(firstTileMs), "first_tile_from": firstTileFrom.map { .text($0) } ?? .null,
            "tiles_appeared": .whole(tilesAppeared), "items": .whole(list.isGrouped.count),
            "catalog_server": measurement(list.measurement), "catalog_disk": measurement(list.measurementOnDisk),
            "scroll": .object(["nr": .whole(scrollState.nr), "running": .bool(scrollState.running), "seconds": r(scrollState.seconds),
                               "points": r(scrollState.points), "at_end": .bool(scrollState.atEnd),
                               "reason": scrollState.reason.map { .text($0) } ?? .null, "end": scrollState.end.map { .text($0) } ?? .null]),
        ]
        if let p = poster {
            o["poster"] = .object(["fetched": .whole(p.fetched), "from_disk": .whole(p.fromDisk), "confirmed": .whole(p.confirmed),
                                   "without_frame": .whole(p.withoutImage), "error": .whole(p.failure), "evicted": .whole(p.evicted),
                                   "skipped": .whole(p.skipped), "waiting": .whole(p.waiting),
                                   "waiting_max": .whole(p.pendingMax), "in_memory_mb": r(Double(p.used) / 1_048_576),
                                   "limit_mb": .whole(p.kind.memoryLimit >> 20), "wait_time_ms_max": r(p.waitTimeMsMax),
                                   "requested": .whole(p.requested)])
        }
        return .object(o)
    }
}
