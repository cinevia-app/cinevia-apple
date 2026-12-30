import Testing
@testable import CineviaEngine

@Suite("Stream ID extension (TrueHD with AC-3 core)")
struct StreamIDExtensionTests {
    @Test("Header like on a Blu-ray", arguments: [UInt8(0x72), 0x76])
    func bluray(_ kind: UInt8) {
        let pes: [UInt8] = [0, 0, 1, 0xFD, 0, 40, 0x81, 0x81, 8, 0x21, 0, 1, 0, 1, 0x01, 0x81, kind, 0x0B, 0x77]
        #expect(TransportStreamDemuxer.streamIDExtension(pes) == kind)
    }

    @Test("Without the field")
    func without() {
        #expect(TransportStreamDemuxer.streamIDExtension([0, 0, 1, 0xBD, 0, 40, 0x81, 0x80, 5, 0x21, 0, 1, 0, 1, 0x0B, 0x77] as [UInt8]) == nil)
    }
}
