import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Automatisch weiter zur naechsten Folge: Beim Start einer Folge sucht die App die Folge danach (GET /titel/{id},
// GET /serien/{id}/folgen). Endet die Wiedergabe, erscheint die Karte "Naechste Folge in 10 s" mit Poster, "Jetzt
// abspielen" (Fokus) und "Abbrechen"; nach 10 s startet die Folge von selbst. Nicht nach der letzten Folge einer
// Staffel oder der Serie (dort ist eine Pause gewollt), nicht bei Filmen, nicht wenn die Altersfreigabe die Folge
// ausblendet, und nicht, wenn die Einstellung "Naechste Folge automatisch" aus ist.

@Observable @MainActor
final class NaechsteFolge {
    static let wartezeit: TimeInterval = 10

    /// Folge nach der laufenden (nil: keine, siehe `grund`)
    private(set) var kandidat: TitelKurz?
    /// Warum es keinen Kandidaten gibt: film, letzte_der_staffel, letzte_der_serie, ausgeblendet, unbekannt
    private(set) var grund: String?
    /// Titel, fuer den `kandidat` ermittelt wurde
    private(set) var fuer: String?
    /// Sichtbare Karte (am Ende der Wiedergabe)
    private(set) var karte: TitelKurz?
    /// Zeitpunkt, zu dem die Karte von selbst startet
    private(set) var startetUm: Date?
    /// Zuletzt abgebrochen (fuer ansicht_lesen und Tests)
    private(set) var abgebrochen = false

    @ObservationIgnored var abspielen: ((TitelKurz) async -> Void)?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var abfrage = 0

    /// Kandidat fuer den laufenden Titel suchen (beim Start jeder Wiedergabe)
    func ermittle(_ titelID: String?, server: ServerVerbindung, freigabe: Altersfreigabe) async {
        abfrage += 1
        let nr = abfrage
        guard let titelID else { kandidat = nil; grund = nil; fuer = nil; return }
        guard titelID != fuer else { return }
        fuer = titelID
        kandidat = nil
        grund = nil
        guard let t = try? await server.titel(titelID) else { if nr == abfrage { grund = "unbekannt" }; return }
        guard t.art == .folge, let bezug = t.identitaet.serie else { if nr == abfrage { grund = "film" }; return }
        guard let folgen = try? await server.folgen(serie: Serie.schluessel(bezug)), nr == abfrage else {
            if nr == abfrage { grund = "unbekannt" }
            return
        }
        let r = Self.naechste(nach: titelID, staffel: bezug.staffel, folge: bezug.folge, in: folgen)
        if let f = r.folge, !freigabe.sichtbar(f.id) {
            grund = "ausgeblendet"
        } else {
            kandidat = r.folge
            grund = r.grund
        }
    }

    /// Reine Logik (Selbsttest): die Folge direkt danach in derselben Staffel
    nonisolated static func naechste(nach id: String, staffel: Int, folge: Int, in folgen: [TitelKurz]) -> (folge: TitelKurz?, grund: String?) {
        let sortiert = folgen.filter { $0.serie != nil }
            .sorted { ($0.serie!.staffel, $0.serie!.folge) < ($1.serie!.staffel, $1.serie!.folge) }
        let danach = sortiert.first { s in
            guard let b = s.serie, s.id != id else { return false }
            return (b.staffel, b.folge) > (staffel, folge)
        }
        guard let danach else { return (nil, "letzte_der_serie") }
        guard danach.serie?.staffel == staffel else { return (nil, "letzte_der_staffel") }
        return (danach, nil)
    }

    /// Wiedergabe zu Ende: Karte zeigen und herunterzaehlen
    func beiEnde(an: Bool) {
        guard an, let k = kandidat, karte == nil else { return }
        karte = k
        abgebrochen = false
        startetUm = Date().addingTimeInterval(Self.wartezeit)
        countdown?.cancel()
        countdown = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.wartezeit))
            guard !Task.isCancelled else { return }
            // Nicht sich selbst abbrechen: jetzt() cancelt `countdown`, das waere dieser Task samt der Netzanfragen
            self?.countdown = nil
            await self?.jetzt()
        }
    }

    func jetzt() async {
        countdown?.cancel()
        countdown = nil
        guard let f = karte else { return }
        karte = nil
        startetUm = nil
        await abspielen?(f)
    }

    func abbrechen() {
        countdown?.cancel()
        countdown = nil
        if karte != nil { abgebrochen = true }
        karte = nil
        startetUm = nil
    }

    /// Karte weg, ohne als Abbruch zu zaehlen (neue Wiedergabe, Player geschlossen)
    func verwerfen() {
        countdown?.cancel()
        countdown = nil
        karte = nil
        startetUm = nil
    }

    func rest(_ jetzt: Date = Date()) -> Int? {
        startetUm.map { max(0, Int(($0.timeIntervalSince(jetzt)).rounded(.up))) }
    }

    static func name(_ f: TitelKurz) -> String {
        f.serie.map { "\(Serie.kurz($0)) · \($0.folgentitel ?? f.titel)" } ?? f.titel
    }

    func json(an: Bool) -> JSONWert {
        var o: [String: JSONWert] = ["an": .bool(an), "titel_id": fuer.map { .text($0) } ?? .null,
                                     "grund": grund.map { .text($0) } ?? .null, "abgebrochen": .bool(abgebrochen),
                                     "wartezeit_s": .ganz(Int(Self.wartezeit))]
        o["kandidat"] = kandidat.map { k in .objekt(["titel_id": .text(k.id), "name": .text(Self.name(k))]) } ?? .null
        o["karte"] = karte.map { k in .objekt(["titel_id": .text(k.id), "name": .text(Self.name(k)), "rest_s": .ganz(rest() ?? 0)]) } ?? .null
        return .objekt(o)
    }
}

