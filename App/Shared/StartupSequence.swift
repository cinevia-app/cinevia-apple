import CineviaControl
import Foundation

/// Staggered app startup (task Engine 11, item 3; the server's rate limit, abgleich.md 16): first the core,
/// the first catalog page and Continue Watching, then the rest (permissions, profiles, genres, watchlist, age rating,
/// identifier, reporting pending progress). Before, about ten different queries went out in the first second, several
/// of them twice; against a server with 2 requests per second that gave 429 fifteen times and one abandoned query.
///
/// Engine 21 (finding 74f4bb5 on the Mac: the deferred ones ran one after another, 300 ms apart, up to +3639 ms): after
/// the core they go out together, without slots. They now only wait for the core and for a playback start in progress
/// (`isPlaybackStarting`, at most `playbackPriority`), because playback needs none of them
/// (the server itself blocks age ratings with 403, the position comes from Continue Watching in the core). Seven queries
/// at once are far below the server's limit (20 per second, peak 60); if a server with a lower limit still hits it,
/// `RequestLimit` waits out `Retry-After` and switches to pacing for 10 s (0.4 s), and `again` catches up.
///
/// If a query at startup fails at the limit (429) despite the retries, `again` reloads it once later,
/// so no row stays empty.
@MainActor
enum StartupSequence {
    /// Core loaded (or no paired server); after that, deferred queries no longer wait
    private(set) static var coreReady = false
    /// Deferred queries wait at most this long for the core
    static let maxWait: Duration = .seconds(6)
    /// Spacing of queries after the server comes back (`serverBack`); at startup there are no slots anymore
    static let distance: Duration = .milliseconds(300)
    /// While a playback start is running (open until clock), deferred queries wait for it, at most this long
    static let playbackPriority: Duration = .seconds(3)
    /// Whether a playback is currently starting (`AppSession`); the app sets it at launch
    static var isPlaybackStarting: @MainActor () -> Bool = { false }
    private static var beginning = ContinuousClock.now
    /// Caught-up queries per name (at most once)
    private static var caughtUp = Set<String>()
    /// For diagnostics: order of the deferred ones ("genres +0.6 s")
    private(set) static var proto: [String] = []

    static func markCoreReady() {
        guard !coreReady else { return }
        coreReady = true
        let ms = Int((ContinuousClock.now - beginning) / .milliseconds(1))
        proto.append("core +\(ms) ms")
        LaunchArguments.log("STARTUP core after \(ms) ms")
    }

    /// Deferred query at startup: waits for the core (at most `maxWait`) and for a playback start in progress
    /// (at most `playbackPriority`), then immediately, at the same time as the others. After startup (core
    /// done, no playback starting) it returns immediately.
    static func deferred(_ name: String) async {
        let end = beginning + maxWait
        while !coreReady, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
        var waited = false
        let priorityUntil = ContinuousClock.now + playbackPriority
        while isPlaybackStarting(), ContinuousClock.now < priorityUntil {
            waited = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Only startup is logged (later: way back, control)
        guard proto.count < 16 else { return }
        let ms = Int((ContinuousClock.now - beginning) / .milliseconds(1))
        proto.append("\(name) +\(ms) ms" + (waited ? " (after playback start)" : ""))
    }

    /// After a loading error: if it was the rate limit (429, abandoned after the retries), trigger `load` again once
    /// after `waitFor`. Other errors stay as they are.
    static func again(_ name: String, after failure: Error, waitFor: Duration = .seconds(3), _ load: @escaping @MainActor () async -> Void) {
        guard let f = failure as? ControlError, f.status == 429 || f.code == "too_many_requests" else { return }
        guard caughtUp.insert(name).inserted else { return }
        LaunchArguments.log("STARTUP \(name): 429, again in \(waitFor)")
        proto.append("\(name) caught up after 429")
        Task { @MainActor in
            try? await Task.sleep(for: waitFor)
            await load()
        }
    }

    /// For tests: as at launch
    static func reset() {
        coreReady = false
        beginning = .now
        caughtUp = []
        proto = []
    }
}
