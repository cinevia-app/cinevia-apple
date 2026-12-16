import Foundation

// Zeiten (`Nanoseconds`, `.seconds`, `.from(seconds:)`) und `Chapter` kommen aus FilmhortKern (Modell/KernTypen.swift).

public struct MediaInfo: Sendable, Equatable {
    public var timestampScale: UInt64 = 1_000_000
    public var duration: Nanoseconds?
    public var title: String?
    public var muxingApp: String?
    public var writingApp: String?
    /// Zahl der Winkel (Blu-ray: hoechste eines PlayItems, DVD: groesster Winkelblock), 1 ohne; und der gespielte
    public var winkel = 1
    public var gespielterWinkel = 1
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

/// Farbangaben aus dem Container (Matroska `Colour`), Werte nach ISO/IEC 23091-2 (wie in H.264/HEVC-VUI).
public struct ColourInfo: Sendable, Equatable {
    public var matrixCoefficients: UInt64?
    public var bitsPerChannel: UInt64?
    /// 1 = eingeschraenkt (TV), 2 = voll
    public var range: UInt64?
    public var transferCharacteristics: UInt64?
    public var primaries: UInt64?
    public var maxCLL: UInt64?
    public var maxFALL: UInt64?
    public var mastering: MasteringDisplay?

    public var isEmpty: Bool { self == ColourInfo() }
}

/// SMPTE ST 2086. Chromatizitaeten als CIE-1931-xy, Leuchtdichte in cd/m².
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

/// BlockAdditionMapping (z. B. Dolby Vision: dvcC/dvvC in ExtraData).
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
    /// ISO 639-2 (Matroska `Language`), Standard "eng"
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
    /// Header Stripping (ContentCompAlgo 3): diese Bytes gehoeren vor jedes Bild.
    public var strippedHeader: Data?
    /// Andere Kompression/Verschluesselung, die die Engine nicht kann.
    public var unsupportedEncoding: String?
    /// Abspielbarer Kern im selben Strom, z. B. "A_AC3" bei TrueHD auf Blu-ray (AC-3-Rahmen im selben PID).
    /// Der Demuxer liefert dann nur die Kern-Rahmen.
    public var coreCodecID: String?
    /// Spur aus einer Tondatei des Servers (Begleitton, Auftrag Engine 54), nicht aus der Datei des Bildes
    public var begleitton = false
    /// Begleitton: Quellspur im Original, aus der der Server sie erzeugt hat (bei Blu-ray die PID)
    public var abgeleitetVon: UInt64?
    /// Codec, mit dem die Engine die Spur tatsaechlich dekodiert
    public var playbackCodecID: String { coreCodecID ?? codecID }

    public var id: UInt64 { number }

    /// Bildrate aus DefaultDuration, falls vorhanden.
    public var frameRate: Double? {
        guard let d = defaultDuration, d > 0 else { return nil }
        return 1_000_000_000 / Double(d)
    }
}

public struct CuePoint: Sendable, Equatable {
    public var time: Nanoseconds
    public var track: UInt64
    /// Absolute Position des Clusters in der Quelle
    public var clusterOffset: Int64
    public var relativePosition: UInt64?
}

public struct ChapterEdition: Sendable, Equatable {
    public var uid: UInt64?
    public var isDefault = false
    public var isOrdered = false
    public var chapters: [Chapter] = []
}

/// Ein Block aus einem Cluster. Bei Lacing enthaelt er mehrere Bilder/Rahmen derselben Spur.
public struct MediaPacket: Sendable {
    public var track: UInt64
    /// Darstellungszeit des ersten Rahmens
    public var timestamp: Nanoseconds
    /// Decodierzeit, falls der Container sie kennt (MPEG-TS); Matroska speichert keine.
    public var decodeTimestamp: Nanoseconds?
    /// BlockDuration oder DefaultDuration × Rahmenzahl
    public var duration: Nanoseconds?
    public var isKeyframe: Bool
    public var isInvisible: Bool
    public var isDiscardable: Bool
    public var frames: [Data]
    /// BlockAdditions (BlockAddID -> Daten), nur aus BlockGroups
    public var additions: [(id: UInt64, data: Data)] = []
    /// Absolute Position des Blocks in der Quelle (Diagnose)
    public var offset: Int64
    public var fromBlockGroup: Bool

    public var byteCount: Int { frames.reduce(0) { $0 + $1.count } }
}
