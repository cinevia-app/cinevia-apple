import FilmhortKern
import Foundation

// Disc-Abbilder (.img, .iso) ueber den Disc-Kern des Servers (FilmhortKern im Submodul Abhaengigkeiten/filmhort):
// UDF 1.02-2.50 mit Metadaten-Partition, sonst ISO 9660. Der Kern liest nur gegen `Bereichsleser`; die Engine setzt
// ihre `ByteSource` davor (Datei, HTTP mit Bearer und festgenageltem Schluessel). Die Verwaltung (Deskriptoren,
// Verzeichnisse) liest der Kern ueber seinen `Zwischenspeicher` in 64-KB-Bloecken; die Dateiinhalte liest die Engine
// selbst ueber die Abschnitte des Eintrags, damit grosse Lesezugriffe nicht in 64-KB-Stuecke zerfallen.

/// `ByteSource` der Engine als `Bereichsleser` des Kerns
struct KernLeser: Bereichsleser {
    let quelle: any ByteSource
    let groesse: UInt64

    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        guard bereich.upperBound <= groesse else { throw LeseFehler.ausserhalb(bereich, groesse: groesse) }
        var out: [UInt8] = []
        out.reserveCapacity(bereich.count)
        var pos = bereich.lowerBound
        while pos < bereich.upperBound {
            let d = try await quelle.read(at: Int64(pos), count: Int(bereich.upperBound - pos))
            guard !d.isEmpty else { throw LeseFehler.kurzGelesen(erwartet: bereich.count, erhalten: out.count) }
            out.append(contentsOf: d)
            pos += UInt64(d.count)
        }
        return out
    }
}

/// Dateien eines Abbilds als `FileProvider` der Engine. Pfade ohne fuehrenden Schraegstrich, Gross-/Kleinschreibung egal.
public struct AbbildFileProvider: CineviaEngine.FileProvider {
    public let dateisystem: any Dateisystem
    let quelle: any ByteSource
    private let verzeichnisse = Verzeichnisse()

    public static func open(_ source: any ByteSource) async throws -> AbbildFileProvider {
        guard let n = try await source.length(), n > 0 else { throw CineviaEngine.FileProviderError.notFound("Abbild ohne Laenge") }
        let fs = try await Abbild.oeffnen(Zwischenspeicher(KernLeser(quelle: source, groesse: UInt64(n))))
        return AbbildFileProvider(dateisystem: fs, quelle: source)
    }

    public var description: String { "\(dateisystem.art.rawValue.uppercased()) \(dateisystem.bezeichnung) in \(quelle.description)" }

    /// Eintrag zu einem Pfad, `nil` wenn es ihn nicht gibt
    public func entry(_ path: String) async throws -> Abbildeintrag? {
        var aktuell = dateisystem.wurzel
        for teil in path.split(separator: "/") where !teil.isEmpty {
            guard aktuell.istVerzeichnis else { return nil }
            let t = String(teil)
            let kinder = try await children(aktuell)
            guard let k = kinder.first(where: { $0.name == t }) ?? kinder.first(where: { $0.name.lowercased() == t.lowercased() })
            else { return nil }
            aktuell = k
        }
        return aktuell
    }

    /// Inhalt eines Verzeichnisses (zwischengespeichert)
    public func children(_ dir: Abbildeintrag) async throws -> [Abbildeintrag] {
        if let k = await verzeichnisse.get(dir) { return k }
        let k = try await dateisystem.inhalt(von: dir)
        await verzeichnisse.set(dir, k)
        return k
    }

    public func source(_ path: String) throws -> any ByteSource { LazyAbbildDatei(provider: self, path: path) }

    public func list(_ directory: String) async throws -> [String] {
        guard let d = try await entry(directory), d.istVerzeichnis else { throw CineviaEngine.FileProviderError.notFound(directory) }
        return try await children(d).map(\.name).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        guard let e = try await entry(path), !e.istVerzeichnis else { return nil }
        guard e.groesse <= UInt64(Self.contentsLimit) else { throw CineviaEngine.FileProviderError.tooLarge(path, Int(e.groesse)) }
        return try await AbbildDatei(quelle: quelle, eintrag: e).read(at: 0, count: Int(e.groesse))
    }

    /// Datei als Quelle, Eintrag sofort aufgeloest
    public func fileSource(_ path: String) async throws -> AbbildDatei {
        guard let e = try await entry(path), !e.istVerzeichnis else { throw CineviaEngine.FileProviderError.notFound(path) }
        return AbbildDatei(quelle: quelle, eintrag: e)
    }
}

private actor Verzeichnisse {
    private var cache: [Abbildeintrag: [Abbildeintrag]] = [:]
    func get(_ d: Abbildeintrag) -> [Abbildeintrag]? { cache[d] }
    func set(_ d: Abbildeintrag, _ k: [Abbildeintrag]) { cache[d] = k }
}

/// Eine Datei im Abbild: Lesezugriffe gehen ueber die Abschnitte direkt an die Quelle des Abbilds, Luecken sind Nullen.
public struct AbbildDatei: ByteSource {
    let quelle: any ByteSource
    public let eintrag: Abbildeintrag

    public func length() async throws -> Int64? { Int64(eintrag.groesse) }
    public var description: String { "\(eintrag.name) im Abbild \(quelle.description)" }
    public var isRemote: Bool { quelle.isRemote }
    /// Extents im Dateisystem vor dem Zusammenfassen (Diagnose)
    public var extentCount: Int { eintrag.extents }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        let size = Int64(eintrag.groesse)
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let end = min(size, offset + Int64(count))
        var out = Data()
        out.reserveCapacity(Int(end - offset))
        var filePos: Int64 = 0
        for a in eintrag.abschnitte {
            let aEnd = filePos + Int64(a.laenge)
            defer { filePos = aEnd }
            if aEnd <= offset { continue }
            if filePos >= end { break }
            let von = max(offset, filePos), bis = min(end, aEnd)
            if let p = a.position {
                var pos = Int64(p) + von - filePos
                var left = Int(bis - von)
                while left > 0 {
                    let d = try await quelle.read(at: pos, count: left)
                    guard !d.isEmpty else { throw ByteSourceError.readFailed(0) }
                    out.append(d)
                    pos += Int64(d.count); left -= d.count
                }
            } else {
                out.append(Data(count: Int(bis - von)))
            }
        }
        return out
    }
}

/// `source(_:)` ist synchron; der Eintrag wird beim ersten Zugriff aufgeloest.
final class LazyAbbildDatei: ByteSource, @unchecked Sendable {
    let provider: AbbildFileProvider
    let path: String
    private let lock = NSLock()
    private var resolved: AbbildDatei?

    init(provider: AbbildFileProvider, path: String) { self.provider = provider; self.path = path }

    var description: String { "\(path) im Abbild \(provider.quelle.description)" }
    var isRemote: Bool { provider.quelle.isRemote }

    private func file() async throws -> AbbildDatei {
        if let r = lock.withLock({ resolved }) { return r }
        let r = try await provider.fileSource(path)
        lock.withLock { resolved = r }
        return r
    }

    func length() async throws -> Int64? { try await file().length() }
    func read(at offset: Int64, count: Int) async throws -> Data { try await file().read(at: offset, count: count) }
}
