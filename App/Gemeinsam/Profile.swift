import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Profile am Server (Server-Sitzung 14, docs/server.md "Profile"): GET /profile listet sie (Standardprofil zuerst),
// GET /ich nennt das aktive (profil_id), PATCH /ich mit profil_id waehlt es fuer dieses Geraet (mit PIN, wenn das Profil
// eine hat; der Server prueft sie: 403 pin_falsch, nach 5 Fehlversuchen 429 pin_gesperrt). Weiterschauen, Merkliste
// und Versatz gelten danach fuer das Profil, die App laedt sie neu. Die Altersfreigabe des Profils filtert und sperrt der
// Server (403 altersfreigabe); die eigene des Geraets gilt zusaetzlich, die strengere gewinnt.
// Mit mehr als einem Profil zeigt die App beim Start die Karte "Wer schaut?" (Fokus auf dem zuletzt gewaehlten).
// Ein Server ohne /profile (404 "Unbekannter Pfad") hat keine Profile: dann bleibt alles wie bisher.

extension Profil: @retroactive Identifiable {}

extension Profil {
    /// "#RRGGBB" als Farbe; ohne Angabe eine feste aus der ID
    var anzeigeFarbe: Color {
        if let f = farbe, f.hasPrefix("#"), f.count == 7, let v = Int(f.dropFirst(), radix: 16) {
            return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        }
        let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal]
        return palette[id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % palette.count]
    }

    /// Symbolname des Servers (a-z, 0-9, _ -) als SF Symbol; unbekannte als Person
    var anzeigeSymbol: String {
        let bekannt = ["haus": "house.fill", "stern": "star.fill", "herz": "heart.fill", "sonne": "sun.max.fill",
                       "mond": "moon.fill", "blitz": "bolt.fill", "blume": "camera.macro", "ball": "soccerball",
                       "katze": "cat.fill", "hund": "dog.fill", "rakete": "airplane", "musik": "music.note",
                       "krone": "crown.fill", "film": "film.fill", "spiel": "gamecontroller.fill", "person": "person.fill",
                       "kind": "figure.child", "familie": "figure.2.and.child.holdinghands"]
        return symbol.flatMap { bekannt[$0] } ?? "person.fill"
    }

    func json(aktiv: Bool) -> JSONWert {
        var o: [String: JSONWert] = ["profil_id": .text(id), "name": .text(name), "pin": .bool(pinGesetzt), "standard": .bool(standard),
                                     "aktiv": .bool(aktiv)]
        o["farbe"] = farbe.map { .text($0) } ?? .null
        o["symbol"] = symbol.map { .text($0) } ?? .null
        o["fsk"] = fsk.map { .ganz($0) } ?? .null
        if let z = ohneFskZeigen { o["ohne_fsk_zeigen"] = .bool(z) }
        return .objekt(o)
    }
}

/// Antwort von GET /profile
struct ProfilListe: Decodable {
    var eintraege: [Profil]
}

@Observable @MainActor
final class Profile {
    enum Stand: String { case unbekannt, nichtUnterstuetzt = "nicht_unterstuetzt", da, fehler }

    private(set) var stand = Stand.unbekannt
    private(set) var liste: [Profil] = []
    private(set) var aktiv: String?
    /// Karte "Wer schaut?" offen (beim Start mit mehr als einem Profil, Einstellungen, Steuerung)
    var karteOffen = false
    /// In diesem Start schon gewaehlt (die Karte kommt dann nicht noch einmal von selbst)
    private(set) var gewaehlt = false
    private(set) var meldung: String?
    /// Zaehlt jeden Wechsel; Listen und Mengen laden danach neu
    private(set) var wechsel = 0

    @ObservationIgnored private let defaults: UserDefaults
    /// Nach einem Wechsel (oder dem ersten Laden): Altersfreigabe, Titelliste, Weiterschauen, Merkliste, Top Shelf
    @ObservationIgnored var nachWechsel: ((Profil?) async -> Void)?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var aktivesProfil: Profil? { liste.first { $0.id == aktiv } }
    /// Mehr als ein Profil: dann gibt es Karte, Namen in der Top Shelf und die Zeile in den Einstellungen
    var mehrere: Bool { liste.count > 1 }
    /// Zuletzt auf diesem Geraet gewaehlt (je Server)
    func zuletzt(_ server: ServerVerbindung) -> String? { server.eingetragen.flatMap { defaults.string(forKey: Self.schluessel($0.schluessel)) } }

    private static func schluessel(_ server: String) -> String { "app.profil." + server }

    @ObservationIgnored private var geladenUm: Date?
    @ObservationIgnored private var startLaedt: Task<Void, Never>?

