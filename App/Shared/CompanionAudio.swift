import CineviaEngine
import CineviaControl
import CineviaProtocol
import Foundation

/// Companion audio (task Engine 54, Server 70): the server provides DTS tracks once as an E-AC-3 audio file next to the
/// original (`<image>.p800.eac3.mka`). The app
///
/// 1. reports DTS in the negotiation as only partially playable (`capabilities.audio_eingeschraenkt: ["dts", "dtshd"]`,
///    additive; older servers skip the field and deliver as before), so the server prefers the companion audio track;
/// 2. takes from the chosen offer the audio tracks with a `file_id` other than the version's (`audio[].file_id`,
///    `audio[].url`, `audio[].track` = track in the audio file, optional `audio[].abgeleitet_von`) and hands them to the engine
///    (`PlaybackEngine.open(url:companionAudio:)`), which plays video from the image and audio from the audio file together.
///
/// Protocol: docs/companion-audio.md (agreed with the server session via the docs).
enum CompanionAudio {
    /// Codecs the engine plays only partially (its own DTS core decoder, predictor estimated)
    static let limited: [AudioCodec] = [.dts, .dtshd]

    /// Request with `capabilities.audio_eingeschraenkt` (the field is missing in the submodule's `Capabilities`, hence as JSON)
    static func request(_ a: NegotiateRequest) -> JSONValue {
        guard let d = try? JSONEncoder().encode(a), var j = try? JSONDecoder().decode(JSONValue.self, from: d),
              case .object(var o) = j, case .object(var f)? = o["capabilities"] else {
            return (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(a))) ?? .null
        }
        f["audio_limited"] = .list(limited.map { .text($0.rawValue) })
        o["capabilities"] = .object(f)
        j = .object(o)
        return j
    }

    /// Is this audio track of the offer companion audio (from a file other than the version)?
    static func isCompanionAudio(_ a: Offer.Audio, in offer: Offer) -> Bool {
        guard let d = a.fileId, !d.isEmpty else { return false }
        return d != offer.fileId
    }

    /// Companion audio tracks of the offer for the engine (range address resolved relative to the server address). HLS offers
    /// carry the companion audio as renditions; there is often no separate `url` per track, in which case it is dropped here.
    static func tracks(_ offer: Offer, address: String) -> [CompanionAudioTrack] {
        (offer.audio ?? []).compactMap { a in
            guard isCompanionAudio(a, in: offer), let u = a.url,
                  let url = ServerProtocol.shared.url(u, address: address), a.track >= 0 else { return nil }
            return CompanionAudioTrack(url: url, track: UInt64(a.track), fileID: a.fileId, language: a.language, derivedFrom: nil)
        }
    }
}
