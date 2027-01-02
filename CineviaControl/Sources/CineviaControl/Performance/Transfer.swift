import CineviaProtocol
import Foundation

/// Bytes received over time, from which the average and the worst second are computed.
struct TransferMeter: Sendable {
    /// Bytes per tenth of a second since the first byte
    private(set) var tenths: [Int64] = []
    private(set) var bytes: Int64 = 0

    mutating func received(_ n: Int, at seconds: Double) {
        let i = max(0, Int(seconds * 10))
        // A clock that jumped would otherwise allocate without end
        guard i < 36_000 else { return }
        if i >= tenths.count { tenths.append(contentsOf: repeatElement(0, count: i + 1 - tenths.count)) }
        tenths[i] += Int64(n)
        bytes += Int64(n)
    }

    /// `duration`: until the measurement ended, also if nothing arrived any more. The first second is left out: TCP
    /// starts slowly, and the server's disk has just been reached.
    func result(duration: Double, idle: [Double] = [], loaded: [Double] = [], interrupted: Bool) -> TransferProbe? {
        let count = Int(duration * 10)
        guard count >= 20 else { return nil }
        var t = Array(tenths.prefix(count))
        t += repeatElement(0, count: count - t.count)
        let steady = Array(t.dropFirst(10))
        let mbit = { (b: Int64, tenths: Int) in Double(b) * 8 / 1_000_000 / (Double(tenths) / 10) }
        // Sliding second: a gap of a second must not hide between two fixed ones
        var window = steady.prefix(10).reduce(0, +), worst = window
        for i in 10..<max(10, steady.count) {
            window += steady[i] - steady[i - 10]
            worst = min(worst, window)
        }
        return TransferProbe(averageMbit: Self.round(mbit(steady.reduce(0, +), steady.count)), worstSecondMbit: Self.round(mbit(worst, 10)),
                             seconds: Self.round(duration), bytes: bytes, idleMs: Self.median(idle), loadedMs: Self.median(loaded),
                             jitterMs: Self.jitter(idle), interrupted: interrupted,
                             perSecondMbit: stride(from: 0, to: min(count / 10, 120) * 10, by: 10).map { Self.round(mbit(t[$0..<$0 + 10].reduce(0, +), 10)) })
    }

    /// Speed of the last second, for the display while it runs
    func current(at seconds: Double) -> Double {
        let end = max(1, Int(seconds * 10)), start = max(0, end - 10)
        let sum = (start..<end).reduce(Int64(0)) { $0 + ($1 < tenths.count ? tenths[$1] : 0) }
        return Self.round(Double(sum) * 8 / 1_000_000 / (Double(end - start) / 10))
    }

    static func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }
    static func median(_ v: [Double]) -> Double? { v.isEmpty ? nil : round(v.sorted()[v.count / 2]) }
    /// Mean difference between consecutive answers
    static func jitter(_ v: [Double]) -> Double? {
        v.count < 3 ? nil : round(zip(v, v.dropFirst()).map { abs($0 - $1) }.reduce(0, +) / Double(v.count - 1))
    }
}

/// Downloads and throws the bytes away; ends by itself after `seconds`.
private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var meter = TransferMeter()
    private var first: Double?
    private var status = 0
    private var answer = Data()
    private var end: CheckedContinuation<(any Error)?, Never>?
    let pinner: CertificatePinner

    init(_ pinner: CertificatePinner) { self.pinner = pinner }

    static var now: Double { ProcessInfo.processInfo.systemUptime }
    var snapshot: (meter: TransferMeter, first: Double?, status: Int, answer: Data) { lock.withLock { (meter, first, status, answer) } }

    func run(_ session: URLSession, _ r: URLRequest, seconds: Double) async -> (any Error)? {
        let task = session.dataTask(with: r)
        let stop = Task {
            // The time counts from the first byte; without one the request's own deadline ends it
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                if let f = snapshot.first, Self.now - f >= seconds { task.cancel(); return }
            }
        }
        defer { stop.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                lock.withLock { end = c }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { status = (response as? HTTPURLResponse)?.statusCode ?? 0 }
        completionHandler(.allow)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let t = Self.now
        lock.withLock {
            guard status == 200 else { if answer.count < 65_536 { answer.append(data) }; return }
            if first == nil { first = t }
            meter.received(data.count, at: t - first!)
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.withLock { defer { end = nil }; return end }?.resume(returning: error)
    }

    func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        pinner.urlSession(s, didReceive: c, completionHandler: completionHandler)
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        pinner.urlSession(s, task: task, didReceive: c, completionHandler: completionHandler)
    }
}

extension LibraryClient {
    /// Response times of `count` small requests over one connection in ms; the first one, with the TLS handshake, does not count.
    func responseTimes(_ path: String, count: Int, pause: Duration, until done: @Sendable () -> Bool = { false }) async throws -> [Double] {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 1
        let s = URLSession(configuration: c, delegate: CertificatePinner(fingerprint), delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        var r: [Double] = []
        for i in 0...count where !done() {
            let q = try request("GET", path, deadline: 5), t = Download.now
            let (d, a) = try await s.data(for: q)
            let status = (a as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw Self.failure(d, status) }
            if i > 0 { r.append((Download.now - t) * 1000) }
            try await Task.sleep(for: pause)
        }
        return r
    }

    /// Downloads `path` for `seconds` over one connection, like a single film does, and meanwhile measures the response time
    /// of `ping`. `progress`: average so far in Mbit/s.
    func transfer(_ path: String, query: [URLQueryItem] = [], seconds: Double, ping: String, idle: [Double] = [],
                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> TransferProbe {
        var r = try request("GET", path, query: query, deadline: 15)
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let pinner = CertificatePinner(fingerprint), d = Download(pinner)
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        let s = URLSession(configuration: c, delegate: d, delegateQueue: nil)
        defer { s.invalidateAndCancel() }
        let finished = Flag()
        async let loaded = (try? responseTimes(ping, count: Int(seconds * 4), pause: .milliseconds(250), until: { finished.isSet })) ?? []
        let show = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                let x = d.snapshot
                if let f = x.first, Download.now - f > 0.5 { progress(x.meter.current(at: Download.now - f)) }
            }
        }
        // A short file is through before the time is over: go on with the next one over the same connection
        var error: (any Error)?, before: Int64 = -1
        repeat {
            before = d.snapshot.meter.bytes
            error = await d.run(s, r, seconds: seconds)
        } while error == nil && !Task.isCancelled && d.snapshot.status == 200 && d.snapshot.meter.bytes > before
            && Download.now - (d.snapshot.first ?? Download.now) < seconds
        show.cancel()
        finished.set()
        let end = Download.now, x = d.snapshot, times = await loaded
        try Task.checkCancellation()
        if pinner.rejected { throw ControlError("fingerprint", "The server's certificate does not match the fingerprint.", status: 409) }
        guard x.status == 200 else {
            if x.status > 0 { throw Self.failure(x.answer, x.status) }
            throw ControlError("server_unreachable", "Server not reachable: \(error?.localizedDescription ?? "no answer")", status: 502)
        }
        let duration = x.first.map { end - $0 } ?? 0
        // Our own cancel after the time is the normal end
        let early = duration < seconds - 0.2
        guard let p = x.meter.result(duration: min(duration, seconds), idle: idle, loaded: times, interrupted: early) else {
            throw ControlError("server_unreachable", "The transfer broke off right away.", status: 502)
        }
        return p
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
