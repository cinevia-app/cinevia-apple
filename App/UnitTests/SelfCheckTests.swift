import Testing

/// The self-checks that so far only ran by launch argument (`-version-picker-check`, `-series-check`)
@Suite @MainActor
struct SelfCheckTests {
    @Test func versionSelection() { #expect(VersionSelection.selfCheck() == []) }

    @Test func series() { #expect(Series.selfCheck() == []) }
}
