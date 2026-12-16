import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import SwiftUI

// Kopf der Detailseite (Entwurf docs/entwurf-oberflaeche/Detail.dc.html, Auftrag Engine 51 Punkt 4): Plakat links, Titel
// oder Logo, Meta mit Altersfreigabe, Abzeichen der gewaehlten Fassung, Inhalt, Regie und Besetzung (nur wenn der Server
// sie liefert), Knoepfe Abspielen/Weiterschauen, Kapitel, Merken; darunter die Fassungswahl und die Spalten Ton,
// Untertitel und Zuordnung der gewaehlten Fassung. Kennungen: `abspielen:<datei>`, `weiter:<datei>`, `kapitel_zeigen`,
// `merken`, `fassung:<datei>`, `spalte:ton`, `spalte:untertitel`, `spalte:zuordnung`, `meta:…`, `tmdb_hinweis`.

struct DetailKopf: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var breite
    #endif
    let stand: TitelStand
    let titel: Titel
    let fokus: FocusState<String?>.Binding
    let spielen: (Datei, Double?) -> Void
    let kapitelZeigen: (String) -> Void
    /// Hinweis unter den Knoepfen (Zuordnung pruefen)
    var hinweis: AnyView? = nil

    var body: some View {
        let s = stand
        let f = s.gewaehlteFassung
        VStack(alignment: .leading, spacing: Self.abschnitt) {
            oben(f)
            if !s.fassungen.isEmpty { fassungswahl(f) }
            if let f { spalten(f) }
            nachweise
        }
        .padding(.horizontal, Self.rand)
        .padding(.top, Self.oben)
        .padding(.bottom, Self.unten)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Oben: Plakat und Text

    @ViewBuilder private func oben(_ f: Datei?) -> some View {
        let kopf = TitelAnsicht.kopf(titel)
        let m = titel.metadaten
        // iPhone (kompakt): Plakat ueber dem Text, sonst links daneben
        #if os(iOS)
        let kompakt = breite == .compact
        #else
        let kompakt = false
        #endif
        let poster = kompakt ? Self.plakatKompakt : Mass.detailPlakat
        let anordnung = kompakt ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.abstand))
                                : AnyLayout(HStackLayout(alignment: .top, spacing: Self.plakatAbstand))
        anordnung {
            PosterBild(titelID: titel.bilder?.poster.flatMap(PosterLager.serie(aus:)) ?? titel.id, name: titel.identitaet.titel,
                       jahr: titel.identitaet.jahr, ersatz: titel.identitaet.serie.map(Serie.schluessel), ort: "detail")
                .frame(width: poster)
                .background(Palette.flaeche2)
                .clipShape(RoundedRectangle(cornerRadius: Self.plakatEcke, style: .continuous))
                .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Self.abstand) {
                if let u = kopf.unterzeile {
                    Text(u).font(Schrift.augenbraue).tracking(2).textCase(.uppercase).foregroundStyle(Palette.text.opacity(0.7))
                        .kennung("meta:folge")
                }
                TitelSchriftzug(titelID: titel.id, name: kopf.unterzeile == nil ? titel.identitaet.titel : kopf.titel, hatLogo: titel.bilder?.logo != nil && kopf.unterzeile == nil,
                                schrift: Schrift.detailTitel, logoHoehe: TitelSchriftzug.grundHoehe * 0.85)
                MetaZeile(titel: titel)
                if let f { AbzeichenReihe(texte: TechnikAbzeichen.fuerFassung(f)) }
                if let o = m?.originaltitel, o != titel.identitaet.titel {
                    Text("Originaltitel: \(o)").font(Schrift.nebenzeile).foregroundStyle(Palette.neben2).kennung("meta:originaltitel")
                }
                if let text = StartKopfText.inhalt(titel) {
                    Text(text.wert).font(Schrift.kurztext).foregroundStyle(Palette.text.opacity(0.85)).lineSpacing(Self.zeilen)
                        .lineLimit(Self.inhaltZeilen).fixedSize(horizontal: false, vertical: true)
                        .kennung("meta:\(text.feld)")
                }
                personen(m)
                knoepfe(f)
                if let hinweis { hinweis }
            }
            .frame(maxWidth: Self.textBreite, alignment: .leading)
        }
    }

    @ViewBuilder private func personen(_ m: Titel.Metadaten?) -> some View {
        let regie = m?.regie?.filter { !$0.isEmpty } ?? []
        let mit = m?.besetzung?.filter { !$0.isEmpty } ?? []
        if !regie.isEmpty || !mit.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !regie.isEmpty {
                    Text("Regie: \(regie.joined(separator: ", "))").kennung("meta:regie")
                }
                if !mit.isEmpty {
                    Text("Mit: \(mit.prefix(8).joined(separator: ", "))").lineLimit(2).kennung("meta:besetzung")
                }
            }
            .font(Schrift.nebenzeile).foregroundStyle(Palette.neben2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func knoepfe(_ f: Datei?) -> some View {
        let s = stand
        VStack(alignment: .leading, spacing: 10) {
            // Passt die Reihe nicht (iPhone), stehen die Knoepfe untereinander
            #if os(tvOS)
            // tvOS immer eine Reihe (Entwurf; links/rechts zwischen den Knoepfen), notfalls ueber die Textbreite hinaus
            HStack(spacing: Self.knopfAbstand) { knopfReihe(f) }
                .fixedSize(horizontal: true, vertical: false)
                .focusSection()
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.knopfAbstand) { knopfReihe(f) }
                VStack(alignment: .leading, spacing: Self.knopfAbstand) { knopfReihe(f) }
            }
            #endif
            if let f {
                ForEach(Spielbarkeit(f.technik).gruende, id: \.self) {
                    Text($0).font(Schrift.nebenzeile).foregroundStyle(Color.warnung)
                }
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func knopfReihe(_ f: Datei?) -> some View {
        let s = stand
                if let f {
                    let sp = Spielbarkeit(f.technik)
                    if let w = s.weiterAb(f.id), sp.fassung {
                        Button { spielen(f, w) } label: { Label("Weiterschauen ab \(Zeit.text(w))", systemImage: "play.fill") }
                            .buttonStyle(OberflaechenKnopfStil(art: .weiss))
                            .focused(fokus, equals: "weiter:\(f.id)")
                            .kennung("weiter:\(f.id)")
                        Button("Von vorn") { spielen(f, nil) }
                            .buttonStyle(OberflaechenKnopfStil(art: .glas))
                            .focused(fokus, equals: "abspielen:\(f.id)")
                            .kennung("abspielen:\(f.id)")
                    } else if sp.fassung {
                        Button { spielen(f, nil) } label: { Label("Abspielen", systemImage: "play.fill") }
                            .buttonStyle(OberflaechenKnopfStil(art: .weiss))
                            .focused(fokus, equals: "abspielen:\(f.id)")
                            .kennung("abspielen:\(f.id)")
                    } else {
                        // Fokussierbar bleiben (tvOS): ohne Fokus liesse sich die Seite nicht rollen; die Warnfarbe sagt warum
                        Button {} label: { Label("Auf diesem Gerät nicht abspielbar", systemImage: "exclamationmark.triangle") }
                            .buttonStyle(OberflaechenKnopfStil(art: .glas))
                            .foregroundStyle(Color.warnung)
                            .focused(fokus, equals: "abspielen:\(f.id)")
                            .kennung("abspielen:\(f.id)")
                    }
                    if !(s.kapitel[f.id] ?? []).isEmpty {
                        Button("Kapitel") { kapitelZeigen(f.id) }
                            .buttonStyle(OberflaechenKnopfStil(art: .glas))
                            .focused(fokus, equals: "kapitel_zeigen")
                            .kennung("kapitel_zeigen")
                    }
                }
                if oberflaeche.merkliste.verfuegbar {
                    MerkenKnopf(titelID: titel.id)
                        .buttonStyle(OberflaechenKnopfStil(art: .glas))
                        .focused(fokus, equals: "merken")
                }
    }

    // MARK: Fassungswahl

    @ViewBuilder private func fassungswahl(_ gewaehlt: Datei?) -> some View {
        VStack(alignment: .leading, spacing: Self.abstand) {
            Text("Fassung").font(Schrift.reihe).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.knopfAbstand) {
                    ForEach(stand.fassungen, id: \.id) { f in
                        let an = f.id == gewaehlt?.id
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { stand.gewaehlt = f.id }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(TechnikAbzeichen.fassungName(f)).font(Schrift.fassungName)
                                Text(TechnikAbzeichen.fassungTechnik(f)).font(Schrift.fassungTechnik).opacity(0.75)
                                let d = TechnikAbzeichen.fassungDatei(f)
                                if !d.isEmpty { Text(d).font(Schrift.fassungDatei).opacity(0.6).lineLimit(1) }
                            }
                            .frame(width: Self.fassungBreite, alignment: .leading)
                        }
                        .buttonStyle(FassungStil(gewaehlt: an))
                        .focused(fokus, equals: "fassung:\(f.id)")
                        .kennung("fassung:\(f.id)")
                        .accessibilityAddTraits(an ? .isSelected : [])
                        .accessibilityHint(String(localized: "Wählt diese Fassung: Abspielen, Ton, Untertitel und Zuordnung folgen ihr."))
                    }
                }
                .padding(.vertical, Reihe<EmptyView>.fokusRaum)
            }
            .scrollClipDisabled()
            #if os(tvOS)
            .focusSection()
            // Fokus auf eine Fassung waehlt sie (wie die Segmente des Systems auf tvOS)
            .onChange(of: fokus.wrappedValue) { _, f in
                if let f, f.hasPrefix("fassung:") { stand.gewaehlt = String(f.dropFirst(8)) }
            }
            #endif
        }
    }

    // MARK: Spalten

    @ViewBuilder private func spalten(_ f: Datei) -> some View {
        let ton = TechnikAbzeichen.tonText(f.technik)
        let ut = TechnikAbzeichen.untertitelText(f.technik)
        let z = Self.zuordnungText(titel, f)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Self.spaltenAbstand) {
                spalte(String(localized: "Ton"), ton.isEmpty ? String(localized: "keine Tonspur") : ton, "ton")
                spalte(String(localized: "Untertitel"), ut.isEmpty ? String(localized: "keine") : ut, "untertitel")
                spalte(String(localized: "Zuordnung"), z, "zuordnung")
            }
            VStack(alignment: .leading, spacing: Self.abstand) {
                spalte(String(localized: "Ton"), ton.isEmpty ? String(localized: "keine Tonspur") : ton, "ton")
                spalte(String(localized: "Untertitel"), ut.isEmpty ? String(localized: "keine") : ut, "untertitel")
                spalte(String(localized: "Zuordnung"), z, "zuordnung")
            }
        }
    }

    private func spalte(_ kopf: String, _ text: String, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kopf).font(Schrift.spaltenKopf).tracking(2).textCase(.uppercase).foregroundStyle(Palette.neben2)
            Text(text).font(Schrift.spalte).foregroundStyle(Palette.text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: Self.spaltenMin, idealWidth: Self.spaltenMin, maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .kennung("spalte:\(id)")
    }

    /// "Bestätigt · Disc-Titel „THE_ODYSSEY“ · Laufzeit 2:52:36 passt" (Status der Zuordnung, Disc-Titel aus den Belegen,
    /// Laufzeit dieser Fassung gegen die erwartete; die Toleranz des Belegs, sonst 180 s)
    static func zuordnungText(_ t: Titel, _ f: Datei) -> String {
        let i = t.identitaet
        var r = [ZuordnungTeil.name(i.status).prefix(1).uppercased() + ZuordnungTeil.name(i.status).dropFirst()]
        if let d = i.belege.first(where: { $0.feld == .discTitel }) {
            r.append(String(localized: "Disc-Titel „\(BelegZeile.wert(d.wert, d.feld))“"))
        }
        if let dauer = f.technik.dauer {
            let soll = i.laufzeitSoll ?? t.metadaten?.laufzeit
            let toleranz = i.belege.first { $0.feld == .laufzeit }?.toleranz ?? 180
            if let soll {
                r.append(abs(dauer - soll) <= toleranz ? String(localized: "Laufzeit \(Zeit.text(dauer)) passt")
                         : String(localized: "Laufzeit \(Zeit.text(dauer)) statt \(Zeit.text(soll))"))
            } else {
                r.append(String(localized: "Laufzeit \(Zeit.text(dauer))"))
            }
        }
        let zweifel = i.belege.filter { $0.passt == false }.count
        if zweifel > 0 { r.append(String(localized: "\(zweifel) Beleg(e) passen nicht")) }
        return r.joined(separator: " · ")
    }

    // MARK: Nachweise

    @ViewBuilder private var nachweise: some View {
        let b = titel.bilder
        VStack(alignment: .leading, spacing: 6) {
            if b?.poster != nil, let n = b?.posterNachweis { BildnachweisZeile(nachweis: n) }
            if b?.hintergrund != nil, let n = b?.hintergrundNachweis {
                BildnachweisZeile(nachweis: n, kennung: "bildnachweis_hintergrund", hintergrund: true)
            }
            if Self.mitTMDB(titel) { TMDBHinweis() }
        }
    }

    /// Bilder oder Daten von TMDB: Nachweis von Poster oder Hintergrund aus TMDB, ein Logo (nur von TMDB), oder TMDB unter
    /// den Quellen der Metadaten
    static func mitTMDB(_ t: Titel) -> Bool {
        let b = t.bilder
        return b?.posterNachweis?.quelle == "tmdb" || (b?.hintergrund != nil && b?.hintergrundNachweis?.quelle == "tmdb")
            || b?.posterHerkunft == "tmdb" || b?.logo != nil || t.metadaten?.quellen?.contains("tmdb") == true
    }

    #if os(tvOS)
    /// Die Liste der Seite hat auf tvOS selbst rund 80 pt Rand; zusammen die 90 des Entwurfs
    static let plakatKompakt: CGFloat = Mass.detailPlakat
    static let rand: CGFloat = 10
    static let oben: CGFloat = 70
    static let unten: CGFloat = 30
    static let abschnitt: CGFloat = 40
    static let abstand: CGFloat = 18
    static let plakatAbstand: CGFloat = 56
    static let plakatEcke: CGFloat = 14
    static let textBreite: CGFloat = 1000
    static let zeilen: CGFloat = 10
    static let inhaltZeilen = 5
    static let knopfAbstand: CGFloat = 22
    static let fassungBreite: CGFloat = 464
    static let spaltenAbstand: CGFloat = 40
    static let spaltenMin: CGFloat = 400
    #elseif os(macOS)
    static let plakatKompakt: CGFloat = Mass.detailPlakat
    static let rand: CGFloat = Mass.rand
    static let oben: CGFloat = 30
    static let unten: CGFloat = 20
    static let abschnitt: CGFloat = 24
    static let abstand: CGFloat = 10
    static let plakatAbstand: CGFloat = 32
    static let plakatEcke: CGFloat = 10
    static let textBreite: CGFloat = 640
    static let zeilen: CGFloat = 4
    static let inhaltZeilen = 6
    static let knopfAbstand: CGFloat = 12
    static let fassungBreite: CGFloat = 280
    static let spaltenAbstand: CGFloat = 28
    static let spaltenMin: CGFloat = 200
    #else
    static let plakatKompakt: CGFloat = 130
    static let rand: CGFloat = 4
    static let oben: CGFloat = 16
    static let unten: CGFloat = 16
    static let abschnitt: CGFloat = 22
    static let abstand: CGFloat = 10
    static let plakatAbstand: CGFloat = 16
    static let plakatEcke: CGFloat = 10
    static let textBreite: CGFloat = 640
    static let zeilen: CGFloat = 3
    static let inhaltZeilen = 8
    static let knopfAbstand: CGFloat = 10
    static let fassungBreite: CGFloat = 230
    static let spaltenAbstand: CGFloat = 20
    static let spaltenMin: CGFloat = 180
    #endif
}

