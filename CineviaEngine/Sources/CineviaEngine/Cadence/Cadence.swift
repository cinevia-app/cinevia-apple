import Foundation

/// Cadence: how the frames of a piece of content (say 25 fps) land on the clock of a display (say 120 Hz).
///
/// Three parts:
/// - `Cadence.simulate`: clock mock. A display at `hz` shows, at every tick, the newest frame that is due and ready.
///   Frames that never sit on a tick count as dropped (like the renderer's `numberOfDroppedFrames`).
///   This lets us check without a device which timestamps, tolerances and ready times drop frames.
/// - `Cadence.Stats`: from measured times of frame changes (HUD: change of the displayed buffer per tick) the
///   intervals, their spread and the pattern in ticks ("5 5 5 5 4" for 25 fps at 120 Hz).
/// - `Cadence.displayRate`: which frame rate the display should run for a piece of content (integer multiple,
///   ProMotion and tvOS "Match Frame Rate").
public enum Cadence {
    /// A frame for the mock: presentation time and when it is ready at the renderer (both in seconds)
    public struct Frame: Sendable, Equatable {
        public var pts: Double
        public var ready: Double
        public init(pts: Double, ready: Double = -.infinity) { self.pts = pts; self.ready = ready }
    }

    /// How the display maps the presentation time onto its clock
    public enum Rounding: String, Sendable, CaseIterable {
        /// on the first tick at or after the presentation time (frame never early)
        case following
        /// on the nearest tick (frame up to half a tick early)
        case next
    }

    public struct Outcome: Sendable, Equatable {
        public var wasShown = 0
        public var discarded = 0
        /// Ticks at which a new frame appeared
        public var change: [Double] = []
        public var statsSnapshot: Stats
    }

    /// Clock mock: shows `images` (sorted by PTS) on a display at `hz` from `phase` (seconds) up to the last frame
    /// plus one frame interval. `leadIn`: a frame must be ready this long before the tick (composition), otherwise
    /// it only comes at the next tick (or not at all if a newer one is already due there).
    /// `onlyEveryNth`: the display only takes a new frame on every nth tick (composition at a lower rate).
    public static func simulate(_ images: [Frame], hz: Double, phase: Double = 0, rounding: Rounding = .following,
                                 leadIn: Double = 0, onlyEveryNth: Int = 1) -> Outcome {
        let b = images.sorted { $0.pts < $1.pts }
        guard hz > 0, let first = b.first, let last = b.last else { return Outcome(statsSnapshot: Stats([], hz: hz)) }
        let period = 1 / hz
        let tolerance = rounding == .next ? period / 2 : 1e-9
        var k = Int(((first.pts - phase) / period).rounded(.down)) - 1
        let end = last.pts + period * 8
        var next = 0
        var wasShown = Set<Int>()
        var current: Int?
        var change: [Double] = []
        let n = max(1, onlyEveryNth)
        while true {
            let t = phase + Double(k) * period
            if t > end { break }
            if k % n == 0 {
                // newest frame that is due and ready
                var choice: Int?
                var i = next
                while i < b.count, b[i].pts <= t + tolerance {
                    if b[i].ready <= t - leadIn { choice = i }
                    i += 1
                }
                if let w = choice, w != current, (current ?? -1) < w {
                    current = w
                    wasShown.insert(w)
                    change.append(t)
                    next = w + 1
                }
            }
            k += 1
        }
        var e = Outcome(statsSnapshot: Stats(change, hz: hz))
        e.wasShown = wasShown.count
        e.discarded = b.count - wasShown.count
        e.change = change
        return e
    }

    /// Frames on a fixed grid: `count` frames at `rate` from `start`, ready `burst` seconds before their time
    public static func raster(rate: Double, count: Int, start: Double = 0, burst: Double = 1) -> [Frame] {
        (0..<count).map { i in let t = start + Double(i) / rate; return Frame(pts: t, ready: t - burst) }
    }

    /// Numbers for the times at which a new frame appeared
    public struct Stats: Sendable, Equatable, Codable {
        /// Intervals between frame changes in ms
        public var count: Int
        public var meanMs: Double
        public var spreadMs: Double
        public var smallestMs: Double
        public var largestMs: Double
        /// Frame changes per second
        public var framesPerSecond: Double
        /// Intervals in display ticks, most frequent first ("5:4 4:1" = four times 5 ticks, once 4)
        public var pattern: String
        /// Ticks per frame in the order they occur (the last twelve at most), e.g. "5 5 5 5 4"
        public var episode: String

