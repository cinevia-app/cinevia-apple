import CineviaProtocol
import Foundation

/// Choice among the offers from `POST /playback/negotiate`. A pure function so it can be checked without a server.
///
/// - Only offers via Range: the engine reads files, not HLS.
/// - If a version is requested (`file`), only its offer counts.
/// - With motion smoothing, first a version with at least 48 frames/s if there is one (60p version from the
///   converter: only an option for operators with the computer and disk space, not a product path; docs/offen.md 0x (4)).
///   The engine does not smooth it again.
/// - Without smoothing, first a version at the original rate; the 60p version only if there is no other.
/// - Without MPEG-2 (Apple TV, iPhone, iPad), first the "umgewandelt" version of a DVD (H.264 from the converter,
///   `DVDVersion`); if the DVD itself is requested, its conversion.
/// - Likewise on the Mac if the original is interlaced MPEG-2 (`interlaced` not `false`; DVDs are almost
///   always encoded that way): the conversion is progressive (bwdif in the converter), decodes in hardware to 4:2:0, and
///   ran smoothly on the Mac at 120 Hz, while the original dropped 5 of 25 frames per second (docs/offen.md 0s (1)). A
///   progressive original (`interlaced: false`) stays first on the Mac; if the original is requested, the engine plays
///   it with its own deinterlacing (`Deinterlacer`).
/// - Otherwise the server's order applies (`rank`, best first), `full` before `limited`.
enum VersionSelection {
    struct Outcome: Equatable {
        var offer: Offer
        /// Frame rate of the version according to the catalog, if known
        var frameRate: Double?
        var reason: String

        var isSixtyP: Bool { (frameRate ?? 0) >= Self.highFrameRateThreshold }
        static let highFrameRateThreshold = 48.0
    }

    static func choose(_ response: NegotiateResponse, variants: [File], file: String?, smoothing: Bool,
                       supportsMPEG2: Bool = true) -> Outcome? {
        let rate = Dictionary(variants.map { ($0.id, $0.tech.video?.frameRate) }, uniquingKeysWith: { a, _ in a })
        let all = response.offers.filter { $0.proto == .range }
        var candidates = all
        func converted(_ a: Offer, from original: String? = nil) -> Bool {
            guard let d = variants.first(where: { $0.id == a.fileId }) else { return false }
            return DVDVersion.isTranscoded(d, in: variants) && (original == nil || d.derivedFrom == original)
        }
        func isInterlacedOriginal(_ a: Offer) -> Bool {
            variants.first { $0.id == a.fileId }.map { DVDVersion.originalInterlaced($0, in: variants) } ?? false
        }
        if let file {
            candidates = candidates.filter { $0.fileId == file }
            // The DVD itself does not work here: its conversion (same movie, same times)
            if candidates.isEmpty, !supportsMPEG2, let u = all.first(where: { converted($0, from: file) }) {
                return Outcome(offer: u, frameRate: rate[u.fileId] ?? nil, reason: "converted version instead of the DVD (no MPEG-2)")
            }
            // The encrypted disc image was asked for (start page, deep link, older position): the readable file of the title
            if candidates.isEmpty, response.rejected.contains(where: { a in a.fileId == file && a.reasons.contains { $0.textCode == "disc_encrypted" } }),
               let u = all.min(by: { $0.rank < $1.rank }) {
                return Outcome(offer: u, frameRate: rate[u.fileId] ?? nil, reason: "readable file instead of the encrypted disc image")
            }
        }
        candidates.sort { a, b in
            let ea = a.suitability == .full ? 0 : 1, eb = b.suitability == .full ? 0 : 1
            return ea != eb ? ea < eb : a.rank < b.rank
        }
        guard !candidates.isEmpty else { return nil }
        func result(_ a: Offer, _ reason: String) -> Outcome {
            Outcome(offer: a, frameRate: rate[a.fileId] ?? nil, reason: reason)
        }
        if file != nil { return result(candidates[0], "requested version") }
        if let u = candidates.first(where: { converted($0) && (!supportsMPEG2 || isInterlacedOriginal($0)) }) {
            return result(u, supportsMPEG2 ? "converted version of the DVD (original interlaced)" : "converted version of the DVD (no MPEG-2)")
        }
        let highFrameRateThreshold = candidates.filter { (rate[$0.fileId] ?? nil).map { $0 >= Outcome.highFrameRateThreshold } == true }
        let normal = candidates.filter { !highFrameRateThreshold.contains($0) }
        if smoothing, let a = highFrameRateThreshold.first { return result(a, "60p version (smoothing requested)") }
        if let a = normal.first { return result(a, smoothing ? "no 60p version, live smoothing" : "original rate") }
        return result(highFrameRateThreshold[0], "only 60p version available")
    }

