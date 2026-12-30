// Decodes a raw VC-1 stream (start codes, as written by `ffmpeg -c copy -f vc1`) and compares or measures.
//
//   vc1-probe [--md5 | --yuv] [--threads n] [--limit n] [--damage seed] file.vc1
//
// --md5 writes one line per picture, the MD5 of its yuv420p planes, in the order of `ffmpeg -f framemd5`.
// --damage changes random bytes, cuts packets and drops some: the decoder must neither crash nor hang (build with
// `--sanitize address`).
import CryptoKit
import Foundation
import VC1Core

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func flag(_ name: String) -> Bool {
    guard let i = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: i)
    return true
}
@MainActor func value(_ name: String) -> Int? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    defer { arguments.removeSubrange(i...i + 1) }
    return Int(arguments[i + 1])
}
let md5 = flag("--md5"), yuv = flag("--yuv")
let threads = value("--threads") ?? max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
let limit = value("--limit") ?? .max
/// xorshift: the same seed always gives the same damage
var random = value("--damage").map { UInt64($0) &* 0x9E37_79B9_7F4A_7C15 | 1 }
@MainActor func next(_ bound: Int) -> Int {
    random! ^= random! << 13
    random! ^= random! >> 7
    random! ^= random! << 17
    return Int(random! >> 1) % bound
}

/// A packet with damage in two out of three cases; nil: lost
@MainActor func damaged(_ packet: UnsafeRawBufferPointer) -> [UInt8]? {
    var bytes = [UInt8](packet)
    switch next(12) {
    case 0: return nil
    case 1: bytes.removeLast(next(bytes.count))
    case 2...4: for _ in 0...next(4) { bytes[next(min(bytes.count, 40))] = UInt8(next(256)) } // headers
    case 5...7: for _ in 0...next(20) { bytes[next(bytes.count)] ^= UInt8(1 << next(8)) }
    default: break
    }
    return bytes
}
guard let path = arguments.first, let file = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else {
    FileHandle.standardError.write(Data("usage: vc1-probe [--md5 | --yuv] [--threads n] [--limit n] [--damage seed] file.vc1\n".utf8))
    exit(2)
}

/// Start of every packet: headers belong to the frame that follows, slices to the frame before.
func packets(_ p: UnsafeRawBufferPointer) -> [Range<Int>] {
    var starts: [Int] = [], pending: Int?, i = 0
    while i + 3 < p.count {
        if p[i + 2] > 1 { i += 3; continue }
        if p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let type = p[i + 3]
            if type == 0x0F || type == 0x0E { if pending == nil { pending = i } }
            if type == 0x0D { starts.append(pending ?? i); pending = nil }
            i += 4
        } else { i += 1 }
    }
    return starts.enumerated().map { $1..<($0 + 1 < starts.count ? starts[$0 + 1] : p.count) }
}

let decoder = VC1Decoder(threads: threads)
var count = 0
var luma: [UInt8] = [], chroma: [UInt8] = [], u: [UInt8] = [], v: [UInt8] = []

@MainActor func show(_ frame: VC1Frame) {
    count += 1
    guard md5 || yuv else { return }
    let w = frame.width, h = frame.height, half = w / 2 * (h / 2)
    if luma.count != w * h {
        luma = .init(repeating: 0, count: w * h)
        chroma = .init(repeating: 0, count: half * 2)
        u = .init(repeating: 0, count: half)
        v = u
    }
    luma.withUnsafeMutableBufferPointer { l in
        chroma.withUnsafeMutableBufferPointer { c in
            frame.copy(luma: l.baseAddress!, lumaStride: w, chroma: c.baseAddress!, chromaStride: w)
        }
    }
    chroma.withUnsafeBufferPointer { c in
        u.withUnsafeMutableBufferPointer { a in
            v.withUnsafeMutableBufferPointer { b in
                for i in 0..<half { a[i] = c[2 * i]; b[i] = c[2 * i + 1] }
            }
        }
    }
    if yuv {
        for plane in [luma, u, v] { FileHandle.standardOutput.write(Data(plane)) }
    } else {
        var hash = Insecure.MD5()
        for plane in [luma, u, v] { plane.withUnsafeBytes { hash.update(bufferPointer: $0) } }
        print(hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

let clock = ContinuousClock()
var start = clock.now
file.withUnsafeBytes { p in
    let ranges = packets(p).prefix(limit)
    start = clock.now
    for (i, range) in ranges.enumerated() {
        do {
            let packet = UnsafeRawBufferPointer(rebasing: p[range])
            if random != nil {
                if next(200) == 0 { decoder.reset() }
                guard let bytes = damaged(packet) else { continue }
                for frame in try decoder.decode(bytes, tag: Int64(i)) { show(frame) }
            } else {
                for frame in try decoder.decode(packet, tag: Int64(i)) { show(frame) }
            }
        } catch {
            if random != nil { continue }
            FileHandle.standardError.write(Data("picture \(i): \(error)\n".utf8))
        }
    }
    for frame in decoder.finish() { show(frame) }
}
let time = clock.now - start
let seconds = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
let parsing = decoder.statistics.parsing
let parse = Double(parsing.components.seconds) + Double(parsing.components.attoseconds) / 1e18
FileHandle.standardError.write(Data(String(format: "%d pictures, %.2f s, %.1f/s, parsing %.2f ms per picture, damaged %d, dropped %d\n",
    count, seconds, Double(count) / seconds, parse / Double(max(count, 1)) * 1000, decoder.statistics.damaged, decoder.statistics.dropped).utf8))
