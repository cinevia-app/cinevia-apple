import FilmhortSteuerung
import FilmhortProtokoll
import SwiftUI

// Bausteine der neuen Oberflaeche (Entwurf docs/entwurf-oberflaeche, Auftrag Engine 51): Masse und Schrift je Plattform,
// Technik-Abzeichen aus den Fassungen, Hintergrund-Ebene mit den Verlaeufen des Entwurfs, Schriftzug (Logo oder Titel),
// Knopfstile Weiss und Glas, Querformat-Karte mit Fortschritt. Die Plakat-Kachel ist `Kachel` (MediathekAnsicht).

// MARK: - Masse und Schrift

/// Masse des Entwurfs (1920 x 1080 Punkte, Apple TV) je Plattform. tvOS 1:1, Mac etwa 0,55, iPhone/iPad ueber Textstile
/// (Dynamic Type).
enum Mass {
    #if os(tvOS)
    static let rand: CGFloat = 90
    static let reihenAbstand: CGFloat = 36
    static let plakatBreite: CGFloat = 180
    static let karteBreite: CGFloat = 330
    static let kopfHoehe: CGFloat = 800
    static let kopfBreite: CGFloat = 820
    static let detailPlakat: CGFloat = 300
    static let knopfPolster = EdgeInsets(top: 18, leading: 40, bottom: 18, trailing: 40)
    static let knopfRadius: CGFloat = 14
    #elseif os(macOS)
    static let rand: CGFloat = 40
    static let reihenAbstand: CGFloat = 20
    static let plakatBreite: CGFloat = 128
    static let karteBreite: CGFloat = 240
    static let kopfHoehe: CGFloat = 520
    static let kopfBreite: CGFloat = 560
    static let detailPlakat: CGFloat = 200
    static let knopfPolster = EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20)
    static let knopfRadius: CGFloat = 9
    #else
    static let rand: CGFloat = 20
    static let reihenAbstand: CGFloat = 14
    static let plakatBreite: CGFloat = 112
    static let karteBreite: CGFloat = 220
    static let kopfHoehe: CGFloat = 520
    static let kopfBreite: CGFloat = 600
    static let detailPlakat: CGFloat = 130
    static let knopfPolster = EdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
    static let knopfRadius: CGFloat = 12
    #endif
}

/// Schrift des Entwurfs: tvOS in Punkten wie im Entwurf, Mac fest verkleinert, iOS als Textstil (waechst mit Dynamic Type).
enum Schrift {
    static func f(_ tv: CGFloat, mac: CGFloat, ios: Font.TextStyle, _ gewicht: Font.Weight = .regular) -> Font {
        #if os(tvOS)
        .system(size: tv, weight: gewicht)
        #elseif os(macOS)
        .system(size: mac, weight: gewicht)
        #else
        .system(ios, weight: gewicht)
        #endif
    }

    /// Titel im Kopf der Startseite (104, 800) und der Detailseite (88, 800)
    static var kopfTitel: Font { f(104, mac: 52, ios: .largeTitle, .heavy) }
    static var detailTitel: Font { f(88, mac: 44, ios: .largeTitle, .heavy) }
    /// Augenbraue "Neu in der Mediathek" (22, 600, gesperrt)
    static var augenbraue: Font { f(22, mac: 12, ios: .caption, .semibold) }
    /// Meta-Zeile und Kurztext (26 bzw. 25)
    static var meta: Font { f(26, mac: 15, ios: .subheadline) }
    static var kurztext: Font { f(26, mac: 15, ios: .body) }
    /// Regie und Besetzung (22)
    static var nebenzeile: Font { f(22, mac: 13, ios: .footnote) }
    /// Knoepfe (26, 700 bzw. 600)
    static var knopf: Font { f(26, mac: 14, ios: .headline, .bold) }
    /// Ueberschrift einer Reihe (30, 700) und der Fassung (28)
    static var reihe: Font { f(30, mac: 18, ios: .title3, .bold) }
    /// Abzeichen (19, 700)
    static var abzeichen: Font { f(19, mac: 11, ios: .caption2, .bold) }
    /// Karte: Titel (22, 600), Rest (19)
    static var karteTitel: Font { f(22, mac: 13, ios: .subheadline, .semibold) }
    static var karteRest: Font { f(19, mac: 11, ios: .caption) }
    /// Plakat im Raster: Titel (19, 600), Jahr (16), Format-Abzeichen (15, 700)
    static var plakatTitel: Font { f(19, mac: 12, ios: .caption, .semibold) }
    static var plakatJahr: Font { f(16, mac: 11, ios: .caption2) }
    static var formatAbzeichen: Font { f(15, mac: 10, ios: .caption2, .bold) }
    /// Bibliothek: Kopf (52, 800), Anzahl (24), Chips (21, 600)
    static var bibliothekKopf: Font { f(52, mac: 28, ios: .largeTitle, .heavy) }
    static var anzahl: Font { f(24, mac: 14, ios: .subheadline) }
    static var chip: Font { f(21, mac: 13, ios: .subheadline, .semibold) }
    /// Spalten der Detailseite: Ueberschrift (19, 600, gesperrt), Inhalt (23)
    static var spaltenKopf: Font { f(19, mac: 11, ios: .caption, .semibold) }
    static var spalte: Font { f(23, mac: 13, ios: .subheadline) }
    /// Fassung: Name (26, 700), Technik (20), Datei (18)
    static var fassungName: Font { f(26, mac: 15, ios: .headline, .bold) }
    static var fassungTechnik: Font { f(20, mac: 12, ios: .subheadline) }
    static var fassungDatei: Font { f(18, mac: 11, ios: .caption) }
}

