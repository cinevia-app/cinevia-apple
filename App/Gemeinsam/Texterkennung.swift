import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Erkannte Untertitel (Server ab ad55d70, Server-Sitzung 46, docs/umwandler.md 11 im Server-Repo): Der Umwandler liest
// eine Bildspur (PGS, VobSub) einer Datei mit tesseract und liefert WebVTT; der Server legt es als
// `<datei>.<sprache>.ocr.vtt` neben die Datei, wo es wie jede Untertiteldatei als Spur ab 10001 erscheint
// (UntertitelDateien.swift). Die App
// - bietet in der Detailseite je Bildspur einer Datei (nicht eines Abbilds) "Untertitel erkennen" an (Recht `pflegen`,
//   `POST /auftraege` mit `art untertitel_erkennen`, `parameter.spur`), zeigt Platz, Fortschritt, Restzeit, Fehler mit
//   Code und, wenn dem Umwandler tesseract fehlt, was zu tun ist;
// - kennzeichnet erkannte Spuren am Dateinamen (`ocr`, `ocr-2` …; der Server hat dafuer kein eigenes Feld) als
//   "erkannt" in Detailseite, Spurwahl, HUD und Steuerung.
// Pi-schonend: die Liste der Untertiteldateien (`GET /dateien/{id}/untertitel`) holt die Detailseite nur fuer Dateien
// mit Bildspur und nur mit `pflegen`, einmal je Seite und nach einem fertigen Auftrag.

enum Texterkennung {
    static let bildformate: Set<UntertitelFormat> = [.pgs, .vobsub]

    /// Abbild oder Disc-Ordner: dafuer nimmt der Server keinen Auftrag an (`untertitel_erkennen_nur_datei`)
    static func istAbbild(_ d: Datei) -> Bool {
        [DateiArt.iso, .img, .bdmvOrdner, .videoTsOrdner].contains(d.art) || [Container.iso, .img].contains(d.technik.container)
            || d.technik.playlist != nil
    }

    /// Bildspuren der Fassung, fuer die die App das Erkennen anbietet (keine Untertiteldateien, keine Abbilder)
    static func bildspuren(_ d: Datei) -> [UntertitelSpur] {
        guard !istAbbild(d) else { return [] }
        return (d.technik.untertitel ?? []).filter { bildformate.contains($0.format) && $0.spur < UntertitelDateienVomServer.ersteSpur }
    }