    /// GET /profile und GET /ich (aktives Profil dieses Geraets)
    func lade(_ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else {
            stand = .unbekannt
            liste = []
            aktiv = nil
            return
        }
        let vorher = aktiv
        do {
            let l = try await c.json(ProfilListe.self, "GET", "/profile")
            let ich = try? await server.ich()
            liste = l.eintraege
            geladenUm = Date()
            aktiv = ich?.profilId ?? liste.first { $0.standard }?.id ?? liste.first?.id
            stand = .da
            meldung = nil
            if let a = aktiv, let e = server.eingetragen { defaults.set(a, forKey: Self.schluessel(e.schluessel)) }
        } catch let f as SteuerFehler where f.status == 404 && ServerVerbindung.unbekannterPfad(f) {
            stand = .nichtUnterstuetzt
            liste = []
            aktiv = nil
        } catch {
            stand = .fehler
            meldung = Fehlertext.anzeige(error)
            return
        }
        if aktiv != vorher || wechsel == 0 { await nachWechsel?(aktivesProfil) }
    }

    /// Karte beim Start: mit Testargumenten (-server, -titel, -steuerung-port) aus, damit Tests nicht an ihr haengen;
    /// `-profilwahl an` schaltet sie fuer den Test ein, `-profilwahl aus` (oder `-ohne-profilwahl`) immer aus
    static var karteBeimStart: Bool {
        if Startargumente.gesetzt("-ohne-profilwahl") { return false }
        switch Startargumente.wert("-profilwahl") {
        case "an"?: return true
        case "aus"?: return false
        default: return !Startargumente.steuerungImTest && !Startargumente.messlauf && Startargumente.wert("-server") == nil && Startargumente.wert("-titel") == nil
        }
    }

    /// Beim Start (nach dem Koppeln): Profile holen, mit mehreren die Karte zeigen
    func beimStart(_ server: ServerVerbindung) async {
        // Nachrangig (Startfolge): die Listen kommen vom Server ohnehin fuer das aktive Profil dieses Geraets
        // Die Aufgabe startet beim Koppeln ein zweites Mal: eine laufende Abfrage abwarten, eben geladen genuegt
        await Startfolge.nachrangig("profile")
        if let t = startLaedt { await t.value; return }
        if let g = geladenUm, Date().timeIntervalSince(g) < 5, stand == .da { return }
        let t = Task { @MainActor in await self.lade(server) }
        startLaedt = t
        await t.value
        startLaedt = nil
        if mehrere, !gewaehlt, Self.karteBeimStart { karteOffen = true }
    }

    /// PATCH /ich mit profil_id (und PIN, wenn das Profil eine hat). Der Server prueft die PIN: 403 pin_falsch,
    /// 429 pin_gesperrt; unbekanntes Profil 400 profil_unbekannt.
    func waehle(_ id: String, pin: String?, server: ServerVerbindung) async throws {
        guard let p = liste.first(where: { $0.id == id }) else {
            throw SteuerFehler("nicht_gefunden", "Profil \(id) gibt es nicht.", status: 404)
        }
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.") }
        let ich = try await c.json(Ich.self, "PATCH", "/ich", koerper: ProfilWahl(profilId: id, pin: pin))
        aktiv = ich.profilId ?? id
        gewaehlt = true
        karteOffen = false
        wechsel += 1
        if let e = server.eingetragen { defaults.set(aktiv, forKey: Self.schluessel(e.schluessel)) }
        Startargumente.log("PROFIL \(p.name) (\(id))")
        await nachWechsel?(aktivesProfil)
    }

    /// Karte ohne Wechsel schliessen (Menue-Taste, Esc): das aktive Profil bleibt
    func behalten() {
        gewaehlt = true
        karteOffen = false
    }

    /// Ereignis profil.geaendert (angelegt, geaendert, entfernt): Liste neu laden; ein entferntes aktives Profil
    /// heisst Standardprofil (der Server stellt das Geraet selbst um)
    func geaendert(_ server: ServerVerbindung) async { await lade(server) }

    func json() -> JSONWert {
        var o: [String: JSONWert] = ["stand": .text(stand.rawValue), "profile": .liste(liste.map { $0.json(aktiv: $0.id == aktiv) }),
                                     "aktiv": aktiv.map { .text($0) } ?? .null, "karte": .bool(karteOffen), "gewaehlt": .bool(gewaehlt),
                                     "wechsel": .ganz(wechsel)]
        if let m = meldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }
}

/// Kreis mit Farbe und Symbol, darunter der Name
struct ProfilBild: View {
    let profil: Profil
    var groesse: CGFloat = ProfilwahlKarte.bildGroesse