/// Karte am Ende einer Folge: Poster, "Naechste Folge in 7 s", Name, "Jetzt abspielen" (Fokus), "Abbrechen".
struct NaechsteFolgeKarte: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    let folge: TitelKurz
    @FocusState private var fokus: String?

    #if os(tvOS)
    static let posterBreite: CGFloat = 200
    #else
    static let posterBreite: CGFloat = 90
    #endif

    var body: some View {
        let n = oberflaeche.naechsteFolge
        HStack(alignment: .top, spacing: 24) {
            PosterBild(titelID: PosterLager.kennung(folge), name: folge.titel, jahr: folge.jahr, ersatz: folge.serie.map(Serie.schluessel))
                .frame(width: Self.posterBreite)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                TimelineView(.periodic(from: .now, by: 1)) { kontext in
                    Text("Nächste Folge in \(n.rest(kontext.date) ?? 0) s")
                        .font(.headline)
                        .monospacedDigit()
                }
                .kennung("naechste_folge_rest")
                Text(NaechsteFolge.name(folge)).font(.title3).lineLimit(2)
                if let s = folge.serie { Text(s.titel).foregroundStyle(.nebentext) }
                HStack(spacing: 16) {
                    Button { Task { await n.jetzt() } } label: { Label("Jetzt abspielen", systemImage: "play.fill") }
                        .focused($fokus, equals: "jetzt")
                        .kennung("naechste_folge_jetzt")
                    Button("Abbrechen") { n.abbrechen() }
                        .focused($fokus, equals: "abbrechen")
                        .kennung("naechste_folge_abbrechen")
                }
            }
        }
        .padding(28)
        // Fast deckend: ueber einem bunten letzten Bild bliebe Material zu durchsichtig fuer 4,5:1
        .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .kennung("naechste_folge")
        #if os(tvOS)
        .focusSection()
        #endif
        .onAppear {
            Task {
                // Mehrmals: die Bedienleiste erscheint mit dem Ende und nimmt sonst den Fokus
                for ms in [100, 400, 800] {
                    try? await Task.sleep(for: .milliseconds(ms))
                    if fokus == nil { fokus = "jetzt" }
                }
            }
        }
    }
}