    /// Vom Server erkannte Untertiteldatei: `Film (2001).de.ocr.vtt`, `Film.ocr-2.vtt`
    static func istErkannt(datei: String?) -> Bool {
        guard let d = datei?.lowercased() else { return false }
        return d.range(of: #"(^|\.)ocr(-[0-9])?\.vtt$"#, options: .regularExpression) != nil
    }

    /// Erkannte Spuren einer Liste (`GET /dateien/{id}/untertitel`)
    static func erkannte(_ liste: [UntertitelSpur]) -> [UntertitelSpur] {
        liste.filter { UntertitelDateienVomServer.istDatei($0) && istErkannt(datei: $0.datei) }
    }

    /// Erkannte Spur zu dieser Bildspur: gleiche Sprache (der Server nennt die Bildspur nicht, Abweichung vom Entwurf)
    static func ergebnis(fuer bild: UntertitelSpur, in erkannte: [UntertitelSpur]) -> UntertitelSpur? {
        let a = bild.sprache ?? "und"
        return erkannte.first { e in (e.sprache ?? "und") == a || Sprachcode.gleich(e.sprache, a) }
    }

    static func spur(_ a: Auftrag) -> Int? {
        a.parameter?["spur"]?.ganz ?? a.parameter?["spur"]?.zahl.map { Int($0) }
    }

    /// Juengster Auftrag fuer diese Bildspur: offene vor beendeten
    static func auftrag(_ liste: [Auftrag], datei: String, spur s: Int) -> Auftrag? {
        let passend = liste.filter { $0.art == .untertitelErkennen && $0.dateiId == datei && spur($0) == s }
        return passend.first { $0.status == .wartet || $0.status == .laeuft } ?? passend.first
    }

    /// Kein Umwandler kann die Art, und einem fehlt tesseract (`fehlt: ["tesseract"]` in der Uebersicht)
    static func fehltTesseract(_ umwandler: [Umwandlerstand]?) -> Bool {
        guard let l = umwandler, !l.isEmpty else { return false }
        return !l.contains { $0.arten.contains(.untertitelErkennen) } && l.contains { ($0.fehlt ?? []).contains("tesseract") }
    }

    static var tesseractHinweis: String {
        String(localized: "Der Umwandler des Servers kann keine Untertitel erkennen: tesseract fehlt. Nächster Schritt: tesseract auf dem Rechner des Umwandlers installieren (etwa „apt install tesseract-ocr tesseract-ocr-deu“). Der Auftrag wartet und beginnt danach von selbst.")
    }

    /// "Deutsch · VobSub · Spur 3"
    static func name(_ s: UntertitelSpur) -> String {
        [Sprachname.text(s.sprache ?? "und"), s.format == .pgs ? "PGS" : "VobSub", String(localized: "Spur \(s.spur)")].joined(separator: " · ")
    }

    /// Text unter der Spur: Stand des Auftrags oder das Ergebnis
    static func stand(_ a: Auftrag?, ergebnis: UntertitelSpur?) -> String? {
        if let e = ergebnis, a == nil || a?.status == .fertig {
            return String(localized: "Erkannt: als Untertitel „\(Sprachname.text(e.sprache ?? "und")) (erkannt)“ wählbar (Spur \(e.spur))")
        }
        guard let a, a.status != .abgebrochen else { return nil }
        if a.status == .fertig { return String(localized: "Erkannt; die Spur erscheint nach dem nächsten Einlesen.") }
        return AuftragText.stand(a)
    }
}

/// Erkannte Untertitel je Datei (aus `GET /dateien/{id}/untertitel`), fuer die Detailseite
@Observable @MainActor
final class ErkannteLager {
    private(set) var je: [String: [UntertitelSpur]] = [:]
    @ObservationIgnored private var geholt: [String: Date] = [:]

    func erkannte(_ datei: String) -> [UntertitelSpur] { je[datei] ?? [] }

    /// Einmal je Datei und Minute (Seite neu geoeffnet), mit `neu` sofort (Auftrag fertig)
    func lade(_ datei: String, server: ServerVerbindung, neu: Bool = false) async {
        if !neu, let g = geholt[datei], Date().timeIntervalSince(g) < 60 { return }
        geholt[datei] = Date()
        guard let l = await server.untertitelSpuren(datei: datei) else { return }
        je[datei] = Texterkennung.erkannte(l)
    }
}

extension AuftragsLager {
    /// POST /auftraege mit `art untertitel_erkennen` (Recht `pflegen`). Ist schon einer fuer die Spur offen, liefert der
    /// Server ihn (200, kein zweiter); die Karte zeigt dann denselben.
    @discardableResult
    func erkennen(datei: String, titel: String?, spur: Int, sprache: String?, server: ServerVerbindung) async throws -> Auftrag {
        var p: [String: JSONWert] = ["spur": .ganz(spur)]
        if let sprache, !sprache.isEmpty, sprache != "und" { p["sprache"] = .text(sprache) }
        do {
            return try await anlegen(AuftragAnlage(art: .untertitelErkennen, titelId: nil, dateiId: datei, parameter: p), server: server)
        } catch let f as SteuerFehler where f.status == 403 {
            throw SteuerFehler(f.code, f.meldung, status: 403, serverMeldung: f.serverMeldung,
                               anzeige: String(localized: "Untertitel erkennen braucht das Recht pflegen."))
        }
    }
}

/// Abschnitt in der Fassung: je Bildspur "Untertitel erkennen" mit Stand. Kennungen wie in ansicht_lesen:
/// `erkennen:<datei>:<spur>` (Knopf), `erkennen_stand:<datei>:<spur>`, `erkennen_fortschritt:<datei>:<spur>`,
/// `erkennen_code:<datei>:<spur>`, `erkennen_hinweis:<datei>:<spur>` (tesseract fehlt), `erkennen_fehler:<datei>:<spur>`.
struct ErkennenTeil: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let datei: Datei
    let titel: String?
    let fokus: FocusState<String?>.Binding
    @State private var arbeitet: Int?
    @State private var fehler: [Int: String] = [:]

