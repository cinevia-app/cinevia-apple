import Foundation

/// Searching past places where a file holds nothing usable (zeroed by a failed copy, a scratched disc, a download that was
/// never finished). They can be gigabytes long; reading them to the end would take minutes over the network.
///
/// The steps grow with the distance from the start, so even a very large place costs only some dozen reads. In return a
/// readable island between two damaged places is missed if it is shorter than a quarter of the damage in front of it.
enum DeadSpots {
    // `type` is named at the call: from a closure that returns an optional the compiler would also accept `T` = that optional,
    // and nothing found would count as found

    /// First place from `from` (below `end`) at which `alive` finds something, to within `window` bytes; nil if there is none.
    /// `start`: where the damage began, if that is known to be earlier. `alive` looks at the next `window` bytes from a position on.
    nonisolated(nonsending) static func next<T>(of type: T.Type, from: Int64, before end: Int64, window: Int64, start: Int64? = nil,
                                                alive: nonisolated(nonsending) (Int64) async throws -> T?) async throws -> (position: Int64, found: T)? {
        let start = start ?? from
        var dead: Int64?
        var position = from
        while position < end {
            if let t = try await alive(position) {
                // Back to the edge of the damage: the last dead place and this one enclose it
                guard var lo = dead else { return (position, t) }
                var hi = position, found = t
                while hi - lo > window {
                    let mid = lo + (hi - lo) / 2
                    if let t = try await alive(mid) { hi = mid; found = t } else { lo = mid }
                }
                return (hi, found)
            }
            dead = position
            // `end` can be unknown (.max)
            let (p, overflow) = position.addingReportingOverflow(max(window, (position - start) / 4))
            if overflow { return nil }
            // The last step never leaps over the end: what is readable there counts, however short
            position = p >= end && position < end - window ? end - window : p
        }
        return nil
    }

    /// The other direction: last place below `end` (not below `first`) at which `alive` finds something, to within `window` bytes
    nonisolated(nonsending) static func last<T>(of type: T.Type, before end: Int64, from first: Int64, window: Int64,
                                                alive: nonisolated(nonsending) (Int64) async throws -> T?) async throws -> (position: Int64, found: T)? {
        var dead: Int64?
        var position = max(first, end - window)
        while true {
            if let t = try await alive(position) {
                guard var hi = dead else { return (position, t) }
                var lo = position, found = t
                while hi - lo > window {
                    let mid = lo + (hi - lo) / 2
                    if let t = try await alive(mid) { lo = mid; found = t } else { hi = mid }
                }
                return (lo, found)
            }
            guard position > first else { return nil }
            dead = position
            position = max(first, position - max(window, (end - position) / 4))
        }
    }
}
