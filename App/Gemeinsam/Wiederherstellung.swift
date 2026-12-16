import FilmhortProtokoll
import SwiftUI

// Zustand wiederherstellen: tvOS wirft Apps aus dem Speicher, iOS auch. Die App schreibt ihren Zustand (Pfad der
// Ansichten, laufende Wiedergabe mit Stelle) in den Katalog-Zwischenspeicher (Caches/Katalog/zustand.json): bei jeder
// Aenderung des Pfads, waehrend der Wiedergabe alle 5 s und beim Wechsel in den Hintergrund. Beim naechsten Start
// (Server gekoppelt, nach einer Einrichtungskarte) oeffnet sie die letzte Ansicht wieder; war eine Wiedergabe
// unterbrochen (App beendet, nicht vom Nutzer geschlossen, ab 5 s und vor 95 %), zeigt sie die Karte "Weiterschauen bei
// 1:23:45?" mit Fortsetzen (Fokus) und Mediathek. Aelter als 14 Tage: nichts. Startargument -wiederherstellen an|aus;
// ohne Argument aus, wenn die App mit Testargumenten (-server, -steuerung-port, -titel) startet.
// Seit Engine 29 auch die Mediathek selbst (docs/offen.md 1g): Suche, Filter (Alle/Filme/Serien), Genre, Jahre,
// Sortierung und die Rollposition als Kennung der obersten sichtbaren Kachel des Rasters (tvOS: der Kachel mit dem
// Fokus). Geschrieben bei jeder Aenderung (Suche nach 1 s Ruhe), die Rollposition, wenn das Rollen endet; beim Start
// vor dem Laden der Liste gesetzt, das Raster rollt danach zur Kachel (tvOS: Fokus dorthin).

@Observable @MainActor
final class Wiederherstellung {
    struct Stand: Codable, Equatable {
        var pfad: [String] = []
        var wiedergabe: Wiedergabe?
        var gespeichert = Date()
        /// Schluessel des Servers, zu dem Pfad und Wiedergabe gehoeren (Serverwahl: IDs gelten nur dort); aeltere Staende
        /// ohne Server gelten fuer den eingetragenen
        var server: String?
        /// Suche, Filter und Rollposition der Mediathek (ab Engine 29; aeltere Staende ohne)
        var mediathek: Mediathek?

        struct Mediathek: Codable, Equatable {
            var suche = ""
            /// `TitelListe.Filter`: alle, filme, serien
            var filter = "alle"
            var genre: String?
            var jahrVon: Int?
            var jahrBis: Int?
            var sortierung: String?
            /// Oberste sichtbare Kachel des Rasters (iOS, Mac) bzw. die mit dem Fokus (tvOS), etwa `titel:tit-2005`; nil = oben
            var oben: String?
            /// `Oberflaeche.Bereich` (Engine 51): start, filme, serien, bibliothek, suche; fehlt bei Staenden bis Build 12
            var bereich: String?

            var leer: Bool { self == Mediathek() || self == Mediathek(bereich: "start") }
        }

        struct Wiedergabe: Codable, Equatable {
            var titelID: String
            var dateiID: String?
            var name: String
            var position: Double
            var dauer: Double?
        }
    }

    static let hoechstensAlt: TimeInterval = 14 * 86_400

