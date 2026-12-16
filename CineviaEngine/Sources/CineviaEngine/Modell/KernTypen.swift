import FilmhortKern

// Typen aus FilmhortKern, die die Engine unveraendert benutzt. Als Typalias hier, damit die App nur
// CineviaEngine importiert und in der Engine keine Datei FilmhortKern importieren muss, um sie zu sehen.
//
// Gleich benannt, aber verschieden (bleiben in der Engine, gehen in Dateien mit `import FilmhortKern`
// ueber `CineviaEngine.` bzw. `FilmhortKern.`): `FileProvider`/`FileProviderError` (Engine: `ByteSource`
// und `Data`, Kern: `Bereichsleser` und `[UInt8]`), `BlurayDisc` (Engine: mit Demuxer und Clip-Quellen),
// `DVDDisc` (Engine: Demuxer ueber die VOBs, Aufbau vom Kern in `kern`), `MatroskaBlock`.

/// Zeiten: Nanosekunden; `.seconds` und `Nanoseconds.from(seconds:)` aus dem Kern.
public typealias Nanoseconds = FilmhortKern.Nanoseconds
public typealias Chapter = FilmhortKern.Chapter

// MPLS und CLPI (Blu-ray): Leser des Kerns, mit HDR-Feldern je Videostrom (dynamicRange, colorSpace, hdrPlus)
public typealias BlurayPlaylist = FilmhortKern.BlurayPlaylist
public typealias BlurayPlayItem = FilmhortKern.BlurayPlayItem
public typealias BlurayStream = FilmhortKern.BlurayStream
public typealias BlurayMark = FilmhortKern.BlurayMark
public typealias BlurayClipInfo = FilmhortKern.BlurayClipInfo
public typealias BlurayError = FilmhortKern.BlurayError

// DVD-Aufbau aus den IFO-Dateien (Kern): Titel, Spuren, Programmketten, Zellen, Zeitkarte
public typealias DVDTitel = FilmhortKern.DVDTitel
public typealias DVDVideo = FilmhortKern.DVDVideo
public typealias DVDAudio = FilmhortKern.DVDAudio
public typealias DVDUntertitel = FilmhortKern.DVDUntertitel
public typealias DVDTitelsatz = FilmhortKern.DVDTitelsatz
public typealias DVDProgrammkette = FilmhortKern.DVDProgrammkette
public typealias DVDZelle = FilmhortKern.DVDZelle
public typealias DVDZeitkarte = FilmhortKern.DVDZeitkarte
