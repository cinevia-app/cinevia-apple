import CryptoKit
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Altersfreigabe (Jugendschutz): hoechste FSK-Stufe, die die App zeigt, mit PIN-Schutz der Einstellung.
//
// Entscheidung: Titel ueber der Grenze werden in Listen AUSGEBLENDET (Mediathek, Suche, Genres, Serien, Weiterschauen,
// Top Shelf) und, wenn sie doch direkt geoeffnet werden (Deep Link, Steuerung, Befehl ueber den Server), GESPERRT
// (Detailseite ohne Fassungen, Abspielen abgelehnt; mit der PIN fuer diesen Start freizugeben). Ausblenden, weil
// Kinder sonst Poster und Titel sehen, die selbst nicht fuer sie gedacht sind, und weil eine Wand gesperrter Kacheln
// die Mediathek fuer Kinder unbrauchbar macht. Sperren dahinter, weil es Wege an der Liste vorbei gibt.
//
// Welche Titel welche FSK haben, sagt der Server: `GET /titel?fsk=18` (alle mit bekannter FSK) und `?fsk=<grenze>`
// (bis zur Grenze); Folgen erben die FSK der Serie. Server ohne Metadaten (kein `GET /genres`) wuerden `fsk=`
// uebergehen und alles liefern; dort gilt jeder Titel als "ohne FSK". Bis die Mengen geladen sind, ist nichts frei.
// Die Detailseite urteilt nach `metadaten.fsk` des Titels selbst.

@Observable @MainActor
final class Altersfreigabe {
    enum Urteil: String {
        case frei
        case ueberGrenze = "ueber_grenze"
        case ohneFSK = "ohne_fsk"
        /// Mengen vom Server noch nicht geladen
        case unbekannt
    }

    static let stufen = [0, 6, 12, 16, 18]
    static let pinLaenge = 4...8

