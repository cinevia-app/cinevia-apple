import CineviaEngine
import Foundation
import Testing

/// The text of a read error is shown on screen and logged: it names the address, never the access inside it.
@Suite struct ByteSourceErrorTests {
    let url = URL(string: "https://name:secret@host.example:48444/api/v2/files/dat-2/stream?access=z1_abc")!

    @Test func textNamesTheAddressWithoutAccess() {
        #expect("\(ByteSourceError.http(status: 401, url: url, code: "token_invalid"))"
            == "HTTP 401 (token_invalid) for https://host.example:48444/api/v2/files/dat-2/stream")
        for e in [ByteSourceError.rangeNotSupported(url), .invalidResponse(url)] {
            #expect(!"\(e)".contains("z1_abc") && !"\(e)".contains("secret"))
        }
    }
}