        public init(_ times: [Double], hz: Double?) {
            let a = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
            count = a.count
            guard !a.isEmpty else {
                meanMs = 0; spreadMs = 0; smallestMs = 0; largestMs = 0; framesPerSecond = 0; pattern = ""; episode = ""
                return
            }
            let m = a.reduce(0, +) / Double(a.count)
            meanMs = m
            spreadMs = (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
            smallestMs = a.min()!
            largestMs = a.max()!
            framesPerSecond = m > 0 ? 1000 / m : 0
            if let hz, hz > 0 {
                let ticks = a.map { max(1, Int(($0 * hz / 1000).rounded())) }
                var h: [Int: Int] = [:]
                for t in ticks { h[t, default: 0] += 1 }
                pattern = h.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }
                    .map { "\($0.key):\($0.value)" }.joined(separator: " ")
                episode = ticks.suffix(12).map(String.init).joined(separator: " ")
            } else {
                pattern = ""; episode = ""
            }
        }

        /// Uniform: every frame the same number of ticks (spread under a quarter tick)
        public func isUniform(hz: Double) -> Bool { count > 0 && spreadMs < 250 / hz }
    }

    // MARK: - Display rate

    /// Display frame rate for a piece of content: the largest integer multiple of the content rate the display can do
    /// (`maxHz`, 120 with ProMotion), at least `minHz`. Without a matching multiple nil (the display then stays as it
    /// is). 25 → 100 at 120 Hz, 50 at 60 Hz; 23.976 → 119.88; 24 → 120; 29.97 → 119.88; 50 → 100; 59.94 → 119.88.
    /// `fixed`: rates the display can run as fixed modes (e.g. 60 Hz without ProMotion); then only a multiple from those.
    public static func displayRate(content: Double, maxHz: Double, minHz: Double = 23, fixed: [Double]? = nil) -> Double? {
        guard content > 1, maxHz > 0 else { return nil }
        if let fixed {
            // multiple among the fixed rates, highest first (deviation under 0.02 %)
            return fixed.sorted(by: >).first { r in
                let k = (r / content).rounded()
                return k >= 1 && abs(r - k * content) / r < 0.0002
            }
        }
        var k = (maxHz * 1.0005 / content).rounded(.down)
        while k >= 1 {
            let r = k * content
            if r >= minHz { return r }
            k -= 1
        }
        return nil
    }

    /// Rates a ProMotion panel runs (Apple, "Optimizing iPhone and iPad apps to support ProMotion displays"):
    /// iPad Pro 120, 60, 40, 30, 24 Hz; iPhone additionally 80 and 48 Hz (and rates below 24 Hz that do not matter for
    /// video). 100 Hz and 50 Hz do not exist, and an app cannot force a rate: it states a preference, the system picks
    /// the nearest rate of the panel (finding iPad 9: preferred 100 Hz, display 119.93 Hz).
    public static let panelIPad: [Double] = [120, 60, 40, 30, 24]
    public static let panelIPhone: [Double] = [120, 80, 60, 48, 40, 30, 24]

    /// Rate of a panel with fixed steps for a piece of content: the highest step that is an integer multiple. The
    /// NTSC rates (23.976, 29.97, 59.94) count as matching on the round steps (deviation 0.1 %: one extra tick per
    /// 1000 frames; finding iPad 8: 59.94/s at 119.93 Hz, cadence 2:2 at 99 %). Without a matching step nil.
    public static func panelRate(content: Double, panel: [Double], tolerance: Double = 0.0015) -> Double? {
        guard content > 1 else { return nil }
        return panel.sorted(by: >).first { r in
            let k = (r / content).rounded()
            return k >= 1 && abs(r - k * content) / r < tolerance
        }
    }

    /// Ticks per frame for display `hz` and content `content` (4.8 at 120/25): an integer means uniform
    public static func ticksPerFrame(hz: Double, content: Double) -> Double { content > 0 ? hz / content : 0 }

    /// Can be shown uniformly: every frame the same number of ticks (deviation under 0.02 %)
    public static func matches(hz: Double, content: Double) -> Bool {
        let q = ticksPerFrame(hz: hz, content: content)
        return q >= 1 && abs(q - q.rounded()) < q * 0.0002
    }
}