    /// Hoechste Stufe; nil = aus
    private(set) var stufe: Int?
    /// Altersfreigabe des aktiven Profils am Server (filtert und sperrt der Server: 403 altersfreigabe). Hier nur zum
    /// Erklaeren; die eigene Stufe des Geraets gilt zusaetzlich, die strengere gewinnt.
    private(set) var profilGrenze: Int?
    private(set) var profilName: String?
    private(set) var profilOhneFSK = false
    /// Titel ohne bekannte FSK zeigen (Standard: ausblenden)
    private(set) var ohneFSKZeigen: Bool
    private(set) var pinGesetzt: Bool
    /// Titel mit bekannter FSK (`fsk=18`) und bis zur Grenze (`fsk=<stufe>`)
    private(set) var mitFSK: Set<String> = []
    private(set) var erlaubt: Set<String> = []
    /// Server kennt Metadaten und `fsk=` (nil: noch nicht gefragt)
    private(set) var metadaten: Bool?
    /// Stufe, fuer die die Mengen gelten
    private(set) var geladenFuer: Int?
    private(set) var geladenAm: Date?
    private(set) var meldung: String?
    /// Mit der PIN fuer diesen Start freigegebene Titel
    private(set) var entsperrt: Set<String> = []
    /// Fehlversuche in Folge; ab 5 wartet die Eingabe (60 s, dann doppelt so lang)
    private(set) var fehlversuche = 0
    private(set) var gesperrtBis: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let ablage: any GeheimAblage
    @ObservationIgnored private var laden: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Startargumente (-app.altersfreigabe 12) kommen als Text, gespeicherte Werte als Zahl
        let s = defaults.object(forKey: "app.altersfreigabe") as? Int ?? defaults.string(forKey: "app.altersfreigabe").flatMap { Int($0) }
        stufe = s.flatMap { Self.stufen.contains($0) ? $0 : nil }
        ohneFSKZeigen = defaults.bool(forKey: "app.altersfreigabe_ohne_fsk")
        #if DEBUG || TESTBETRIEB
        // UI-Tests: bekannte PIN nur im Speicher (der Schluesselbund bleibt unberuehrt)
        if let p = Startargumente.wert("-altersfreigabe-pin") {
            let a = SpeicherAblage()
            a.schreibe(Self.verschluesselt(p))
            ablage = a
        } else {
            ablage = SchluesselbundAblage(dienst: (Bundle.main.bundleIdentifier ?? "app") + ".altersfreigabe", konto: "pin")
        }
        #else
        ablage = SchluesselbundAblage(dienst: (Bundle.main.bundleIdentifier ?? "app") + ".altersfreigabe", konto: "pin")
        #endif
        if case .gefunden = ablage.lies() { pinGesetzt = true } else { pinGesetzt = false }
        // Grenze ohne PIN (etwa nach dem Loeschen des Schluesselbunds) laesst sich nicht mehr aendern: dann aus
        if stufe != nil, !pinGesetzt { stufe = nil; defaults.removeObject(forKey: "app.altersfreigabe") }
        Self.geteilt = self
    }

    var aktiv: Bool { stufe != nil }

    /// Die der Oberflaeche (fuer Wege ohne sie: Abspielen ueber Steuerung und Server-Weg)
    static weak var geteilt: Altersfreigabe?

    /// Vor jedem Abspielen eines Server-Titels: gesperrt wirft `altersfreigabe` (403). Holt den Titel (eine Anfrage,
    /// nur mit Grenze).
    static func pruefeAbspielen(_ titel: String, server: ServerVerbindung) async throws {
        guard let f = geteilt else { return }
        // Grenze des Profils: der Server sperrt GET /titel/{id} (403 altersfreigabe, kommt als Fehler hier an); dazu
        // dieselbe Regel hier, falls ein Server nur die Listen filtert (Beispielserver: Stream nicht gesperrt)
        if let g = f.profilGrenze {
            let t = try await server.titel(titel)
            let frei = t.metadaten?.fsk.map { $0 <= g } ?? f.profilOhneFSK
            guard frei else {
                let text = ServerMeldung.text(Meldung("altersfreigabe", ["profil": .text(f.profilName ?? "")]))
                throw SteuerFehler("altersfreigabe", "Fuer das Profil \(f.profilName ?? "-") gesperrt (Altersfreigabe).", status: 403, anzeige: text)
            }
        }
        guard f.aktiv, !f.entsperrt.contains(titel) else { return }
        let t = try await server.titel(titel)
        let u = f.urteil(t)
        guard f.zeigt(u) else {
            throw SteuerFehler("altersfreigabe", "Gesperrt durch die Altersfreigabe: \(f.grund(u, fsk: t.metadaten?.fsk))", status: 403)
        }
    }

    // MARK: Urteil

    /// Nach den Mengen des Servers (Listen)
    func urteil(_ id: String) -> Urteil {
        guard let s = stufe, !entsperrt.contains(id) else { return .frei }
        if metadaten == false { return .ohneFSK }
        guard metadaten == true, geladenFuer == s else { return .unbekannt }
        if erlaubt.contains(id) { return .frei }
        return mitFSK.contains(id) ? .ueberGrenze : .ohneFSK
    }

    /// Nach den Metadaten des Titels selbst (Detailseite, Abspielen)
    func urteil(_ t: Titel) -> Urteil {
        guard let s = stufe, !entsperrt.contains(t.id) else { return .frei }
        guard let f = t.metadaten?.fsk else { return .ohneFSK }
        return f <= s ? .frei : .ueberGrenze
    }

    func zeigt(_ u: Urteil) -> Bool {
        switch u {
        case .frei: true
        case .ohneFSK: ohneFSKZeigen
        case .ueberGrenze, .unbekannt: false
        }
    }

    func sichtbar(_ id: String) -> Bool { zeigt(urteil(id)) }

    /// Eintrag der Mediathek: Titel nach seiner ID, Serie nach einer ihrer Folgen (sie erben die FSK der Serie)
    func sichtbar(_ e: MediathekEintrag) -> Bool {
        guard aktiv else { return true }
        switch e {
        case .titel(let t): return sichtbar(t.id)
        case .serie(let s):
            let folgen = s.folgen.map(\.id) + [s.server?.ersteFolge.id].compactMap { $0 }
            return folgen.contains { sichtbar($0) }
        }
    }

    /// Text fuer gesperrte Titel ("FSK 16 – erlaubt bis FSK 12")
    func grund(_ u: Urteil, fsk: Int?) -> String {
        let grenze = stufe.map(MetadatenZeilen.fskText) ?? ""
        switch u {
        case .ueberGrenze: return String(localized: "\(fsk.map(MetadatenZeilen.fskText) ?? String(localized: "Über der Grenze")) – erlaubt bis \(grenze)")
        case .ohneFSK: return String(localized: "Ohne Altersfreigabe – erlaubt bis \(grenze)")
        default: return ""
        }
    }

    // MARK: Mengen vom Server

    /// Mengen laden, wenn eine Grenze gilt und sie fehlen oder aelter als 10 Minuten sind
    func ladeWennNoetig(_ server: ServerVerbindung) async {
        guard let s = stufe else { return }
        if geladenFuer == s, let a = geladenAm, Date().timeIntervalSince(a) < 600 { return }
        await lade(server)
    }

    func lade(_ server: ServerVerbindung) async {
        if let l = laden { await l.value; return }
        let t = Task { @MainActor in
            defer { self.laden = nil }
            guard let s = self.stufe, server.gekoppelt else { return }
            do {
                // Metadaten am Server? Ohne GET /genres kennt er fsk= nicht und wuerde alles liefern.
                do { _ = try await server.genres(); self.metadaten = true } catch let f as SteuerFehler where f.status == 404 {
                    self.metadaten = false; self.geladenFuer = s; self.geladenAm = Date(); self.meldung = nil; return
                }
                let alle = try await Self.ids(server, fsk: 18)
                let bis = s >= 18 ? alle : try await Self.ids(server, fsk: s)
                guard self.stufe == s else { return }
                self.mitFSK = alle
                self.erlaubt = bis
                self.geladenFuer = s
                self.geladenAm = Date()
                self.meldung = nil
                if Startargumente.diagnose || Startargumente.gesetzt("-steuerung-port") {
                    Startargumente.log("ALTERSFREIGABE bis \(s): \(bis.count) frei, \(alle.count) mit FSK")
                }
            } catch {
                self.meldung = Fehlertext.anzeige(error)
            }
        }
        laden = t
        await t.value
    }

    private static func ids(_ server: ServerVerbindung, fsk: Int) async throws -> Set<String> {
        var ids: Set<String> = [], nach: Cursor?
        for _ in 0..<40 {
            let s = try await server.titelSeite(suche: "", nach: nach, grenze: 500, fsk: fsk)
            ids.formUnion(s.eintraege.map(\.id))
            guard let w = s.weiter else { break }
            nach = w
        }
        return ids
    }

    // MARK: PIN und Einstellung

    static func verschluesselt(_ pin: String, salz: Data? = nil) -> Data {
        let s = salz ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let h = SHA256.hash(data: s + Data(pin.utf8))
        return Data((s.base64EncodedString() + ":" + Data(h).base64EncodedString()).utf8)
    }

    /// PIN pruefen (mit Wartezeit nach Fehlversuchen). Wirft `pin_gesperrt` (429) oder `pin_falsch` (403).
    func pruefePin(_ pin: String?) throws {
        if let b = gesperrtBis, b > Date() {
            throw SteuerFehler("pin_gesperrt", "Zu viele falsche PINs; noch \(Int(b.timeIntervalSinceNow.rounded(.up))) s warten.", status: 429)
        }
        guard case .gefunden(let d) = ablage.lies() else { return }
        let teile = String(decoding: d, as: UTF8.self).split(separator: ":").map(String.init)
        guard let pin, teile.count == 2, let salz = Data(base64Encoded: teile[0]),
              Self.verschluesselt(pin, salz: salz) == d else {
            fehlversuche += 1
            if fehlversuche >= 5 { gesperrtBis = Date().addingTimeInterval(60 * pow(2, Double(fehlversuche - 5))) }
            throw SteuerFehler("pin_falsch", pin == nil ? "PIN fehlt." : "PIN falsch.", status: 403)
        }
        fehlversuche = 0
        gesperrtBis = nil
    }

    /// Einstellung aendern. Mit gesetzter PIN nur mit ihr; die erste Grenze braucht eine neue PIN (4 bis 8 Ziffern).
    /// `aus` loescht auch die PIN.
    func setze(pin: String?, stufe neu: Int?, aus: Bool = false, ohneFSKZeigen zeigen: Bool?, neuePin: String?) throws {
        if pinGesetzt { try pruefePin(pin) }
        if let n = neu, !Self.stufen.contains(n) {
            throw SteuerFehler("ungueltige_anfrage", "stufe: 0, 6, 12, 16 oder 18.", status: 400)
        }
        if let p = neuePin, !(Self.pinLaenge.contains(p.count) && p.allSatisfy(\.isASCII) && p.allSatisfy(\.isNumber)) {
            throw SteuerFehler("ungueltige_anfrage", "neue_pin: 4 bis 8 Ziffern.", status: 400)
        }
        let ziel = aus ? nil : (neu ?? stufe)
        if ziel != nil, !pinGesetzt, neuePin == nil {
            throw SteuerFehler("pin_noetig", "Fuer die Altersfreigabe zuerst eine PIN festlegen (neue_pin).", status: 400)
        }
        if ziel == nil {
            ablage.loesche()
            pinGesetzt = false
        } else if let p = neuePin {
            ablage.schreibe(Self.verschluesselt(p))
            pinGesetzt = true
        }
        stufe = ziel
        if let z = ziel { defaults.set(z, forKey: "app.altersfreigabe") } else { defaults.removeObject(forKey: "app.altersfreigabe") }
        if let zeigen {
            ohneFSKZeigen = zeigen
            defaults.set(zeigen, forKey: "app.altersfreigabe_ohne_fsk")
        }
        if geladenFuer != stufe { geladenFuer = nil; geladenAm = nil }
        entsperrt = []
    }

    /// Einen gesperrten Titel fuer diesen Start freigeben
    func entsperre(_ titel: String, pin: String) throws {
        try pruefePin(pin)
        entsperrt.insert(titel)
    }

    /// Profil gewechselt: Grenze merken, Ausblend-Liste neu aufbauen (der Server zeigt jetzt andere Titel)
    func profilGewechselt(grenze: Int?, name: String?, ohneFSK: Bool = false) {
        profilGrenze = grenze
        profilOhneFSK = ohneFSK
        profilName = name
        geladenFuer = nil
        geladenAm = nil
        entsperrt = []
    }

    /// Stand fuer `altersfreigabe_lesen` und `einstellungen_lesen`
    func json(ausgeblendet: Int? = nil) -> JSONWert {
        var o: [String: JSONWert] = ["stufe": stufe.map { .ganz($0) } ?? .null, "ohne_fsk_zeigen": .bool(ohneFSKZeigen),
                                     "pin_gesetzt": .bool(pinGesetzt), "entsperrt": .liste(entsperrt.sorted().map { .text($0) }),
                                     "profil_fsk": profilGrenze.map { .ganz($0) } ?? .null]
        if let n = profilName { o["profil"] = .text(n) }
        if let m = metadaten { o["metadaten"] = .bool(m) }
        if geladenFuer != nil { o["mit_fsk"] = .ganz(mitFSK.count); o["frei"] = .ganz(erlaubt.count) }
        if let a = ausgeblendet { o["ausgeblendet"] = .ganz(a) }
        if let b = gesperrtBis, b > Date() { o["pin_gesperrt_s"] = .ganz(Int(b.timeIntervalSinceNow.rounded(.up))) }
        if let m = meldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }

    var anzeige: String {
        guard let s = stufe else { return String(localized: "Aus") }
        return String(localized: "bis \(MetadatenZeilen.fskText(s))")
    }
}