// MARK: - Technik

/// Abzeichen und Fassungsnamen aus der Technik der Fassungen. Reine Funktionen (Tests `TechnikAbzeichenTests`); nichts wird
/// erfunden: ohne Video keine Aufloesung, ohne Tonspur kein Ton, DTS-HD ohne "MA" (die Technik sagt nicht, ob Master Audio).
enum TechnikAbzeichen {
    /// Formatklasse einer Fassung: 4K UHD (ab 3000 Pixel Breite oder 2000 Hoehe), Blu-ray (HD: ab 1200 x 700), DVD (SD,
    /// MPEG-2 oder VIDEO_TS). Name wie im Entwurf ("4K UHD", "Blu-ray"); bei einer HD-Datei, die nicht von einer Disc
    /// stammt, steht trotzdem "Blu-ray" fuer die HD-Klasse (Entwurf, Owner 11.12.).
    enum Format: String, CaseIterable, Comparable {
        case dvd, bd, uhd

        /// Wert des Servers in `TitelKurz.formate` (uhd, bluray, dvd); unbekannte Werte uebergeht die App
        init?(server: String) {
            switch server.lowercased() {
            case "uhd", "4k", "uhd_bluray", "uhd-bluray": self = .uhd
            case "bluray", "blu-ray", "bd": self = .bd
            case "dvd": self = .dvd
            default: return nil
            }
        }
        var kurz: String {
            switch self {
            case .uhd: "4K"
            case .bd: "BD"
            case .dvd: "DVD"
            }
        }
        var name: String {
            switch self {
            case .uhd: "4K UHD"
            case .bd: "Blu-ray"
            case .dvd: "DVD"
            }
        }
        /// Kennung der Chips (`format:4k`)
        var kennung: String { self == .uhd ? "4k" : rawValue }
        static func < (a: Self, b: Self) -> Bool { a.rang < b.rang }
        private var rang: Int { self == .dvd ? 0 : self == .bd ? 1 : 2 }
    }

    static func format(_ d: Datei) -> Format? {
        if d.art == .videoTsOrdner || d.technik.container == .mpegPs { return .dvd }
        guard let v = d.technik.video else { return nil }
        if v.breite >= 3000 || v.hoehe >= 2000 { return .uhd }
        if v.breite >= 1200 || v.hoehe >= 700 { return .bd }
        return .dvd
    }

    /// Beste Formatklasse des Titels (ueber alle Fassungen)
    static func format(_ t: Titel) -> Format? { t.fassungen.compactMap(format).max() }

    /// Format aus der Liste: nur DVD laesst sich ohne Technik sagen (`umwandlung` gibt es nur bei Titeln mit DVD-Fassung)
    static func format(_ k: TitelKurz) -> Format? { formate(k)?.max() ?? (k.umwandlung != nil ? .dvd : nil) }

    /// Formate der Fassungen aus der Titelliste (Server ab Auftrag 68, Feld `formate`, z. B. `[uhd, bluray, dvd]`);
    /// nil bei aelteren Servern ohne das Feld: dann wie bisher nur DVD aus `umwandlung` und geladene Titel
    static func formate(_ k: TitelKurz) -> Set<Format>? {
        guard let werte = ListenFormat.werte(k) else { return nil }
        return Set(werte.compactMap(Format.init(server:)))
    }