    var body: some View {
        let spuren = Texterkennung.bildspuren(datei)
        if !spuren.isEmpty, server.darfPflegen == true {
            let lager = oberflaeche.auftraege
            let erkannte = oberflaeche.erkannte.erkannte(datei.id)
            ForEach(spuren, id: \.spur) { s in
                let a = Texterkennung.auftrag(lager.liste, datei: datei.id, spur: s.spur)
                let e = Texterkennung.ergebnis(fuer: s, in: erkannte)
                let offen = a.map { $0.status == .wartet || $0.status == .laeuft } ?? false
                VStack(alignment: .leading, spacing: 4) {
                    if !offen && e == nil && a?.status != .fertig {
                        Button {
                            anlegen(s)
                        } label: {
                            Label(a?.status == .fehler ? String(localized: "Untertitel erneut erkennen: \(Texterkennung.name(s))")
                                  : String(localized: "Untertitel erkennen: \(Texterkennung.name(s))"), systemImage: "text.viewfinder")
                        }
                        .disabled(arbeitet != nil)
                        .steuerbar("erkennen:\(datei.id):\(s.spur)", fokus: fokus)
                    } else {
                        Label(Texterkennung.name(s), systemImage: "text.viewfinder").foregroundStyle(.nebentext)
                    }
                    if let t = Texterkennung.stand(a, ergebnis: e) {
                        Text(t).font(.caption).foregroundStyle(a?.status == .fehler ? Color.fehler : Color.nebentext)
                            .kennung("erkennen_stand:\(datei.id):\(s.spur)")
                    }
                    if let a, a.status == .laeuft, let f = a.fortschritt {
                        ProgressView(value: min(max(f, 0), 1))
                            .accessibilityLabel(Text("Fortschritt der Texterkennung"))
                            .accessibilityValue(Text(AuftragText.prozent(f)))
                            .kennung("erkennen_fortschritt:\(datei.id):\(s.spur)")
                    }
                    if let a, a.status == .fehler, let c = a.meldungCode {
                        Text("Code: \(c)").font(.caption2).foregroundStyle(.nebentext)
                            .kennung("erkennen_code:\(datei.id):\(s.spur)")
                    }
                    if let a, a.status == .wartet, Texterkennung.fehltTesseract(oberflaeche.umwandler.uebersicht?.umwandler) {
                        Text(Texterkennung.tesseractHinweis).font(.caption).foregroundStyle(Color.warnung)
                            .kennung("erkennen_hinweis:\(datei.id):\(s.spur)")
                    }
                    if let f = fehler[s.spur] {
                        Text(f).font(.caption).foregroundStyle(Color.fehler).kennung("erkennen_fehler:\(datei.id):\(s.spur)")
                    }
                }
            }
        }
    }

    private func anlegen(_ s: UntertitelSpur) {
        arbeitet = s.spur
        Task {
            defer { arbeitet = nil }
            do {
                try await oberflaeche.auftraege.erkennen(datei: datei.id, titel: titel, spur: s.spur, sprache: s.sprache, server: server)
                fehler[s.spur] = nil
            } catch {
                fehler[s.spur] = Fehlertext.anzeige(error)
            }
        }
    }
}

