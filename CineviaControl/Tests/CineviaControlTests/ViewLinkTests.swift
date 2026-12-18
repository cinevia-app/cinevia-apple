import Foundation
import Testing
@testable import CineviaControl

@Suite("Deep links and image size")
struct ViewLinkTests {
    @Test("Links there and back")
    func roundTrip() {
        let all: [ViewLink] = [.selection, .server, .library(search: nil), .library(search: "Blade Runner"), .settings,
                                   .playback, .series("ser-1399"), .title("tit-7"),
                                   .play(title: "tit-7", file: nil, position: nil),
                                   .play(title: "tit-7", file: "dat-3", position: 600),
                                   .play(title: "tit-7", file: nil, position: 12.5)]
        for l in all {
            let t = l.text(schema: "example")
            #expect(ViewLink(t, schema: "example") == l, "\(t)")
        }
        #expect(ViewLink.title("tit-7").text(schema: "example") == "example://title/tit-7")
        #expect(ViewLink.play(title: "tit-7", file: "dat-3", position: 600).text(schema: "example")
            == "example://play/tit-7?file=dat-3&position=600")
        #expect(ViewLink.library(search: "a b").text(schema: "example") == "example://library?search=a%20b")
    }

    @Test("server=<server_id> for title, series and play (stage B), older links without it stay valid")
    func withServer() {
        let a = ViewLink.play(title: "tit-7", file: "dat-3", position: 600)
        let t = a.text(schema: "example", server: "srv-57df1d4af049")
        #expect(t == "example://play/tit-7?file=dat-3&position=600&server=srv-57df1d4af049")
        #expect(ViewLink(t, schema: "example") == a)
        #expect(ViewLink.server(t) == "srv-57df1d4af049")
        #expect(ViewLink.title("tit-7").text(schema: "example", server: "srv-1") == "example://title/tit-7?server=srv-1")
        #expect(ViewLink.series("ser-1399").text(schema: "example", server: "srv-1") == "example://series/ser-1399?server=srv-1")
        // Targets without server ids stay without
        #expect(ViewLink.library(search: nil).text(schema: "example", server: "srv-1") == "example://library")
        #expect(ViewLink.settings.text(schema: "example", server: "srv-1") == "example://settings")
        #expect(ViewLink.title("tit-7").text(schema: "example", server: nil) == "example://title/tit-7")
        #expect(ViewLink.server("example://title/tit-7") == nil)
        #expect(ViewLink.server("example://title/tit-7?server=") == nil)
    }

    @Test("Foreign schemes and unknown targets are rejected")
    func rejected() {
        #expect(ViewLink("https://title/tit-7", schema: "example") == nil)
        #expect(ViewLink("example://titles", schema: "example") == nil)
        #expect(ViewLink("example://loeschen/tit-7", schema: "example") == nil)
        #expect(ViewLink("example://play/tit-7?position=-3", schema: "example") == nil)
        #expect(ViewLink("EXAMPLE://Library", schema: "example") == .library(search: nil))
    }

    @Test("Image size: aspect ratio stays, never larger than the image")
    func size() {
        #expect(ImageChoice().targetSize(width: 1920, height: 1080) == (1920, 1080))
        #expect(ImageChoice(maxWidth: 960).targetSize(width: 1920, height: 1080) == (960, 540))
        #expect(ImageChoice(maxHeight: 270).targetSize(width: 1920, height: 1080) == (480, 270))
        #expect(ImageChoice(maxWidth: 960, maxHeight: 270).targetSize(width: 1920, height: 1080) == (480, 270))
        #expect(ImageChoice(maxWidth: 4000).targetSize(width: 1920, height: 1080) == (1920, 1080))
    }
}