    /// "4K", "1080p", "720p", "SD"
    static func aufloesung(_ v: Technik.Video) -> String {
        if v.breite >= 3000 || v.hoehe >= 2000 { return "4K" }
        if v.breite >= 1800 || v.hoehe >= 1000 { return "1080p" }
        if v.breite >= 1200 || v.hoehe >= 700 { return "720p" }
        return "SD"
    }

    /// "Dolby Vision", "HDR10+", "HDR10", "HLG"; SDR ohne Abzeichen
    static func hdr(_ v: Technik.Video) -> String? {
        let h = v.hdr
        if h.contains(where: { [.dv5, .dv7, .dv8].contains($0) }) { return "Dolby Vision" }
        if h.contains(.hdr10plus) { return "HDR10+" }
        if h.contains(.hdr10) { return "HDR10" }
        if h.contains(.hlg) { return "HLG" }
        return nil
    }

    /// Bester Ton einer Fassung: "Dolby Atmos", "Dolby TrueHD 7.1", "DTS-HD 5.1", "LPCM 5.1", "Dolby Digital Plus 5.1",
    /// "DTS 5.1", "Dolby Digital 5.1", "AAC 2.0"
    static func ton(_ t: Technik) -> String? {
        func rang(_ a: AudioSpur) -> Int {
            switch a.codec {
            case .truehd: 9
            case .dtshd: 8
            case .pcm: 7
            case .flac, .alac: 6
            case .eac3: 5
            case .dts: 4
            case .ac3: 3
            case .opus: 2
            case .aac: 1
            default: 0
            }
        }
        guard let a = t.audio.max(by: { (rang($0), $0.kanaele ?? 0) < (rang($1), $1.kanaele ?? 0) }) else { return nil }
        return tonName(a)
    }

    static func tonName(_ a: AudioSpur) -> String {
        if a.atmos == true { return "Dolby Atmos" }
        let name: String = switch a.codec {
        case .truehd: "Dolby TrueHD"
        case .eac3: "Dolby Digital Plus"
        case .ac3: "Dolby Digital"
        default: Spielbarkeit.name(a.codec)
        }
        return a.kanaele.map { "\(name) \(Spielbarkeit.kanaele($0))" } ?? name
    }

    /// Abzeichen einer Fassung (Detailseite): Aufloesung, HDR, Video-Codec, Ton
    static func fuerFassung(_ d: Datei) -> [String] {
        var r: [String] = []
        if let v = d.technik.video {
            r.append(aufloesung(v))
            if let h = hdr(v) { r.append(h) }
            r.append(Spielbarkeit.name(v.codec))
        }
        if let t = ton(d.technik) { r.append(t) }
        return r
    }

    /// Abzeichen eines Titels (Kopf der Startseite): Aufloesung, HDR und Ton der besten Fassung, dazu "2 Fassungen"
    static func fuerTitel(_ t: Titel) -> [String] {
        let beste = t.fassungen.max { a, b in
            let fa = format(a), fb = format(b)
            if fa != fb { return (fa ?? .dvd) < (fb ?? .dvd) }
            return (a.technik.video.flatMap(hdr) == nil ? 0 : 1) < (b.technik.video.flatMap(hdr) == nil ? 0 : 1)
        }
        var r: [String] = []
        if let b = beste {
            if let v = b.technik.video {
                r.append(aufloesung(v))
                if let h = hdr(v) { r.append(h) }
            }
            if let ton = ton(b.technik) { r.append(ton) }
        }
        let n = sichtbareFassungen(t.fassungen).count
        if n > 1 { r.append(String(localized: "\(n) Fassungen")) }
        return r
    }

    /// Fassungen zur Wahl: ohne reine Tonspuren (mka) und ohne Umwandlungen, deren Original auf diesem Geraet spielt
    /// (die Umwandlung einer DVD steht dann als eigene Fassung da, sonst doppelt). Reihenfolge: beste zuerst.
    static func sichtbareFassungen(_ alle: [Datei]) -> [Datei] {
        alle.filter { $0.art != .mka }
    }

    /// Name der Fassung in der Wahl: Formatklasse, dazu die Bezeichnung des Servers ("60 fps", "umgewandelt")
    static func fassungName(_ d: Datei) -> String {
        let f = format(d)?.name ?? d.technik.container.rawValue.uppercased()
        guard let b = d.bezeichnung?.trimmingCharacters(in: .whitespaces), !b.isEmpty, b != f else {
            return d.rolle == .umwandlung ? "\(f) · \(String(localized: "umgewandelt"))" : f
        }
        return "\(f) · \(b)"
    }