    var body: some View {
        ZStack {
            Circle().fill(profil.anzeigeFarbe.gradient)
            Image(systemName: profil.anzeigeSymbol)
                .font(.system(size: groesse * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: groesse, height: groesse)
        .accessibilityHidden(true)
    }
}

/// Karte "Wer schaut?": ein Knopf je Profil (Fokus auf dem zuletzt gewaehlten), Profil mit PIN fragt sie ab.
/// Kennungen `profilwahl`, `profil:<id>`, `profil_pin`, `profil_pin_ok`, `profil_meldung`.
struct ProfilwahlKarte: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server
    @FocusState private var fokus: String?
    @State private var pinFuer: Profil?
    @State private var pin = ""
    @State private var meldung: String?
    @State private var arbeitet = false

    #if os(tvOS)
    static let bildGroesse: CGFloat = 180
    #else
    static let bildGroesse: CGFloat = 96
    #endif

    var body: some View {
        let p = oberflaeche.profile
        VStack(spacing: 40) {
            Text("Wer schaut?")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 36) {
                ForEach(p.liste) { profil in
                    Button { waehle(profil) } label: {
                        VStack(spacing: 14) {
                            ProfilBild(profil: profil)
                            HStack(spacing: 6) {
                                Text(profil.name).font(.title3)
                                if profil.pinGesetzt { Image(systemName: "lock.fill").font(.caption).accessibilityHidden(true) }
                            }
                            if let f = profil.fsk {
                                Text("bis \(MetadatenZeilen.fskText(f))").font(.caption).foregroundStyle(.nebentext)
                            }
                        }
                        .padding(12)
                    }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    #if os(iOS)
                    .hoverEffect(.lift)
                    #endif
                    .focused($fokus, equals: profil.id)
                    .accessibilityLabel(profil.name)
                    .accessibilityValue(profilWert(profil))
                    .accessibilityAddTraits(profil.id == p.aktiv ? .isSelected : [])
                    .kennung("profil:\(profil.id)")
                    .disabled(arbeitet)
                }
            }
            #if os(tvOS)
            .focusSection()
            #endif
            if let f = pinFuer {
                VStack(spacing: 12) {
                    Text("PIN für \(f.name)").font(.headline)
                    SecureField("PIN", text: $pin)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .frame(maxWidth: 360)
                        .focused($fokus, equals: "pin")
                        .onSubmit { waehle(f, pin: pin) }
                        .kennung("profil_pin")
                    Button("Weiter") { waehle(f, pin: pin) }
                        .focused($fokus, equals: "pin_ok")
                        .kennung("profil_pin_ok")
                        .disabled(pin.isEmpty || arbeitet)
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
            if let meldung {
                Text(meldung).foregroundStyle(Color.warnung).kennung("profil_meldung")
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .kennung("profilwahl")
        .onAppear { fokus = p.zuletzt(server) ?? p.aktiv ?? p.liste.first?.id }
        #if os(tvOS)
        .onExitCommand {
            if pinFuer != nil { pinFuer = nil; pin = ""; meldung = nil } else { p.behalten() }
        }
        #else
        .onKeyPress(.escape) {
            if pinFuer != nil { pinFuer = nil; pin = ""; meldung = nil } else { p.behalten() }
            return .handled
        }
        #endif
    }

    private func profilWert(_ p: Profil) -> String {
        var teile: [String] = []
        if let f = p.fsk { teile.append(String(localized: "bis \(MetadatenZeilen.fskText(f))")) }
        if p.pinGesetzt { teile.append(String(localized: "mit PIN")) }
        return teile.joined(separator: ", ")
    }

    private func waehle(_ profil: Profil, pin: String? = nil) {
        let p = oberflaeche.profile
        // Profil mit PIN: erst abfragen (ausser es ist schon das aktive)
        if profil.pinGesetzt, pin == nil, profil.id != p.aktiv {
            pinFuer = profil
            self.pin = ""
            meldung = nil
            Task { try? await Task.sleep(for: .milliseconds(150)); fokus = "pin" }
            return
        }
        arbeitet = true
        Task {
            defer { arbeitet = false }
            do {
                try await p.waehle(profil.id, pin: pin, server: server)
                pinFuer = nil
                self.pin = ""
                meldung = nil
            } catch {
                meldung = Fehlertext.anzeige(error)
                self.pin = ""
            }
        }
    }
}

private struct ProfilwahlZeigen: ViewModifier {
    @Environment(Oberflaeche.self) private var oberflaeche
    let aktiv: Bool

    func body(content: Content) -> some View {
        let p = oberflaeche.profile
        let offen = Binding(get: { aktiv && p.karteOffen }, set: { if !$0, p.karteOffen { p.behalten() } })
        #if os(macOS)
        content.sheet(isPresented: offen) { ProfilwahlKarte().frame(minWidth: 720, minHeight: 520) }
        #else
        content.fullScreenCover(isPresented: offen) { ProfilwahlKarte() }
        #endif
    }
}

extension View {
    func profilwahlKarte(aktiv: Bool) -> some View { modifier(ProfilwahlZeigen(aktiv: aktiv)) }
}

/// Zeile in den Einstellungen: aktives Profil, "Profil wechseln". Kennungen `profil_aktiv`, `profil_wechseln`.
struct ProfilZeile: View {
    @Environment(Oberflaeche.self) private var oberflaeche

    var body: some View {
        let p = oberflaeche.profile
        if p.mehrere, let a = p.aktivesProfil {
            Section("Profil") {
                HStack(spacing: 14) {
                    ProfilBild(profil: a, groesse: 44)
                    VStack(alignment: .leading) {
                        Text(a.name)
                        if let f = a.fsk {
                            Text("Altersfreigabe des Profils: bis \(MetadatenZeilen.fskText(f))").font(.caption).foregroundStyle(.nebentext)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .kennung("profil_aktiv")
                Button("Profil wechseln …") {
                    oberflaeche.einstellungen = false
                    p.karteOffen = true
                }
                .kennung("profil_wechseln")
            }
        }
    }
}