// MARK: - Oberflaeche

/// Abschnitt der Einstellungen: Stand und "Aendern …" (mit PIN). Kennungen `app.altersfreigabe`, `altersfreigabe_aendern`.
struct AltersfreigabeTeil: View {
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        let f = oberflaeche.freigabe
        Section {
            if let g = f.profilGrenze, let n = f.profilName {
                LabeledContent("Profil \(n)", value: String(localized: "bis \(MetadatenZeilen.fskText(g))"))
                    .kennung("altersfreigabe_profil")
            }
            LabeledContent("Höchste Freigabe", value: f.anzeige)
                .kennung("app.altersfreigabe")
            if f.aktiv {
                LabeledContent("Titel ohne Freigabe", value: f.ohneFSKZeigen ? String(localized: "zeigen") : String(localized: "ausblenden"))
                    .kennung("app.altersfreigabe_ohne_fsk")
            }
            // Eigene Seite im Stapel der Einstellungen (eine zweite Sheet ueber der Einstellungs-Sheet schloss diese auf iOS)
            NavigationLink(f.pinGesetzt ? String(localized: "Ändern …") : String(localized: "Einrichten …")) { AltersfreigabeBearbeiten() }
                .kennung("altersfreigabe_aendern")
        } header: {
            Text("Altersfreigabe")
        } footer: {
            Text(f.profilGrenze != nil
                 ? "Die Freigabe des Profils prüft der Server; die des Geräts gilt zusätzlich, die strengere gewinnt. Titel über der Grenze blendet die App aus; direkt geöffnet sind sie gesperrt. Die Einstellung schützt eine PIN."
                 : "Titel über der Grenze blendet die App aus; direkt geöffnet sind sie gesperrt. Die Einstellung schützt eine PIN.")
                .foregroundStyle(.nebentext)
        }
    }
}