    /// "3840 × 2160 · HEVC 10 Bit · HDR10"
    static func fassungTechnik(_ d: Datei) -> String {
        guard let v = d.technik.video else { return d.technik.container.rawValue.uppercased() }
        let bit = (v.profil?.contains("10") == true) ? " 10 Bit" : ""
        return ["\(v.breite) × \(v.hoehe)", Spielbarkeit.name(v.codec) + bit, Technikzeilen.hdr(v.hdr)].joined(separator: " · ")
    }

    /// "The Odyssey 4K.mkv · 91 GB" (Name des ersten Speicherorts, Groesse)
    static func fassungDatei(_ d: Datei) -> String {
        let name = d.speicherorte.first.map { ($0.pfad as NSString).lastPathComponent }
        let groesse = d.groesse.map { $0.formatted(.byteCount(style: .file)) }
        return [name, groesse].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Deutsch DTS 5.1 · Englisch DTS-HD 5.1"
    static func tonText(_ t: Technik) -> String {
        t.audio.map { a in
            [a.sprache.map(sprache), tonName(a)].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " · ")
    }

    /// "Deutsch (2) · Englisch · Französisch (2)" (Spuren je Sprache gezaehlt, in der Reihenfolge der Datei)
    static func untertitelText(_ t: Technik) -> String {
        var reihe: [String] = [], zahl: [String: Int] = [:]
        for u in t.untertitel {
            let s = u.sprache.map(sprache) ?? String(localized: "Unbekannt")
            if zahl[s] == nil { reihe.append(s) }
            zahl[s, default: 0] += 1
        }
        return reihe.map { zahl[$0]! > 1 ? "\($0) (\(zahl[$0]!))" : $0 }.joined(separator: " · ")
    }

    /// Sprachname ohne Code: "Deutsch"
    static func sprache(_ code: String) -> String {
        let kurz = Sprache.kurz(code)
        guard !kurz.isEmpty, let n = Locale.current.localizedString(forLanguageCode: kurz) else { return code }
        return n.prefix(1).uppercased() + n.dropFirst()
    }
}

// MARK: - Abzeichen

/// Technik-Abzeichen: Rand 2 pt, Ecken 6, fette kleine Schrift. VoiceOver liest "Technik: 4K".
struct Abzeichen: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Schrift.abzeichen)
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, Self.polster.width)
            .padding(.vertical, Self.polster.height)
            .overlay(RoundedRectangle(cornerRadius: Self.ecke).stroke(Palette.abzeichenRand, lineWidth: Self.rand))
            .accessibilityLabel(String(localized: "Technik: \(text)"))
            .kennung("abzeichen:\(text)")
    }

    #if os(tvOS)
    static let polster = CGSize(width: 12, height: 5)
    static let ecke: CGFloat = 6
    static let rand: CGFloat = 2
    #else
    static let polster = CGSize(width: 7, height: 3)
    static let ecke: CGFloat = 4
    static let rand: CGFloat = 1.5
    #endif
}

/// Abzeichen in einer Zeile, die umbricht (iPhone)
struct AbzeichenReihe: View {
    let texte: [String]

    var body: some View {
        if !texte.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { ForEach(texte, id: \.self) { Abzeichen(text: $0) } }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { ForEach(texte.prefix(2), id: \.self) { Abzeichen(text: $0) } }
                    HStack(spacing: 8) { ForEach(texte.dropFirst(2), id: \.self) { Abzeichen(text: $0) } }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Format-Abzeichen oben rechts auf dem Plakat ("4K", "BD", "DVD"): dunkler Grund 72 %
struct FormatAbzeichen: View {
    let format: TechnikAbzeichen.Format

    var body: some View {
        Text(verbatim: format.kurz)
            .font(Schrift.formatAbzeichen)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, Self.polster.width).padding(.vertical, Self.polster.height)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
            .padding(Self.abstand)
            .accessibilityHidden(true)
    }

    #if os(tvOS)
    static let polster = CGSize(width: 8, height: 3)
    static let abstand: CGFloat = 8
    #else
    static let polster = CGSize(width: 5, height: 2)
    static let abstand: CGFloat = 5
    #endif
}

// MARK: - Hintergrund

/// Hintergrund-Ebene der Startseite und Detailseite: das Hintergrundbild scharf und vollflaechig, darueber die zwei
/// Verlaeufe des Entwurfs (links nach rechts, unten in den Grund). Ohne Hintergrundbild (Titel nennt keins, 404, laedt):
/// das Plakat stark weichgezeichnet und abgedunkelt, sonst ein ruhiger Verlauf im Grund; nie ein leerer schwarzer Block.
/// Das Hintergrundbild wird nur angefragt, wenn `Titel.bilder.hintergrund` es nennt (aeltere Server nennen es nicht).
struct HintergrundEbene: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    /// `Titel.bilder.hintergrund` ist genannt
    let hatHintergrund: Bool
    /// Plakat fuer den Rueckfall (Kennung im Poster-Lager, bei Folgen das der Serie)
    let posterID: String?
    enum Art { case start, detail }
    var art: Art = .start