/// Beobachtet die Erkennen-Auftraege einer Datei fuer die Titelseite (siehe `laufen`)
@MainActor
struct ErkennenBeobachter {
    let datei: Datei
    let server: ServerVerbindung
    let oberflaeche: Oberflaeche

    /// Erkannte Spuren einmal holen; solange ein Auftrag dieser Datei offen ist, alle 5 s nachfragen (Uebersicht fuer
    /// "tesseract fehlt" hoechstens alle 30 s); wird einer fertig, die Liste der Untertitel neu holen. Die Aufgabe haengt
    /// nur an der Datei: haengte sie am Stand der Auftraege, brache sie ihr eigenes Nachladen ab. Sie laeuft auf Ebene der
    /// Titelseite (`TitelAnsicht`), nicht im Abschnitt: der ist auf dem iPhone eine Zeile der List und erscheint erst beim
    /// Hinrollen, die Steuerung (`ansicht_lesen`) liest den Stand aber auch ohne (Vollstaendigkeitslauf, Engine 30).
    func laufen() async {
        let lager = oberflaeche.auftraege
        await oberflaeche.erkannte.lade(datei.id, server: server)
        if lager.stand == .unbekannt { await lager.lade(server) }
        // Wurde ein Auftrag fertig, ohne dass diese Seite ihn offen sah (Seite zu, oder angelegt ueber die Steuerung oder
        // ein anderes Geraet), fehlt seine Spur in der gemerkten Liste (einmal je Minute): dann gleich neu holen, statt
        // "erscheint nach dem naechsten Einlesen" zu zeigen; je Auftrag einmal (Vollstaendigkeitslauf, Engine 30)
        var nachgeholt = Set<String>()
        func nachholen() async {
            let fehlen = fertigOhneSpur().filter { !nachgeholt.contains($0) }
            guard !fehlen.isEmpty else { return }
            nachgeholt.formUnion(fehlen)
            await oberflaeche.erkannte.lade(datei.id, server: server, neu: true)
        }
        await nachholen()
        var offen = Set(offeneIDs())
        while !Task.isCancelled {
            // Nichts offen: nur lokal nachsehen (Knopf oder Steuerung legt einen an), keine Anfrage
            if offen.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                await nachholen()
                offen = Set(offeneIDs())
                continue
            }
            if lager.liste.contains(where: { offen.contains($0.id) && $0.status == .wartet }) {
                await oberflaeche.umwandler.ladeUebersichtWennAlt(server)
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await lager.lade(server)
            let jetzt = Set(offeneIDs())
            if !offen.subtracting(jetzt).isEmpty {
                await oberflaeche.erkannte.lade(datei.id, server: server, neu: true)
                Startargumente.log("ERKENNEN \(datei.id): fertig \(offen.subtracting(jetzt).sorted()), erkannt "
                                   + oberflaeche.erkannte.erkannte(datei.id).map { "\($0.spur) \($0.datei ?? "")" }.joined(separator: ", "))
            }
            offen = jetzt
        }
    }

    /// Fertige Erkennen-Auftraege dieser Datei, deren Spur die gemerkte Liste noch nicht kennt
    private func fertigOhneSpur() -> [String] {
        let erkannt = oberflaeche.erkannte.erkannte(datei.id)
        return Texterkennung.bildspuren(datei).compactMap { s in
            guard let a = Texterkennung.auftrag(oberflaeche.auftraege.liste, datei: datei.id, spur: s.spur), a.status == .fertig,
                  Texterkennung.ergebnis(fuer: s, in: erkannt) == nil else { return nil }
            return a.id
        }
    }

    private func offeneIDs() -> [String] {
        oberflaeche.auftraege.liste.filter { $0.art == .untertitelErkennen && $0.dateiId == datei.id && ($0.status == .wartet || $0.status == .laeuft) }
            .map(\.id)
    }
}