    #if DEBUG || TESTMODE
    /// Self-check for `-version-picker-check` (the app has no test target). Returns the errors, empty = good.
    static func selfCheck() -> [String] {
        func file(_ id: String, _ fps: Double) -> File {
            File(id: id, titleId: "tit-1", kind: .mkv, locations: [],
                  tech: Tech(container: .mkv, video: .init(codec: .hevc, width: 1920, height: 1080, frameRate: fps)))
        }
        func offer(_ id: String, rank: Int, suitability: Suitability = .full, proto: PlaybackMethod = .range) -> Offer {
            Offer(rank: rank, kind: .original, fileId: id, url: "/api/v2/files/\(id)/stream", proto: proto, suitability: suitability)
        }
        let variants = [file("d24", 23.976), file("d60", 59.94), file("dhls", 23.976)]
        let response = NegotiateResponse(titleId: "tit-1", offers: [offer("dhls", rank: 1, proto: .hls),
                                                                     offer("d24", rank: 2), offer("d60", rank: 3)])
        var failure: [String] = []
        func check(_ name: String, _ e: Outcome?, _ expected: String?) {
            if e?.offer.fileId != expected { failure.append("\(name): \(e?.offer.fileId ?? "nil") instead of \(expected ?? "nil")") }
        }
        check("without smoothing", choose(response, variants: variants, file: nil, smoothing: false), "d24")
        check("with smoothing", choose(response, variants: variants, file: nil, smoothing: true), "d60")
        check("requested", choose(response, variants: variants, file: "d60", smoothing: false), "d60")
        check("requested HLS", choose(response, variants: variants, file: "dhls", smoothing: false), nil)
        let only60 = NegotiateResponse(titleId: "tit-1", offers: [offer("d60", rank: 1)])
        check("only 60p", choose(only60, variants: variants, file: nil, smoothing: false), "d60")
        let limited = NegotiateResponse(titleId: "tit-1", offers: [offer("d24", rank: 1, suitability: .limited),
                                                                            offer("dx", rank: 2)])
        check("voll before eingeschraenkt", choose(limited, variants: variants, file: nil, smoothing: false), "dx")
        var encrypted = NegotiateResponse(titleId: "tit-1", offers: [offer("d24", rank: 1)])
        encrypted.rejected = [.init(fileId: "raw", reasons: [Reason(code: .container, text: "", textCode: "disc_encrypted")])]
        check("encrypted image requested", choose(encrypted, variants: variants, file: "raw", smoothing: false), "d24")
        check("other rejected version requested", choose(encrypted, variants: variants, file: "d60", smoothing: false), nil)
        let raw = File(id: "raw", titleId: "tit-1", kind: .img, locations: [], tech: Tech(container: .img, discFormat: .hddvd, encrypted: true))
        if EncryptedDisc.usable([raw, variants[0]]).map(\.id) != ["d24"] || EncryptedDisc.usable([raw]).count != 1 { failure.append("encrypted image shown") }
        if Playability(raw.tech).variant || !EncryptedDisc.isAlone([raw]) { failure.append("encrypted image playable") }
        check("empty", choose(NegotiateResponse(titleId: "tit-1", offers: []), variants: [], file: nil, smoothing: true), nil)
        if choose(response, variants: variants, file: nil, smoothing: true)?.isSixtyP != true { failure.append("isSixtyP") }
        // DVD: original (disc image, MPEG-2) and conversion (H.264 from the converter); without MPEG-2 the conversion, on
        // the Mac the original
        var dvd = File(id: "dvd", titleId: "tit-1", kind: .iso, locations: [],
                        tech: Tech(duration: 5738, container: .iso, video: .init(codec: .mpeg2, width: 720, height: 576, frameRate: 25)))
        let transcoded = File(id: "umg", titleId: "tit-1", kind: .mkv, role: .conversion, derivedFrom: "dvd", origin: .converter,
                        label: "transcoded", locations: [],
                        tech: Tech(duration: 5737, container: .mkv, video: .init(codec: .h264, width: 720, height: 576, frameRate: 25)))
        var probe = transcoded
        probe.id = "probe"
        probe.tech.duration = 120
        let both = NegotiateResponse(titleId: "tit-1", offers: [offer("dvd", rank: 1), offer("umg", rank: 2)])
        check("DVD Mac", choose(both, variants: [dvd, transcoded], file: nil, smoothing: false, supportsMPEG2: true), "umg")
        if choose(both, variants: [dvd, transcoded], file: nil, smoothing: false, supportsMPEG2: true)?.reason.contains("interlaced") != true {
            failure.append("reason interlaced")
        }
        var progressive = dvd
        progressive.tech.video?.interlaced = false
        check("DVD Mac progressive", choose(both, variants: [progressive, transcoded], file: nil, smoothing: false, supportsMPEG2: true), "dvd")
        check("DVD Mac requested", choose(both, variants: [dvd, transcoded], file: "dvd", smoothing: false, supportsMPEG2: true), "dvd")
        check("DVD without MPEG-2", choose(both, variants: [dvd, transcoded], file: nil, smoothing: false, supportsMPEG2: false), "umg")
        let onlyConverted = NegotiateResponse(titleId: "tit-1", offers: [offer("umg", rank: 1)])
        check("DVD requested", choose(onlyConverted, variants: [dvd, transcoded], file: "dvd", smoothing: false, supportsMPEG2: false), "umg")
        check("DVD requested Mac", choose(onlyConverted, variants: [dvd, transcoded], file: "dvd", smoothing: false, supportsMPEG2: true), nil)
        if DVDVersion.needsTranscode([dvd], supportsMPEG2: false)?.id != "dvd" { failure.append("mussUmwandeln without conversion") }
        if DVDVersion.needsTranscode([dvd, transcoded], supportsMPEG2: false) != nil { failure.append("mussUmwandeln with conversion") }
        if DVDVersion.needsTranscode([dvd, probe], supportsMPEG2: false)?.id != "dvd" { failure.append("sample does not count") }
        if DVDVersion.needsTranscode([dvd], supportsMPEG2: true) != nil { failure.append("mussUmwandeln Mac") }
        if DVDVersion.order([dvd, transcoded], supportsMPEG2: false).map(\.id) != ["umg", "dvd"] { failure.append("order") }
        if DVDVersion.order([dvd, transcoded], supportsMPEG2: true).map(\.id) != ["umg", "dvd"] { failure.append("order Mac") }
        if DVDVersion.order([progressive, transcoded], supportsMPEG2: true).map(\.id) != ["dvd", "umg"] { failure.append("order Mac progressive") }
        dvd.tech.playlist = .init(number: 800, name: "00800.mpls")
        if DVDVersion.isDVDOriginal(dvd) { failure.append("Blu-ray is not a DVD") }
        return failure
    }
    #endif
}