    var body: some View {
        let bild: CGImage? = if hatHintergrund, case .bild(let b)? = oberflaeche.hintergrund.stand(titelID) { b } else { nil }
        let plakat: CGImage? = if bild == nil, let p = posterID, case .bild(let b)? = oberflaeche.poster.stand(p) { b } else { nil }
        ZStack {
            Palette.grund
            if let bild {
                Image(decorative: bild, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .init(horizontal: .center, vertical: .top))
                    .transition(.opacity)
                    .kennung("hintergrund")
            } else if let plakat {
                // Rueckfall: Plakat weich und dunkel als Flaeche (rechts, wo sonst das Bild steht)
                // Ein auf 24 px verkleinertes Plakat, weich hochgerechnet: wirkt wie starke Unschaerfe, ohne dass jede
                // Zeichnung (Fokus, Steuerungsbild) einen bildschirmgrossen Blur rechnet (Engine 51 Punkt 7)
                Image(decorative: Weichbild.klein(plakat), scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .overlay(Color.black.opacity(0.35))
                    .transition(.opacity)
                    .kennung("hintergrund_plakat")
            } else {
                // Ruhige Flaeche: leichter Lichtschein oben rechts
                RadialGradient(colors: [Palette.flaeche2, Palette.grund], center: .init(x: 0.8, y: 0.1), startRadius: 0, endRadius: 900)
            }
            verlaeufe
        }
        .clipped()
        .animation(.easeInOut(duration: 0.35), value: bild.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear(perform: anfordern)
        .onChange(of: titelID) { anfordern() }
        .onChange(of: hatHintergrund) { anfordern() }
    }

    private func anfordern() {
        if hatHintergrund { oberflaeche.hintergrund.anfordern(titelID, server) }
        if let p = posterID { oberflaeche.poster.anfordern(p, server) }
    }

    @ViewBuilder private var verlaeufe: some View {
        let g = Palette.grund
        switch art {
        case .start:
            // 90deg: 0,92 -> 0,55 bei 38 % -> 0 bei 65 %; unten ab 47,5 % der Hoehe in den Grund (92 %)
            LinearGradient(stops: [.init(color: g.opacity(0.92), location: 0), .init(color: g.opacity(0.55), location: 0.38),
                                   .init(color: g.opacity(0), location: 0.65)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: g.opacity(0), location: 0.475), .init(color: g, location: 0.475 + 0.525 * 0.92)],
                           startPoint: .top, endPoint: .bottom)
        case .detail:
            LinearGradient(stops: [.init(color: g.opacity(0.96), location: 0), .init(color: g.opacity(0.8), location: 0.42),
                                   .init(color: g.opacity(0.25), location: 0.75), .init(color: g.opacity(0.1), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: g.opacity(0), location: 0.61), .init(color: g.opacity(0.95), location: 0.61 + 0.39 * 0.7)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    #if os(tvOS)
    static let unschaerfe: CGFloat = 60
    #else
    static let unschaerfe: CGFloat = 40
    #endif
}

/// Titel als Logo (Bildart `logo`, nur wenn `Titel.bilder.logo` es nennt), sonst als Schrift. VoiceOver liest den Titel
/// (Ueberschrift) in beiden Faellen. Kennung `kopf_titel`; mit Logo `kopf_logo`.
struct TitelSchriftzug: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    let titelID: String
    let name: String
    let hatLogo: Bool
    let schrift: Font
    var logoHoehe: CGFloat = Self.grundHoehe

    var body: some View {
        let logo: CGImage? = if hatLogo, case .bild(let b)? = oberflaeche.logos.stand(titelID) { b } else { nil }
        Group {
            if let logo {
                Image(decorative: logo, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: Mass.kopfBreite * 0.75, maxHeight: logoHoehe, alignment: .leading)
                    .shadow(color: .black.opacity(0.5), radius: 12)
                    .kennung("kopf_logo")
            } else {
                Text(name)
                    .font(schrift)
                    .tracking(-0.02 * Self.trackingBasis)
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(0.35), radius: 10)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isHeader)
        .kennung("kopf_titel")
        .onAppear { if hatLogo { oberflaeche.logos.anfordern(titelID, server) } }
        .onChange(of: titelID) { if hatLogo { oberflaeche.logos.anfordern(titelID, server) } }
    }

    #if os(tvOS)
    static let grundHoehe: CGFloat = 220
    static let trackingBasis: CGFloat = 100
    #else
    static let grundHoehe: CGFloat = 120
    static let trackingBasis: CGFloat = 50
    #endif
}

// MARK: - Knoepfe

/// Knopfstil Weiss (Abspielen) und Glas (Details, Kapitel, Merken): weiss mit dunkler Schrift bzw. weiss 16 % mit
/// heller Schrift. tvOS: mit Fokus angehoben (1,08) mit Schatten wie das System; Glas wird dann weiss.
struct OberflaechenKnopfStil: ButtonStyle {
    enum Art { case weiss, glas }
    var art: Art = .glas

    func makeBody(configuration: Configuration) -> some View { Inhalt(configuration: configuration, art: art) }

    private struct Inhalt: View {
        let configuration: ButtonStyleConfiguration
        let art: Art
        @Environment(\.isFocused) private var fokus
        @Environment(\.isEnabled) private var aktiv
        #if !os(tvOS)
        @State private var schwebt = false
        #endif

        var body: some View {
            #if os(tvOS)
            let hell = art == .weiss || fokus
            #else
            let hell = art == .weiss
            #endif
            configuration.label
                .font(Schrift.knopf)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(hell ? Palette.flaeche : Palette.text)
                .padding(Mass.knopfPolster)
                .background(RoundedRectangle(cornerRadius: Mass.knopfRadius, style: .continuous)
                    // Glas auf dunklem Unterbau: weiss 16 % allein liess ueber hellen Bildern zu wenig Kontrast (Audit)
                    .fill(hell ? Palette.text : Palette.glas)
                    .background(RoundedRectangle(cornerRadius: Mass.knopfRadius, style: .continuous)
                        .fill(hell ? Color.clear : Palette.grund.opacity(0.75))))
                .opacity(aktiv ? 1 : 0.5)
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : fokus ? 1.08 : 1)
                .shadow(color: .black.opacity(fokus ? 0.45 : 0), radius: fokus ? 18 : 0, y: fokus ? 10 : 0)
                .animation(.easeOut(duration: 0.15), value: fokus)
                #else
                .brightness(configuration.isPressed ? -0.08 : schwebt ? 0.06 : 0)
                .onHover { schwebt = $0 }
                .contentShape(RoundedRectangle(cornerRadius: Mass.knopfRadius))
                #endif
        }
    }
}

/// Chip der Bibliothek (Format, Sortierung) und der Fassungswahl: gewaehlt weiss mit dunkler Schrift, sonst Glas 12 %;
/// tvOS mit Fokus weiss und angehoben.
struct ChipStil: ButtonStyle {
    var gewaehlt = false

    func makeBody(configuration: Configuration) -> some View { Inhalt(configuration: configuration, gewaehlt: gewaehlt) }

    private struct Inhalt: View {
        let configuration: ButtonStyleConfiguration
        let gewaehlt: Bool
        @Environment(\.isFocused) private var fokus

        var body: some View {
            #if os(tvOS)
            let hell = gewaehlt || fokus
            #else
            let hell = gewaehlt
            #endif
            configuration.label
                .font(Schrift.chip)
                .foregroundStyle(hell ? Palette.flaeche : Palette.text)
                .padding(.horizontal, Self.polster.width).padding(.vertical, Self.polster.height)
                .background(Capsule().fill(hell ? Palette.text : Palette.chip))
                .contentShape(Capsule())
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : fokus ? 1.08 : 1)
                .shadow(color: .black.opacity(fokus ? 0.4 : 0), radius: fokus ? 12 : 0, y: fokus ? 6 : 0)
                .animation(.easeOut(duration: 0.15), value: fokus)
                #else
                .brightness(configuration.isPressed ? -0.08 : 0)
                #endif
        }

        #if os(tvOS)
        static let polster = CGSize(width: 22, height: 10)
        #else
        static let polster = CGSize(width: 14, height: 6)
        #endif
    }
}

/// Plakat und Karte auf tvOS: angehoben (1,08) mit weichem Schatten wie die Karten des Systems, ohne Parallaxe (die
/// ruckelte am Apple TV, Befund 16). Auf iOS und macOS ohne eigene Wirkung (Zeiger: `hoverEffect`, Auswahl: Rahmen).
struct PlakatKnopfStil: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Inhalt(configuration: configuration) }