/// Texte des Kopfs: Folgenbeschreibung, Handlung (TMDB), sonst Kurzbeschreibung (Wikidata); mit ihrem Feld fuer die Kennung
enum StartKopfText {
    static func inhalt(_ t: Titel) -> (feld: String, wert: String)? {
        let m = t.metadaten
        for (k, v) in [("folgenbeschreibung", m?.folgenbeschreibung), ("inhalt", m?.inhalt), ("beschreibung", m?.beschreibung)] {
            if let v = v?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return (k, v) }
        }
        return nil
    }
}

/// Karte einer Fassung: gewaehlt weiss mit dunkler Schrift, sonst weiss 10 %; tvOS mit Fokus angehoben
struct FassungStil: ButtonStyle {
    var gewaehlt: Bool

    func makeBody(configuration: Configuration) -> some View { Inhalt(configuration: configuration, gewaehlt: gewaehlt) }

    private struct Inhalt: View {
        let configuration: ButtonStyleConfiguration
        let gewaehlt: Bool
        @Environment(\.isFocused) private var fokus

        var body: some View {
            configuration.label
                .multilineTextAlignment(.leading)
                .foregroundStyle(gewaehlt ? Palette.flaeche : Palette.text)
                .padding(.horizontal, Self.polster.width).padding(.vertical, Self.polster.height)
                .background(RoundedRectangle(cornerRadius: Self.ecke, style: .continuous).fill(gewaehlt ? Palette.text : Palette.fassungAus))
                .overlay(RoundedRectangle(cornerRadius: Self.ecke).stroke(Palette.text.opacity(fokus && !gewaehlt ? 0.9 : 0), lineWidth: 3))
                .contentShape(RoundedRectangle(cornerRadius: Self.ecke))
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.98 : fokus ? 1.05 : 1)
                .shadow(color: .black.opacity(fokus ? 0.45 : 0), radius: fokus ? 18 : 0, y: fokus ? 10 : 0)
                .animation(.easeOut(duration: 0.15), value: fokus)
                #endif
        }

