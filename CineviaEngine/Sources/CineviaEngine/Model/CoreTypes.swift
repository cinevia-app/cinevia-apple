import CineviaCore

// Types from CineviaCore that the engine uses unchanged. Aliased here so that the app only imports
// CineviaEngine and no file in the engine has to import CineviaCore to see them.
//
// Same name, but different (they stay in the engine; files with `import CineviaCore` reach them
// via `CineviaEngine.` or `CineviaCore.`): `FileProvider`/`FileProviderError` (engine: `ByteSource`
// and `Data`, core: `RangeReader` and `[UInt8]`), `BlurayDisc` (engine: with demuxer and clip sources),
// `DVDDisc` (engine: demuxer over the VOBs, structure from the core in `core`), `MatroskaBlock`.

/// Times: nanoseconds; `.seconds` and `Nanoseconds.from(seconds:)` from the core.
public typealias Nanoseconds = CineviaCore.Nanoseconds
public typealias Chapter = CineviaCore.Chapter

// MPLS and CLPI (Blu-ray): the core's readers, with HDR fields per video stream (dynamicRange, colorSpace, hdrPlus)
public typealias BlurayPlaylist = CineviaCore.BlurayPlaylist
public typealias BlurayPlayItem = CineviaCore.BlurayPlayItem
public typealias BlurayStream = CineviaCore.BlurayStream
public typealias BlurayMark = CineviaCore.BlurayMark
public typealias BlurayClipInfo = CineviaCore.BlurayClipInfo
public typealias BlurayError = CineviaCore.BlurayError

// DVD structure from the IFO files (core): titles, tracks, program chains, cells, time map
public typealias DVDTitle = CineviaCore.DVDTitle
public typealias DVDVideo = CineviaCore.DVDVideo
public typealias DVDAudio = CineviaCore.DVDAudio
public typealias DVDSubtitle = CineviaCore.DVDSubtitle
public typealias DVDTitleRecord = CineviaCore.DVDTitleRecord
public typealias DVDProgramChain = CineviaCore.DVDProgramChain
public typealias DVDCell = CineviaCore.DVDCell
public typealias DVDTimeMap = CineviaCore.DVDTimeMap