    private struct Inhalt: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var fokus

        var body: some View {
            configuration.label
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : fokus ? 1.08 : 1)
                .shadow(color: .black.opacity(fokus ? 0.55 : 0), radius: fokus ? 22 : 0, y: fokus ? 14 : 0)
                .animation(.easeOut(duration: 0.18), value: fokus)
                #else
                .opacity(configuration.isPressed ? 0.85 : 1)
                #endif
        }
    }
}

// MARK: - Reihen

/// Ueberschrift einer Reihe (30, 700)
struct ReihenKopf: View {
    let text: String
    var body: some View {
        Text(text).font(Schrift.reihe).foregroundStyle(Palette.text)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Mass.rand)
    }
}

/// Reihe, die am Rand anlaeuft: waagerecht rollend, links mit dem Rand der Seite, rechts bis an den Bildschirmrand
struct Reihe<Inhalt: View>: View {
    let titel: String
    var abstand: CGFloat = Mass.reihenAbstand
    @ViewBuilder let inhalt: () -> Inhalt

    var body: some View {
        VStack(alignment: .leading, spacing: Self.kopfAbstand) {
            ReihenKopf(text: titel)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: abstand) { inhalt() }
                    .padding(.horizontal, Mass.rand)
                    .padding(.vertical, Self.fokusRaum)
            }
            .scrollClipDisabled()
        }
        // Die ganze Breite ist Fokusbereich: aus einer langen Reihe fuehrt "runter" auch in eine kurze darunter, deren
        // Plakate nur links stehen (sonst lag unter dem Fokus nichts, und tvOS blieb stehen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        #if os(tvOS)
        .focusSection()
        #endif
    }

    #if os(tvOS)
    static var kopfAbstand: CGFloat { 0 }
    /// Platz fuer das Anheben (1,08) und den Schatten
    static var fokusRaum: CGFloat { 22 }
    #else
    static var kopfAbstand: CGFloat { 8 }
    static var fokusRaum: CGFloat { 4 }
    #endif
}