        #if os(tvOS)
        static let polster = CGSize(width: 28, height: 22)
        static let ecke: CGFloat = 16
        #else
        static let polster = CGSize(width: 16, height: 12)
        static let ecke: CGFloat = 12
        #endif
    }
}

/// TMDB-Hinweis (Bedingungen von TMDB), sobald der Server Bilder oder Daten von TMDB liefert. Das Logo von TMDB steht
/// davor, wenn die App es mitbringt (Asset `TMDBLogo`; die Datei liefert der Owner nach den Markenregeln von TMDB).
struct TMDBHinweis: View {
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            #if os(macOS)
            if NSImage(named: "TMDBLogo") != nil { Image("TMDBLogo").resizable().scaledToFit().frame(height: 14).accessibilityLabel("TMDB") }
            #else
            if UIImage(named: "TMDBLogo") != nil { Image("TMDBLogo").resizable().scaledToFit().frame(height: Self.logo).accessibilityLabel("TMDB") }
            #endif
            Text(verbatim: TMDB.hinweis).font(Schrift.fassungDatei).foregroundStyle(Palette.neben2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .kennung("tmdb_hinweis")
    }

    #if os(tvOS)
    static let logo: CGFloat = 22
    #else
    static let logo: CGFloat = 14
    #endif
}
