import Foundation

/// Counts running (including queued) processor calls of a converter, independently of the converter itself: teardown
/// after `invalidate` (and from `deinit`) waits for them without blocking a thread and without retaining the converter
/// (docs/engine-concurrency.md, V2). Own lock, never calls anything while holding it.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private var onZero: [@Sendable () -> Void] = []

    var count: Int { lock.withLock { n } }

    func beginning() { lock.withLock { n += 1 } }

    func end() {
        let tun = lock.withLock { () -> [@Sendable () -> Void] in
            n = max(0, n - 1)
            guard n == 0 else { return [] }
            defer { onZero = [] }
            return onZero
        }
        for t in tun { t() }
    }

    /// `tun` exactly once: as soon as no call is running anymore, at the latest after `deadlineS` seconds
    func whenFree(deadlineS: Double, _ tun: @escaping @Sendable () -> Void) {
        let once = OnceFlag(tun)
        let immediately = lock.withLock { () -> Bool in
            if n == 0 { return true }
            onZero.append { once.run() }
            return false
        }
        if immediately { once.run(); return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + deadlineS) { once.run() }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var tun: (@Sendable () -> Void)?
        init(_ t: @escaping @Sendable () -> Void) { tun = t }
        func run() {
            guard let t = lock.withLock({ () -> (@Sendable () -> Void)? in defer { tun = nil }; return tun }) else { return }
            t()
        }
    }
}