// MARK: - Querformat-Karte

/// Karte "Weiterschauen": Bild 16:9 (Hintergrund des Titels, wenn `Titel.bilder` ihn nennt, sonst das Plakat weich
/// und dunkel mit dem Plakat davor), Fortschritt unten, Titel und Rest darunter. Laedt den Titel (nur den Kopf) beim
/// Erscheinen, um zu wissen, ob es einen Hintergrund gibt.
struct QuerKarte: View, Equatable {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var hatFokus: Bool
    let titelID: String
    let name: String
    let rest: String
    let anteil: Double?
    /// Plakat (Kennung im Poster-Lager), bei Folgen das der Serie
    let posterID: String
    let kennung: String
    let fokus: FocusState<String?>.Binding
    let aktion: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.titelID == b.titelID && a.name == b.name && a.rest == b.rest && a.anteil == b.anteil && a.posterID == b.posterID
            && a.kennung == b.kennung
    }

    var body: some View {
        let st = oberflaeche.titelStand(titelID)
        let hatHintergrund = st.titel?.bilder?.hintergrund != nil
        VStack(alignment: .leading, spacing: Self.textAbstand) {
            Button(action: aktion) {
                bild(hatHintergrund: hatHintergrund)
                    .frame(width: Mass.karteBreite, height: Mass.karteBreite * 9 / 16)
                    .overlay(alignment: .bottom) { fortschritt }
                    .clipShape(RoundedRectangle(cornerRadius: Self.ecke, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Self.ecke).stroke(Palette.text, lineWidth: oberflaeche.auswahl == kennung ? 3 : 0))
                    .contentShape(RoundedRectangle(cornerRadius: Self.ecke))
            }
            .buttonStyle(PlakatKnopfStil())
            #if os(iOS)
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: Self.ecke))
            .hoverEffect(.lift)
            #endif
            .focused(fokus, equals: kennung)
            .focused($hatFokus)
            .kennung(kennung)
            .accessibilityLabel(name)
            .accessibilityValue([rest, anteil.map { String(localized: "\(Int(($0 * 100).rounded())) Prozent gesehen") }].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityAddTraits(oberflaeche.auswahl == kennung ? .isSelected : [])
            Text(name).font(Schrift.karteTitel).foregroundStyle(Palette.text).lineLimit(1)
            if !rest.isEmpty { Text(rest).font(Schrift.karteRest).foregroundStyle(Palette.neben2).lineLimit(1) }
        }
        .frame(width: Mass.karteBreite, alignment: .leading)
        .task(id: titelID) { await st.ladeKopf(server) }
    }

    @ViewBuilder private func bild(hatHintergrund: Bool) -> some View {
        let hg: CGImage? = if hatHintergrund, case .bild(let b)? = oberflaeche.karten.stand(titelID) { b } else { nil }
        ZStack {
            Palette.flaeche2
            if let hg {
                Image(decorative: hg, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                // Rueckfall: Plakat weich als Flaeche, das Plakat selbst links davor
                let p: CGImage? = if case .bild(let b)? = oberflaeche.poster.stand(posterID) { b } else { nil }
                if let p {
                    Image(decorative: Weichbild.klein(p, breite: 16), scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .overlay(Color.black.opacity(0.35))
                    HStack {
                        Image(decorative: p, scale: 1).resizable().aspectRatio(2 / 3, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6)).padding(Self.ecke)
                        Spacer(minLength: 0)
                    }
                } else {
                    Text(name).font(Schrift.karteTitel).foregroundStyle(Palette.neben).multilineTextAlignment(.center)
                        .lineLimit(3).padding(12)
                }
            }
        }
        .onAppear {
            oberflaeche.poster.anfordern(posterID, server)
            if hatHintergrund { oberflaeche.karten.anfordern(titelID, server) }
        }
        .onChange(of: hatHintergrund) { _, ja in if ja { oberflaeche.karten.anfordern(titelID, server) } }
    }

    @ViewBuilder private var fortschritt: some View {
        if let anteil {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.spur)
                    Capsule().fill(Palette.text).frame(width: max(Self.balken, (g.size.width) * anteil))
                }
            }
            .frame(height: Self.balken)
            .padding(.horizontal, Self.balkenRand)
            .padding(.bottom, Self.balkenRand * 0.85)
            .accessibilityHidden(true)
        }
    }

    #if os(tvOS)
    static let ecke: CGFloat = 12
    static let balken: CGFloat = 6
    static let balkenRand: CGFloat = 14
    static let textAbstand: CGFloat = 10
    #else
    static let ecke: CGFloat = 9
    static let balken: CGFloat = 4
    static let balkenRand: CGFloat = 9
    static let textAbstand: CGFloat = 5
    #endif
}