    /// Karte "Weiterschauen bei …?" (nach einem Neustart mit unterbrochener Wiedergabe)
    private(set) var karte: Stand.Wiedergabe?
    /// Beim Start wiederhergestellter Pfad (fuer ansicht_lesen und Tests)
    private(set) var wiederhergestellt: [String]?
    /// Beim Start auf diesen Server umgeschaltet, weil der Stand zu ihm gehoerte (Stufe B)
    private(set) var umgeschaltet: String?
    /// Was zuletzt geschrieben wurde
    private(set) var stand = Stand()
    /// Beim Start wiederhergestellte Mediathek (fuer diagnose_lesen und Tests)
    private(set) var mediathekWiederhergestellt: Stand.Mediathek?
    /// Kachel, zu der das Raster nach dem Start rollen soll (bis es dort ist oder aufgibt)
    var rollZiel: String?
    /// Ergebnis des Rollens nach dem Start: "gerollt", "fokus", "nicht gefunden" (diagnose_lesen)
    private(set) var rollErgebnis: String?
    /// Oberste sichtbare Kachel jetzt (vom Raster gemeldet; zaehlt nicht fuer die Beobachtung, rollen rechnet nichts neu)
    @ObservationIgnored var sichtbarOben: String?
    /// Zaehler der Listenwechsel (Suche, Filter, Kriterien; sofort, nicht erst nach der Ruhe zum Merken) und Stand zu
    /// Beginn des laufenden Rollens: ein Rollende, das vor dem letzten Wechsel begann, gehoert zur alten Liste und wird
    /// nicht gemerkt (tvOS-Wackler `testSucheUndFilter`, docs/offen.md 1o (6))
    @ObservationIgnored private(set) var listenWechsel = 0
    @ObservationIgnored var rollBeginnWechsel: Int?
    /// Sichtbare Kacheln des Rasters (onScrollTargetVisibilityChange), ausgewertet erst, wenn das Rollen endet
    @ObservationIgnored var sichtbareKacheln: Set<String> = []
    let automatisch: Bool
    @ObservationIgnored private var erledigt = false
    @ObservationIgnored var abspielen: ((Stand.Wiedergabe) async -> Void)?
    @ObservationIgnored private let datei: URL
    nonisolated private static let schreiber = DispatchQueue(label: "app.wiederherstellung", qos: .utility)

    init() {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        datei = basis.appending(path: "Katalog").appending(path: "zustand.json")
        switch Startargumente.wert("-wiederherstellen") {
        case "an"?: automatisch = true
        case "aus"?: automatisch = false
        default:
            automatisch = !Startargumente.steuerungImTest && Startargumente.wert("-server") == nil && Startargumente.wert("-titel") == nil
        }
        if let d = try? Data(contentsOf: datei), let s = try? JSONDecoder().decode(Stand.self, from: d) { stand = s }
    }

    // MARK: Schreiben

    func merkePfad(_ pfad: [Oberflaeche.Ziel]) {
        guard erledigt || !automatisch else { return } // vor dem Wiederherstellen nicht ueberschreiben
        stand.pfad = pfad.map(\.name)
        schreibe()
    }

    func merkeWiedergabe(_ w: Stand.Wiedergabe?) {
        guard erledigt || !automatisch else { return }
        stand.wiedergabe = w
        schreibe()
    }

    /// Zuletzt gemeldeter Bereich der Mediathek (`Oberflaeche.bereich`)
    @ObservationIgnored private var letzterBereich: Oberflaeche.Bereich?

    /// Suche, Filter und Kriterien der Liste (Aenderung) bzw. die Rollposition (Rollen beendet, `oben`)
    func merkeMediathek(_ l: TitelListe, oben: String?? = nil, bereich: Oberflaeche.Bereich? = nil) {
        if let bereich { letzterBereich = bereich }
        guard erledigt || !automatisch else { return }
        var m = stand.mediathek ?? Stand.Mediathek()
        let vorher = m
        m.suche = l.suche
        m.filter = l.filter.rawValue
        m.bereich = letzterBereich?.rawValue
        m.genre = l.kriterien.genre
        m.jahrVon = l.kriterien.jahrVon
        m.jahrBis = l.kriterien.jahrBis
        m.sortierung = l.kriterien.sortierung
        let andereListe = (m.suche, m.filter, m.genre, m.jahrVon, m.jahrBis, m.sortierung)
            != (vorher.suche, vorher.filter, vorher.genre, vorher.jahrVon, vorher.jahrBis, vorher.sortierung)
        if andereListe {
            // Andere Liste: sie beginnt oben, die alte Kachel gilt nicht mehr. Auch wenn das Raster gerade ein Rollende
            // meldet (oben gesetzt): das kann noch zur alten Liste gehoeren (Rollen endet erst nach dem Wechsel, tvOS
            // behaelt den Fokus auf einer Kachel, die auch in der neuen Liste steht); das naechste Rollende merkt die
            // Stelle in der neuen Liste.
            m.oben = nil
        } else if let oben {
            m.oben = oben
        }
        guard m != stand.mediathek else { return }
        stand.mediathek = m
        schreibe()
    }

