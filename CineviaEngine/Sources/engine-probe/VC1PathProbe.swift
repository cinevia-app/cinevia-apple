import CineviaEngine
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation

func vc1Path(_ arg: String, fromPoint: Double, count: Int) async throws {
    let demuxer = try await open(arg)
    guard var track = await demuxer.tracks.first(where: { $0.kind == .video }) else { print("No video track"); return }
    let finding = await VC1Probe.examine(demuxer, track: track)
    if finding == .film { track.defaultDuration = VC1Probe.filmDuration }
    let format = try VideoFormatFactory.make(for: track)
    let path = try VC1VideoPath(format: format)
    print("VC1 \(format.dimensions.width)x\(format.dimensions.height) \(format.frameRate ?? 0) frames/s, examined: \(finding.map { "\($0)" } ?? "-"), decoding times: \(format.hasDecodeTimes)")
    let entry = try await demuxer.seek(to: .from(seconds: fromPoint), track: track.number)
    var times: [Double] = [], sums: [String] = []
    let writesSums = ProcessInfo.processInfo.environment["VC1_MD5"]
    func fetch() {
        while let sb = path.dequeue() {
            times.append(sb.presentationTimeStamp.seconds)
            if writesSums != nil, let b = CMSampleBufferGetImageBuffer(sb) { sums.append(md5(b)) }
        }
    }
    let start = Date()
    while times.count < count, let p = try await demuxer.nextPacket() {
        guard p.track == track.number else { continue }
        let sb = try SampleBufferFactory.video(p, format: format.formatDescription, frameDuration: track.defaultDuration,
                                               doNotDisplay: p.timestamp.seconds < fromPoint)
        while !path.isReadyForMoreMediaData { fetch(); usleep(500) }
        path.submit(sb)
        fetch()
    }
    path.finish()
    fetch()
    let seconds = Date().timeIntervalSince(start)
    let steps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
    print(String(format: "VC1 entry %.3f s, first frame %.3f s, last %.3f s, %d frames in %.2f s (%.0f/s)", entry.seconds, times.first ?? -1,
                 times.last ?? -1, times.count, seconds, Double(times.count) / seconds))
    print(String(format: "VC1 spacing min %.2f ms, max %.2f ms, not within 1 ms of 41.71: %d", steps.min() ?? 0, steps.max() ?? 0,
                 steps.filter { abs($0 - 41.708) > 1 }.count))
    print("VC1 \(path.statsSnapshot)")
    if let writesSums { try sums.joined(separator: "\n").appending("\n").write(toFile: writesSums, atomically: true, encoding: .utf8) }
}

private func md5(_ b: CVPixelBuffer) -> String {
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
    var hash = Insecure.MD5()
    let luma = CVPixelBufferGetBaseAddressOfPlane(b, 0)!, chroma = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h { hash.update(bufferPointer: UnsafeRawBufferPointer(start: luma + y * CVPixelBufferGetBytesPerRowOfPlane(b, 0), count: w)) }
    var line = [UInt8](repeating: 0, count: w / 2)
    for offset in 0..<2 {
        for y in 0..<h / 2 {
            let p = chroma + y * CVPixelBufferGetBytesPerRowOfPlane(b, 1) + offset
            for x in 0..<w / 2 { line[x] = p[2 * x] }
            hash.update(data: line)
        }
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