extension View {
    /// Mediathek immer dunkel (Grund #07080A), auch im Hellmodus von iOS und macOS
    func oberflaechenGrund(_ farbe: Color = Palette.grund) -> some View {
        background(farbe.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
    }
}


/// Stark verkleinerte Fassung eines Bildes als Ersatz fuer `.blur` auf grossen Flaechen: einmal gerechnet und gemerkt,
/// beim Zeichnen nur hochskaliert (bilinear, dadurch weich)
enum Weichbild {
    nonisolated(unsafe) private static let ablage: NSCache<AnyObject, CGImage> = {
        let c = NSCache<AnyObject, CGImage>()
        c.countLimit = 64
        return c
    }()

    static func klein(_ bild: CGImage, breite: Int = 24) -> CGImage {
        if let k = ablage.object(forKey: bild) { return k }
        let hoehe = max(1, Int((Double(breite) * Double(bild.height) / Double(max(1, bild.width))).rounded()))
        guard let ctx = CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return bild }
        ctx.interpolationQuality = .high
        ctx.draw(bild, in: CGRect(x: 0, y: 0, width: breite, height: hoehe))
        guard let k = ctx.makeImage() else { return bild }
        ablage.setObject(k, forKey: bild)
        return k
    }
}


/// Einzige Stelle, die das Formatfeld der Titelliste liest: `TitelKurz.formate` (Server 2d73f82, Auftrag 68; Werte
/// `uhd`, `bluray`, `dvd`, bestes zuerst; fehlt ohne Fassung mit Video und bei aelteren Servern: dann wie bisher).
enum ListenFormat {
    static func werte(_ k: TitelKurz) -> [String]? { k.formate }
}
