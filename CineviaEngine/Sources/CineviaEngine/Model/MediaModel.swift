import Foundation

// Times (`Nanoseconds`, `.seconds`, `.from(seconds:)`) and `Chapter` come from CineviaCore (Modell/CoreTypes.swift).

public struct MediaInfo: Sendable, Equatable {
    public var timestampScale: UInt64 = 1_000_000
    public var duration: Nanoseconds?
    public var title: String?
    public var muxingApp: String?
    public var writingApp: String?
    /// Number of angles (Blu-ray: highest of a PlayItem, DVD: largest angle block), 1 without; and the played
    public var angle = 1
    public var playedAngle = 1
}

public enum TrackKind: Sendable, Equatable {
    case video, audio, subtitle, other(UInt64)

    init(code: UInt64) {
        switch code {
        case 1: self = .video
        case 2: self = .audio
        case 17: self = .subtitle
        default: self = .other(code)
        }
    }
}

/// Color information from the container (Matroska `Colour`), values per ISO/IEC 23091-2 (as in H.264/HEVC VUI).
public struct ColourInfo: Sendable, Equatable {
    public var matrixCoefficients: UInt64?
    public var bitsPerChannel: UInt64?
    /// 1 = limited (TV), 2 = full
    public var range: UInt64?
    public var transferCharacteristics: UInt64?
    public var primaries: UInt64?
    public var maxCLL: UInt64?
    public var maxCase: UInt64?
    public var mastering: MasteringDisplay?

    public var isEmpty: Bool { self == ColourInfo() }
}

/// SMPTE ST 2086. Chromaticities as CIE 1931 xy, luminance in cd/m².
public struct MasteringDisplay: Sendable, Equatable {
    public var red: (x: Double, y: Double)
    public var green: (x: Double, y: Double)
    public var blue: (x: Double, y: Double)
    public var whitePoint: (x: Double, y: Double)
    public var maxLuminance: Double
    public var minLuminance: Double

    public static func == (a: Self, b: Self) -> Bool {
        a.red == b.red && a.green == b.green && a.blue == b.blue && a.whitePoint == b.whitePoint
            && a.maxLuminance == b.maxLuminance && a.minLuminance == b.minLuminance
    }
}

public struct VideoSettings: Sendable, Equatable {
    public var pixelWidth: Int = 0
    public var pixelHeight: Int = 0
    public var displayWidth: Int?
    public var displayHeight: Int?
    public var displayUnit: UInt64 = 0
    public var interlaced: UInt64 = 0
    public var colour = ColourInfo()
}

public struct AudioSettings: Sendable, Equatable {
    public var samplingFrequency: Double = 8000
    public var outputSamplingFrequency: Double?
    public var channels: Int = 1
    public var bitDepth: Int?
}

/// BlockAdditionMapping (e.g. Dolby Vision: dvcC/dvvC in ExtraData).
public struct BlockAdditionMapping: Sendable, Equatable {
    public var idValue: UInt64?
    public var idType: UInt64?
    public var extraData: Data?
}

public struct MediaTrack: Sendable, Equatable, Identifiable {
    public var number: UInt64 = 0
    public var uid: UInt64 = 0
    public var kind: TrackKind = .other(0)
    public var codecID: String = ""
    public var codecPrivate: Data?
    public var name: String?
    /// ISO 639-2 (Matroska `Language`), default "eng"
    public var language: String = "eng"
    public var languageBCP47: String?
    public var isEnabled = true
    public var isDefault = true
    public var isForced = false
    public var defaultDuration: Nanoseconds?
    public var codecDelay: Nanoseconds = 0
    public var seekPreRoll: Nanoseconds = 0
    public var video: VideoSettings?
    public var audio: AudioSettings?
    public var blockAdditionMappings: [BlockAdditionMapping] = []
    /// Header stripping (ContentCompAlgo 3): these bytes belong in front of every frame.
    public var strippedHeader: Data?
    /// Other compression/encryption that the engine cannot handle.
    public var unsupportedEncoding: String?
    /// Playable core in the same stream, e.g. "A_AC3" for TrueHD on Blu-ray (AC-3 frames in the same PID).
    /// The demuxer then delivers only the core frames.
    public var coreCodecID: String?
    /// Track from an audio file of the server (companion audio, task Engine 54), not from the video's file
    public var companionAudio = false
    /// Companion audio: source track in the original from which the server created it (for Blu-ray the PID)
    public var derivedFrom: UInt64?
    /// Codec with which the engine actually decodes the track
    public var playbackCodecID: String { coreCodecID ?? codecID }

    public var id: UInt64 { number }

    /// Frame rate from DefaultDuration, if present.
    public var frameRate: Double? {
        guard let d = defaultDuration, d > 0 else { return nil }
        return 1_000_000_000 / Double(d)
    }
}

public struct CuePoint: Sendable, Equatable {
    public var time: Nanoseconds
    public var track: UInt64
    /// Absolute position of the cluster in the source
    public var clusterOffset: Int64
    public var relativePosition: UInt64?
}

public struct ChapterEdition: Sendable, Equatable {
    public var uid: UInt64?
    public var isDefault = false
    public var isOrdered = false
    public var chapters: [Chapter] = []
}

/// A block from a cluster. With lacing it contains several frames of the same track.
public struct MediaPacket: Sendable {
    public var track: UInt64
    /// Presentation time of the first frame
    public var timestamp: Nanoseconds
    /// Decode time, if the container knows it (MPEG-TS); Matroska stores none.
    public var decodeTimestamp: Nanoseconds?
    /// BlockDuration or DefaultDuration × frame count
    public var duration: Nanoseconds?
    public var isKeyframe: Bool
    public var isInvisible: Bool
    public var isDiscardable: Bool
    public var frames: [Data]
    /// BlockAdditions (BlockAddID -> data), only from BlockGroups
    public var additions: [(id: UInt64, data: Data)] = []
    /// Absolute position of the block in the source (diagnostics)
    public var offset: Int64
    public var fromBlockGroup: Bool

    public var byteCount: Int { frames.reduce(0) { $0 + $1.count } }
}
