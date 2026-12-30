import Foundation

// Files on the owner's test machine outside the repository: ~/Testdaten, shared with the server repository.
// Folder and file names there are data on that machine, not code, and stay as they are; this file is the only place
// that names them (scripts/language-check/allow.txt).
enum ExternalTestData {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Testdaten")
    static let dtsFolder = folder.appendingPathComponent("dts")
    static let vc1Folder = folder.appendingPathComponent("vc1")
    /// Reference decode by ffmpeg next to each DTS file: `<name>.referenz.wav`
    static let referenceSuffix = ".referenz.wav"
    /// DTS core only (`ffmpeg -core_only 1`): `<name>.kern.wav`
    static let coreSuffix = ".kern.wav"
    /// DTS-HD MA 5.1, loud scene, 60 s
    static let dtsHDLoud60s = "dtshd_ma_51_laut_60s"
    /// DTS-HD MA 5.1, real movie excerpt, 30 s
    static let dtsHDReal30s = "dtshd_ma_51_real_30s"
}