    func listeGeaendert() { listenWechsel += 1 }

    /// Rollphase des Rasters: true, wenn das Rollende gemerkt werden darf (kein Listenwechsel seit Beginn des Rollens)
    func rollphase(_ rollt: Bool, vorher: Bool) -> Bool {
        if rollt {
            if !vorher { rollBeginnWechsel = listenWechsel }
            return false
        }
        defer { rollBeginnWechsel = nil }
        if let b = rollBeginnWechsel, b != listenWechsel {
            Startargumente.log("WIEDERHERSTELLEN Rollende verworfen (begann vor dem Listenwechsel)")
            return false
        }
        return true
    }

    func rollenErledigt(_ ergebnis: String) {
        rollZiel = nil
        rollErgebnis = ergebnis
        Startargumente.log("WIEDERHERSTELLEN Rollposition \(ergebnis)")
    }

    private func schreibe() {
        stand.gespeichert = Date()
        stand.server = ServerSchluessel.aktiv
        // Kodieren und Schreiben nicht auf dem Hauptthread (alle 5 s waehrend der Wiedergabe; Lauf AL), der Reihe nach
        let s = stand, ziel = datei
        Self.schreiber.async {
            Ruckelprotokoll.geteilt.arbeit("wiederherstellung") {
                guard let d = try? JSONEncoder().encode(s) else { return }
                try? FileManager.default.createDirectory(at: ziel.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? d.write(to: ziel, options: .atomic)
            }
        }
    }

    // MARK: Start

    /// Beim Start: Pfad wiederherstellen und, bei unterbrochener Wiedergabe, die Karte zeigen. Einmal je Start.
    /// Gehoert der Stand zu einem anderen gekoppelten Server (Serverwahl), schaltet `umschalten` vorher dorthin
    /// (Stufe B; beim Start laeuft keine Wiedergabe, also ohne Rueckfrage); ist er nicht mehr gekoppelt, bleibt es beim
    /// eingetragenen ohne Wiederherstellung.
    func beimStart(_ oberflaeche: Oberflaeche, umschalten: ((String) async -> Bool)? = nil) async {
        guard !erledigt else { return }
        erledigt = true
        guard automatisch, Date().timeIntervalSince(stand.gespeichert) < Self.hoechstensAlt else { return }
        let gemerkt = stand
        if let s = gemerkt.server, let a = ServerSchluessel.aktiv, s != a {
            let etwas = gemerkt.wiedergabe.map(Self.unterbrochen) == true
                || gemerkt.pfad.contains { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }
            guard etwas else { return }
            guard let umschalten, await umschalten(s) else {
                Startargumente.log("WIEDERHERSTELLEN nicht: Stand gehoert zu \(s), eingetragen ist \(a)")
                return
            }
            umgeschaltet = s
            Startargumente.log("WIEDERHERSTELLEN wechselt zu \(s) (eingetragen war \(a))")
        }
        stand.pfad = gemerkt.pfad
        stand.wiedergabe = gemerkt.wiedergabe
        stand.mediathek = gemerkt.mediathek
        // Mediathek vor dem Pfad: die Liste laedt danach gleich mit Suche und Kriterien (eine Abfrage, nicht zwei)
        if let m = gemerkt.mediathek, !m.leer {
            let l = oberflaeche.titelListe
            l.suche = m.suche
            l.filter = TitelListe.Filter(rawValue: m.filter) ?? .alle
            // Bereich (ab Engine 51); aeltere Staende: Filme/Serien aus dem Filter, sonst das Raster, wenn es gerollt war
            oberflaeche.bereich = m.bereich.flatMap(Oberflaeche.Bereich.init(rawValue:))
                ?? (l.filter != .alle ? .zu(l.filter) : (m.oben != nil || !m.suche.isEmpty || l.kriterien.aktiv) ? .bibliothek : .start)
            l.kriterien = TitelListe.Kriterien(genre: m.genre, jahrVon: m.jahrVon, jahrBis: m.jahrBis, sortierung: m.sortierung)
            rollZiel = m.oben
            mediathekWiederhergestellt = m
            Startargumente.log("WIEDERHERSTELLEN Mediathek suche \"\(m.suche)\" filter \(m.filter) genre \(m.genre ?? "-") jahre "
                               + "\(m.jahrVon.map(String.init) ?? "-")-\(m.jahrBis.map(String.init) ?? "-") sortierung \(m.sortierung ?? "-") oben \(m.oben ?? "-")")
        }
        let ziele = gemerkt.pfad.compactMap(Self.ziel)
        if !ziele.isEmpty, oberflaeche.pfad.isEmpty || oberflaeche.pfad == [.mediathek] {
            oberflaeche.pfad = ziele.first == .mediathek ? ziele : [.mediathek] + ziele.filter { $0 != .server }
            wiederhergestellt = oberflaeche.pfad.map(\.name)
            Startargumente.log("WIEDERHERSTELLEN Pfad \(wiederhergestellt ?? [])")
        }
        if let w = gemerkt.wiedergabe, Self.unterbrochen(w) {
            karte = w
            Startargumente.log("WIEDERHERSTELLEN Karte \(w.titelID) bei \(Int(w.position)) s")
        }
    }

    /// Mitten drin: ab 5 s und vor 95 % der Dauer (dort gilt ein Titel als gesehen)
    nonisolated static func unterbrochen(_ w: Stand.Wiedergabe) -> Bool {
        w.position >= 5 && (w.dauer.map { w.position < $0 * 0.95 } ?? true)
    }

    nonisolated static func ziel(_ name: String) -> Oberflaeche.Ziel? {
        switch name {
        case "mediathek": return .mediathek
        case "server": return .server
        default:
            if name.hasPrefix("titel:") { return .titel(String(name.dropFirst(6))) }
            if name.hasPrefix("serie:") { return .serie(String(name.dropFirst(6))) }
            return nil
        }
    }

    func fortsetzen() async {
        guard let w = karte else { return }
        karte = nil
        await abspielen?(w)
    }

    func zurMediathek(_ oberflaeche: Oberflaeche) {
        karte = nil
        stand.wiedergabe = nil
        schreibe()
        if oberflaeche.pfad.first != .mediathek { oberflaeche.pfad = [.mediathek] }
    }

    func json() -> JSONWert {
        var o: [String: JSONWert] = ["automatisch": .bool(automatisch), "gespeichert_pfad": .liste(stand.pfad.map { .text($0) }),
                                     "wiederhergestellt": wiederhergestellt.map { .liste($0.map { .text($0) }) } ?? .null]
        o["gespeicherte_wiedergabe"] = stand.wiedergabe.map(Self.json) ?? .null
        o["server"] = stand.server.map { .text($0) } ?? .null
        o["umgeschaltet"] = umgeschaltet.map { .text($0) } ?? .null
        o["karte"] = karte.map(Self.json) ?? .null
        o["gespeicherte_mediathek"] = stand.mediathek.map(Self.json) ?? .null
        o["mediathek_wiederhergestellt"] = mediathekWiederhergestellt.map(Self.json) ?? .null
        o["roll_ziel"] = rollZiel.map { .text($0) } ?? .null
        o["roll_ergebnis"] = rollErgebnis.map { .text($0) } ?? .null
        o["sichtbar_oben"] = sichtbarOben.map { .text($0) } ?? .null
        o["sichtbare_kacheln"] = .ganz(sichtbareKacheln.count)
        return .objekt(o)
    }

    nonisolated static func json(_ m: Stand.Mediathek) -> JSONWert {
        ["suche": .text(m.suche), "filter": .text(m.filter), "genre": m.genre.map { .text($0) } ?? .null,
         "jahr_von": m.jahrVon.map { .ganz($0) } ?? .null, "jahr_bis": m.jahrBis.map { .ganz($0) } ?? .null,
         "sortierung": m.sortierung.map { .text($0) } ?? .null, "oben": m.oben.map { .text($0) } ?? .null]
    }

    nonisolated static func json(_ w: Stand.Wiedergabe) -> JSONWert {
        var o: [String: JSONWert] = ["titel_id": .text(w.titelID), "name": .text(w.name), "position": .zahl((w.position * 10).rounded() / 10),
                                     "zeit": .text(Zeit.text(w.position))]
        if let d = w.dateiID { o["datei_id"] = .text(d) }
        if let d = w.dauer { o["dauer"] = .zahl((d * 10).rounded() / 10) }
        return .objekt(o)
    }
}

/// Karte nach dem Neustart: "Weiterschauen bei 1:23:45?" mit Poster, Fortsetzen (Fokus) und Mediathek.
struct WiederherstellenKarte: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    let wiedergabe: Wiederherstellung.Stand.Wiedergabe
    @FocusState private var fokus: String?

