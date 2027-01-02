import CineviaControl
import CineviaEngine
import CineviaProtocol
import Foundation
import Testing

extension AppTests {
    @Suite @MainActor
    struct LocationChangeTests {
        // NET-012: texts as the engine reports them (PlaybackEngine `state = .failed(…)`)
        @Test func onlyReadErrors() {
            for reason in ["\(ByteSourceError.http(status: 502, url: URL(string: "http://127.0.0.1/x")!))", "\(URLError(.networkConnectionLost))"] {
                #expect(LibraryPlayback.isLocationDependent(reason), "\(reason)")
            }
            for reason in ["Seeking: \(FormatError.unsupportedCodec("V_X"))", "Video: unknown", "No playable track",
                           "VC-1: \(AudioTrackChoice.needsConverter) (no decoder)"] {
                #expect(!LibraryPlayback.isLocationDependent(reason), "\(reason)")
            }
        }

        /// Two locations, both broken: the second is tried once, then the error stays
        @Test func eachLocationOnce() async throws {
            let d = TestDefaults(), server = try TestServer()
            server.fail("GET /files/dat-1/stream", 404)
            func place(_ n: Int) -> Location { Location(id: "loc-\(n)", sourceId: "src-\(n)", path: "a.mkv", reachable: true) }
            server.on("GET /files/dat-1", value: File(id: "dat-1", titleId: "tit-1", kind: .mkv, locations: [place(1), place(2)], tech: Tech(container: .mkv)))
            let c = pairedConnection(server, defaults: d.value), session = AppSession(), engine = PlaybackEngine(audioOff: true)
            let settings = AppSettings(defaults: d.value)
            let t = try c.streamTarget(file: "dat-1", location: "loc-1")
            session.openFile(t.url, engine: engine, header: t.header, network: t.session, file: "dat-1")
            session.titleID = "tit-1"; session.fileID = "dat-1"; session.storageLocationID = "loc-1"
            func failed() -> Bool { if case .failed = engine.state { true } else { false } }
            #expect(await eventually(15, failed))
            #expect(await LibraryPlayback.changeLocation(position: 700, server: c, session: session, engine: engine, settings: settings))
            #expect(session.storageLocationID == "loc-2" && session.failedLocations == ["loc-1"])
            #expect(await eventually(15) { server.requests().contains { $0.path.contains("location=loc-2") } })
            #expect(await eventually(15, failed))
            #expect(await LibraryPlayback.changeLocation(position: 700, server: c, session: session, engine: engine, settings: settings) == false)
            session.closeNow(engine: engine)
        }
    }
}
