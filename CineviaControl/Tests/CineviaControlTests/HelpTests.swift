import Testing
@testable import CineviaControl

@Suite("Help")
struct HelpTests {
    @Test("Questions in both languages find their topic")
    func questions() {
        #expect(HelpAnswer(question: "How do I use the iPhone as a remote?", topic: nil, language: "en").topic == "iphone-remote")
        #expect(HelpAnswer(question: "Der Apple TV zeigt einen Code an, wo gebe ich ihn ein?", topic: nil, language: "de").topic == "which-code")   // language-check: german-data
        #expect(HelpAnswer(question: "xqzt vlorp", topic: nil, language: "en").text.contains("nothing on this"))
    }

    @Test("Topics, sections and the overview")
    func topics() {
        #expect(HelpAnswer(question: nil, topic: "pair", language: "en").text.hasPrefix("# Pairing"))
        #expect(HelpAnswer(question: nil, topic: "playback", language: "en").text.contains("- hdr:"))
        #expect(HelpAnswer(question: nil, topic: nil, language: "en").text.contains("- discs:"))
    }
}