    var body: some View {
        let w = oberflaeche.wiederherstellung
        VStack(spacing: 28) {
            PosterBild(titelID: wiedergabe.titelID, name: wiedergabe.name)
                .frame(width: 220)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            Text("Weiterschauen bei \(Zeit.text(wiedergabe.position))?")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .kennung("wiederherstellen_frage")
            Text(wiedergabe.name).foregroundStyle(.nebentext).multilineTextAlignment(.center)
            VStack(spacing: 16) {
                Button { Task { await w.fortsetzen() } } label: { Label("Fortsetzen", systemImage: "play.fill").frame(minWidth: 320) }
                    .focused($fokus, equals: "fortsetzen")
                    .kennung("wiederherstellen_fortsetzen")
                Button { w.zurMediathek(oberflaeche) } label: { Text("Mediathek").frame(minWidth: 320) }
                    .focused($fokus, equals: "mediathek")
                    .kennung("wiederherstellen_mediathek")
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .kennung("wiederherstellen")
        .defaultFocus($fokus, "fortsetzen")
        .onAppear { fokus = "fortsetzen" }
        #if os(tvOS)
        .onExitCommand { w.zurMediathek(oberflaeche) }
        #endif
    }
}

private struct WiederherstellenZeigen: ViewModifier {
    @Environment(Oberflaeche.self) private var oberflaeche
    let aktiv: Bool

    func body(content: Content) -> some View {
        let w = oberflaeche.wiederherstellung
        let offen = Binding(get: { aktiv && w.karte != nil }, set: { if !$0, w.karte != nil { w.zurMediathek(oberflaeche) } })
        #if os(macOS)
        content.sheet(isPresented: offen) { karte.frame(minWidth: 560, minHeight: 520) }
        #else
        content.fullScreenCover(isPresented: offen) { karte }
        #endif
    }

    @ViewBuilder private var karte: some View {
        if let k = oberflaeche.wiederherstellung.karte { WiederherstellenKarte(wiedergabe: k) }
    }
}

extension View {
    func wiederherstellenKarte(aktiv: Bool) -> some View { modifier(WiederherstellenZeigen(aktiv: aktiv)) }
}