/// PIN abfragen, dann Grenze, Titel ohne FSK und (bei der ersten Grenze) neue PIN. Kennungen `freigabe_pin`,
/// `freigabe_stufe`, `freigabe_ohne_fsk`, `freigabe_neue_pin`, `freigabe_speichern`.
struct AltersfreigabeBearbeiten: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server
    @Environment(\.dismiss) private var schliessen
    @State private var pin = ""
    @State private var offen = false
    @State private var stufe: Int?
    @State private var zeigen = false
    @State private var neuePin = ""
    @State private var meldung: String?

    var body: some View {
        let f = oberflaeche.freigabe
        Group {
            Form {
                if f.pinGesetzt && !offen {
                    Section {
                        SecureField("PIN", text: $pin)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .kennung("freigabe_pin")
                            .onSubmit(entsperren)
                        Button("Weiter", action: entsperren).kennung("freigabe_weiter")
                    } footer: {
                        Text("PIN der Altersfreigabe eingeben.").foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Section {
                        Picker("Höchste Freigabe", selection: $stufe) {
                            Text("Aus").tag(Int?.none)
                            ForEach(Altersfreigabe.stufen, id: \.self) { Text(MetadatenZeilen.fskText($0)).tag(Int?.some($0)) }
                        }
                        .kennung("freigabe_stufe")
                        if stufe != nil {
                            Toggle("Titel ohne Freigabe zeigen", isOn: $zeigen).kennung("freigabe_ohne_fsk")
                            SecureField(f.pinGesetzt ? String(localized: "Neue PIN (leer = bleibt)") : String(localized: "Neue PIN (4 bis 8 Ziffern)"),
                                        text: $neuePin)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .kennung("freigabe_neue_pin")
                        }
                        Button("Speichern", action: speichern).kennung("freigabe_speichern")
                    } footer: {
                        Text("„Aus“ löscht auch die PIN.").foregroundStyle(.nebentext)
                    }
                }
                if let meldung { Text(meldung).foregroundStyle(Color.warnung).kennung("freigabe_meldung") }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Altersfreigabe")
        }
        .onAppear {
            stufe = f.stufe
            zeigen = f.ohneFSKZeigen
            offen = !f.pinGesetzt
        }
    }

    private func entsperren() {
        do {
            try oberflaeche.freigabe.pruefePin(pin)
            offen = true
            meldung = nil
        } catch {
            meldung = Fehlertext.anzeige(error)
        }
    }

    private func speichern() {
        let f = oberflaeche.freigabe
        do {
            try f.setze(pin: pin, stufe: stufe, aus: stufe == nil, ohneFSKZeigen: zeigen, neuePin: neuePin.isEmpty ? nil : neuePin)
            Task { await f.lade(server) }
            schliessen()
        } catch {
            meldung = Fehlertext.anzeige(error)
        }
    }
}

/// Detailseite eines gesperrten Titels: Grund und Freigeben mit PIN (fuer diesen Start). Kennungen `gesperrt`,
/// `freigabe_pin`, `freigabe_entsperren`.
struct GesperrtTeil: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    let titel: Titel
    let urteil: Altersfreigabe.Urteil
    @State private var pin = ""
    @State private var meldung: String?

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "lock.fill").accessibilityHidden(true)
                Text(oberflaeche.freigabe.grund(urteil, fsk: titel.metadaten?.fsk))
            }
            .foregroundStyle(Color.warnung)
            .accessibilityElement(children: .combine)
            .kennung("gesperrt")
            SecureField("PIN", text: $pin)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .kennung("freigabe_pin")
                .onSubmit(entsperren)
            Button("Mit PIN freigeben", action: entsperren).kennung("freigabe_entsperren")
            if let meldung { Text(meldung).foregroundStyle(Color.warnung) }
        } header: {
            Text("Gesperrt durch die Altersfreigabe")
        }
    }

    private func entsperren() {
        do {
            try oberflaeche.freigabe.entsperre(titel.id, pin: pin)
            meldung = nil
        } catch {
            meldung = Fehlertext.anzeige(error)
        }
    }
}
