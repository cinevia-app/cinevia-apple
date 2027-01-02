import Testing

@Suite struct PosterTests {
    // BIB-018
    @Test func imageKindPathsAreKnownToServer() {
        for k in [ImageKind.poster, .backdrop, .logo, .map] { #expect(["poster", "backdrop", "logo"].contains(k.path), "\(k)") }
        #expect(ImageKind.map.path == "backdrop")
    }
}
