import CineviaProtocol
import Foundation

/// UHD from Blu-ray images over HLS (task Engine 52, part 2; server `hls_disc_image`, task Server 69).
///
/// The app reports `img`/`iso` as its own container (the engine reads images itself); then the server offers no
/// HLS remux. If the chosen version is an image with more than 1100 lines (UHD), the app asks a second time with
/// capabilities for the system player: `hls` instead of `img`/`iso`, audio without LPCM and DTS (HLS does not play it). If the
/// server offers `kind: remux` for the same file, the engine plays it through AVPlayer; the image remains the fallback.
/// To turn off (comparison, measurement): `-app.hls_disc_image NO` or the setting `app.hls_disc_image` false.
enum HLSDiscImage {
    /// From this many lines on a version counts as UHD (task: "over 1100 lines")
    static let minLines = 1100

    /// `bool(forKey:)` instead of `as? Bool`: the launch argument `-app.hls_disc_image NO` yields the text "NO", not a Bool
    /// (until Engine 53 HLS therefore stayed on)
    static var isEnabled: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "app.hls_disc_image") == nil ? true : d.bool(forKey: "app.hls_disc_image")
    }

    /// Is the chosen version a candidate for HLS? Image (container or file type) with UHD
    static func comesInQuestion(_ a: Offer, file d: File?) -> Bool {
        guard a.proto == .range, a.kind != .remux else { return false }
        let discImage = [Container.img, .iso].contains(a.container ?? d?.tech.container ?? Container(rawValue: ""))
            || d.map { [FileKind.img, .iso].contains($0.kind) } == true
        guard discImage, let h = d?.tech.video?.height else { return false }
        return h > minLines
    }

    /// Capabilities for the second negotiation
    static func capabilities(_ f: Capabilities) -> Capabilities {
        var g = f
        g.container = f.container.filter { ![Container.img, .iso].contains($0) } + [.hls]
        g.audio = f.audio.filter { ![AudioCodec.pcm, .dts].contains($0) }
        return g
    }

    /// The remux offer for the same file from the second response
    static func offer(_ response: NegotiateResponse, file: String) -> Offer? {
        response.offers.first { $0.kind == .remux && $0.proto == .hls && $0.fileId == file }
    }
}
