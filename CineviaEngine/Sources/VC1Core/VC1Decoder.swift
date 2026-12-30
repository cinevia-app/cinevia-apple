import Dispatch
import Foundation

func vc1ConcurrentPerform(_ count: Int, _ body: @Sendable () -> Void) {
    DispatchQueue.concurrentPerform(iterations: count) { _ in body() }
}

/// Decoder for progressive VC-1 of the advanced profile, written from SMPTE ST 421:2013.
///
/// Packets go in in decoding order, pictures come out in display order. The caller's thread parses the bitstream; the
/// pictures are built behind it on a queue of its own, their rows on up to `threads` threads. An instance must not be
/// used by two threads at the same time.
///
/// Interlace coded pictures are not supported: `decode` throws `VC1Error.interlacedPicture`.
public final class VC1Decoder {
    /// Counts for tests and diagnostics
    public struct Statistics: Sendable {
        public var pictures = 0, damaged = 0, dropped = 0
        /// Time of the parsing in the calling thread
        public var parsing: Duration = .zero
    }

    public private(set) var sequence: VC1SequenceHeader?
    public private(set) var statistics = Statistics()

    private var entry: VC1EntryPoint?
    private let workers: VC1Workers
    private let pool = VC1SurfacePool()
    private var memory: VC1ParserMemory?
    private var overlapPlanes: VC1OverlapPlanes?

    /// Anchors in decoding order
    private var previous: VC1SurfaceLease?, last: VC1SurfaceLease?
    /// The last anchor waits for the B pictures before it.
    private var waiting: Output?

    private struct Output {
        var frame: VC1Frame
        let done: DispatchGroup
    }

    private var outputs: [Output] = []
    private let queue = DispatchQueue(label: "app.cinevia.vc1", qos: .userInitiated)
    /// Parsed pictures that can wait for their reconstruction
    private static let depth = 3
    private let slots = DispatchSemaphore(value: VC1Decoder.depth)
    private let freeData = FreeData()

    private final class FreeData: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [VC1PictureData] = []
        func take(_ w: Int, _ h: Int) -> VC1PictureData {
            lock.withLock {
                items.removeAll { $0.mbWidth != w || $0.mbHeight != h }
                return items.popLast()
            } ?? VC1PictureData(mbWidth: w, mbHeight: h)
        }
        func give(_ d: VC1PictureData) { lock.withLock { items.append(d) } }
    }

    /// Raw bytes without emulation prevention, reused
    private var raw: [UInt8] = []

    /// `threads`: for the reconstruction; the parsing takes one more.
    public init(threads: Int = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)) {
        workers = VC1Workers(count: threads)
    }

    deinit { queue.sync {} }

    /// Reads sequence and entry-point headers from the codec data of a container.
    public func configure(_ data: some ContiguousBytes) throws(VC1Error) {
        var units: [(type: UInt8, range: Range<Int>)] = []
        var failure: VC1Error?
        data.withUnsafeBytes { p in
            units = Self.units(p)
            do throws(VC1Error) {
                for unit in units { try header(unit.type, p, unit.range) }
            } catch { failure = error }
        }
        if let failure { throw failure }
        if sequence == nil { throw .missingSequenceHeader }
    }

    /// Decodes a packet with one picture, with or without headers before it. `tag` comes back with the picture.
    public func decode(_ data: some ContiguousBytes, tag: Int64) throws(VC1Error) -> [VC1Frame] {
        var failure: VC1Error?
        data.withUnsafeBytes { p in
            do throws(VC1Error) { try packet(p, tag) } catch { failure = error }
        }
        if let failure { throw failure }
        return collect(waitForAll: false)
    }

    /// Returns the pictures that are still held back; call it at the end of the stream.
    public func finish() -> [VC1Frame] {
        if let waiting { outputs.append(waiting) }
        waiting = nil
        return collect(waitForAll: true)
    }

    /// Forgets all pictures, for example before a jump. The next picture has to be an I picture; others are dropped.
    public func reset() {
        queue.sync {}
        outputs = []
        waiting = nil
        previous = nil
        last = nil
    }

    private func collect(waitForAll: Bool) -> [VC1Frame] {
        var frames: [VC1Frame] = []
        while let first = outputs.first {
            if waitForAll { first.done.wait() } else if first.done.wait(timeout: .now()) == .timedOut { break }
            frames.append(first.frame)
            outputs.removeFirst()
        }
        return frames
    }

    // MARK: Bitstream units (Annex E)

    /// Units between start codes; a buffer without any is a frame unit as a whole.
    static func units(_ p: UnsafeRawBufferPointer) -> [(type: UInt8, range: Range<Int>)] {
        var result: [(type: UInt8, range: Range<Int>)] = []
        let n = p.count
        var i = 0, start: Int?, type: UInt8 = 0
        while i + 3 < n {
            // Most bytes are above 1 and rule out three positions at once.
            if p[i + 2] > 1 { i += 3; continue }
            if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                if let start { result.append((type, start..<i)) }
                type = p[i + 3]
                start = i + 4
                i += 4
            } else { i += 1 }
        }
        if let start { result.append((type, start..<n)) } else if n > 0 { result.append((0x0D, 0..<n)) }
        return result
    }

    static func withoutEmulation(_ p: UnsafeRawBufferPointer, _ range: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for i in range {
            if zeros >= 2, p[i] == 3, i + 1 < range.upperBound, p[i + 1] <= 3 { zeros = 0; continue }
            out.append(p[i])
            zeros = p[i] == 0 ? zeros + 1 : 0
        }
        return out
    }

    /// Copies a unit without its emulation prevention bytes and calls `body` with a reader over it.
    private func withBits<R>(_ p: UnsafeRawBufferPointer, _ range: Range<Int>, _ body: (inout VC1Bits) throws(VC1Error) -> R) throws(VC1Error) -> R {
        let needed = range.count + VC1Bits.padding
        if raw.count < needed { raw = [UInt8](repeating: 0, count: needed * 3 / 2) }
        var failure: VC1Error?
        var result: R?
        raw.withUnsafeMutableBufferPointer { out in
            let to = out.baseAddress!
            var n = 0
            if !range.isEmpty {
                let from = p.baseAddress!.assumingMemoryBound(to: UInt8.self)
                var i = range.lowerBound, copied = i
                let end = range.upperBound
                func flush(_ upTo: Int) {
                    (to + n).update(from: from + copied, count: upTo - copied)
                    n += upTo - copied
                }
                while i + 2 < end {
                    if from[i + 2] > 3 { i += 3; continue }
                    if from[i] == 0 && from[i + 1] == 0 && from[i + 2] == 3 {
                        flush(i + 2)
                        copied = i + 3
                        i += 3
                    } else { i += 1 }
                }
                flush(end)
            }
            (to + n).update(repeating: 0, count: VC1Bits.padding)
            var bits = VC1Bits(base: UnsafePointer(to), byteCount: n)
            do throws(VC1Error) { result = try body(&bits) } catch { failure = error }
        }
        if let failure { throw failure }
        return result!
    }

    private func header(_ type: UInt8, _ p: UnsafeRawBufferPointer, _ range: Range<Int>) throws(VC1Error) {
        if type == 0x0F {
            let new = try withBits(p, range) { b throws(VC1Error) in try VC1SequenceHeader(&b) }
            if new != sequence { entry = nil }
            sequence = new
        } else if type == 0x0E, let sequence {
            entry = try withBits(p, range) { b throws(VC1Error) in try VC1EntryPoint(&b, sequence: sequence) }
        }
    }

    private func packet(_ p: UnsafeRawBufferPointer, _ tag: Int64) throws(VC1Error) {
        let units = Self.units(p)
        for unit in units { try header(unit.type, p, unit.range) }
        guard let frame = units.firstIndex(where: { $0.type == 0x0D }) else { return }
        guard let sequence, let entry else { throw .missingSequenceHeader }
        let slices = units[(frame + 1)...].filter { $0.type == 0x0B }
        try picture(p, units[frame].range, slices.map(\.range), sequence, entry, tag)
    }

    // MARK: Pictures

    private func picture(_ p: UnsafeRawBufferPointer, _ unit: Range<Int>, _ slices: [Range<Int>], _ sequence: VC1SequenceHeader,
                         _ entry: VC1EntryPoint, _ tag: Int64) throws(VC1Error) {
        let w = (entry.width + 15) / 16, h = (entry.height + 15) / 16
        let memory: VC1ParserMemory
        if let m = self.memory, m.mbWidth == w, m.planes.skip.bits.count == w * h { memory = m } else {
            memory = VC1ParserMemory(mbWidth: w, mbHeight: h)
            self.memory = memory
            overlapPlanes = nil
            // References of another size are useless (6.2.13).
            previous = nil
            last = nil
        }

        let header = try withBits(p, unit) { b throws(VC1Error) in
            try VC1PictureHeader(&b, sequence: sequence, entry: entry, planes: &memory.planes, mbWidth: w, mbHeight: h)
        }
        // Pictures without their references: after a jump, or B pictures of an open entry point
        switch header.type {
        case .p, .skipped: if last == nil { statistics.dropped += 1; return }
        case .b: if previous == nil || last == nil { statistics.dropped += 1; return }
        case .bi: if last == nil { statistics.dropped += 1; return }
        case .i: break
        }
        statistics.pictures += 1

        if header.type == .skipped {
            // The same picture once more; its vectors count as zero (8.4.1), so it needs a surface of its own.
            let copy = pool.take(mbWidth: w, mbHeight: h), source = last!
            copy.surface.vectors.update(repeating: .zero, count: w * h)
            let done = DispatchGroup()
            queue.async(group: done) { copy.surface.copyPixels(from: source.surface) }
            anchor(copy, Output(frame: frame(copy, entry, tag, damaged: false), done: done))
            return
        }

        slots.wait()
        let clock = ContinuousClock(), start = clock.now
        let data = freeData.take(w, h)
        data.residualCount = 0
        data.sliceStart.update(repeating: false, count: h)
        data.sliceStart[0] = true
        let target = pool.take(mbWidth: w, mbHeight: h)
        // B pictures read the vectors of the next anchor; anchors store their own ones.
        let vectors = header.type == .b ? last!.surface.vectors : target.surface.vectors
        if header.type == .i { vectors.update(repeating: .zero, count: w * h) }
        let damaged = parse(p, unit, slices, sequence, entry, header, data, memory, vectors, w, h)

        var overlap: VC1OverlapPlanes?
        if entry.overlap, header.isIntra ? header.pquant >= 9 || header.conditionalOverlap != 0 : header.type == .p && header.pquant >= 9 {
            overlap = overlapPlanes ?? VC1OverlapPlanes(mbWidth: w, mbHeight: h)
            overlapPlanes = overlap
        }

        // The remapped reference serves this picture and the B pictures around it, not the output (8.3.8).
        let original = header.type == .b || header.type == .bi ? previous : last
        let remapped = header.intensity != nil && original != nil ? pool.take(mbWidth: w, mbHeight: h) : nil
        let forward = remapped ?? original, backward = header.type == .b ? last : nil
        let reconstruction = VC1Reconstruction(
            data: data, header: header, loopFilter: entry.loopFilter, overlap: overlap, width: entry.width, height: entry.height,
            target: target.surface, forward: forward?.surface, backward: backward?.surface)
        let done = DispatchGroup()
        let workers = workers, freeData = freeData, slots = slots, intensity = header.intensity
        queue.async(group: done) {
            if let intensity, let original, let remapped {
                workers.rows(h) { row in
                    VC1Motion.compensateIntensity(original.surface, into: remapped.surface, scale: intensity.scale, shift: intensity.shift, rows: row..<row + 1)
                }
            }
            reconstruction.run(workers)
            withExtendedLifetime((target, forward, backward)) {}
            freeData.give(data)
            slots.signal()
        }
        if damaged { statistics.damaged += 1 }
        statistics.parsing += clock.now - start
        let output = Output(frame: frame(target, entry, tag, damaged: damaged), done: done)
        if header.type == .b || header.type == .bi {
            outputs.append(released(output, by: tag))
        } else {
            if let forward, header.type == .p { last = forward }
            anchor(target, output)
        }
    }

    private func released(_ output: Output, by tag: Int64) -> Output {
        var o = output
        o.frame.releaseTag = tag
        return o
    }

    private func anchor(_ lease: VC1SurfaceLease, _ output: Output) {
        previous = last
        last = lease
        if let waiting { outputs.append(released(waiting, by: output.frame.tag)) }
        waiting = output
    }

    private func frame(_ lease: VC1SurfaceLease, _ entry: VC1EntryPoint, _ tag: Int64, damaged: Bool) -> VC1Frame {
        VC1Frame(width: entry.width, height: entry.height, tag: tag, isDamaged: damaged, lease: lease,
                 rangeMapY: entry.rangeMapY, rangeMapUV: entry.rangeMapUV)
    }

    /// Parses all slices; missing macroblocks become copies of the previous picture. Returns whether something is missing.
    private func parse(_ p: UnsafeRawBufferPointer, _ unit: Range<Int>, _ slices: [Range<Int>], _ sequence: VC1SequenceHeader,
                       _ entry: VC1EntryPoint, _ header: VC1PictureHeader, _ data: VC1PictureData, _ memory: VC1ParserMemory,
                       _ vectors: UnsafeMutablePointer<VC1Vector>, _ w: Int, _ h: Int) -> Bool {
        // First rows of the slices; the rows of a slice end where the next one starts.
        var starts = [0]
        var readable = [unit]
        for slice in slices {
            let row = (try? withBits(p, slice) { b throws(VC1Error) in b.bits(9) }) ?? 0
            if row > starts.last!, row < h {
                starts.append(row)
                readable.append(slice)
                data.sliceStart[row] = true
            }
        }
        var damaged = false
        for (i, range) in readable.enumerated() {
            let rows = starts[i]..<(i + 1 < starts.count ? starts[i + 1] : h)
            let intact = (try? withBits(p, range) { b throws(VC1Error) in
                if i > 0 {
                    b.skip(9)
                    if b.bit() {
                        _ = try VC1PictureHeader(&b, sequence: sequence, entry: entry, planes: &memory.planes, mbWidth: w, mbHeight: h)
                    }
                } else {
                    _ = try VC1PictureHeader(&b, sequence: sequence, entry: entry, planes: &memory.planes, mbWidth: w, mbHeight: h)
                }
                return memory.planes.skip.bits.withUnsafeBufferPointer { skip in
                    memory.planes.second.bits.withUnsafeBufferPointer { second in
                        var parser = VC1MacroblockParser(bits: b, header: header, entry: entry, data: data, memory: memory, anchorVectors: vectors,
                                                         skipPlane: skip.baseAddress!, secondPlane: second.baseAddress!)
                        return parser.parse(rows: rows)
                    }
                }
            }) ?? 0
            if intact < rows.count * w {
                damaged = true
                for j in rows.lowerBound * w + intact..<rows.upperBound * w {
                    var mb = VC1Macroblock()
                    if header.type == .i ? last == nil : false { mb.intra = 0x3F } else { mb.forward = true }
                    data.macroblocks[j] = mb
                    if header.type != .b { vectors[j] = .zero }
                }
            }
        }
        return damaged
    }
}
