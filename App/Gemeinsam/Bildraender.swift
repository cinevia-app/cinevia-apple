import CineviaEngine
import FilmhortProtokoll
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Bildraender pruefen (Befund Apple TV 15, Abschnitt 0, Wunsch des Owners): sicher sein, dass vom Film nichts
/// abgeschnitten wird. Aktiv zeigt die Wiedergabe einen Rahmen genau an der Kante des sichtbaren Videobilds (wie
/// `VideoLage` ihn aus Ebene und Anzeigegroesse misst), Eckmarken, auf Wunsch ein Pruefmuster mit Pfeilen, deren
/// Spitzen auf den vier Kanten des Bildes liegen (fehlt eine Spitze, schneidet der Fernseher ab: Overscan), und die
/// Zahlen dazu. Zur Kontrolle laesst sich die Ebene verschieben, verkleinern und vergroessern; die Messung folgt, die
/// Raender und `abgeschnitten` zeigen dann, was wirklich ausserhalb des Fensters laege.
///
/// Overscan-Ausgleich (Owner-Entscheidung 13.11.2026): "Speichern" legt die gefundene Korrektur je Geraet ab
/// (`BildAusgleich`, UserDefaults dieses Geraets); sie gilt dann fuer alle Wiedergaben, auch ohne die Pruefung.
/// Waehrend der Pruefung zeigt die Ebene die aktuellen Werte; "Beenden" verwirft, was nicht gespeichert ist.
/// "Zurücksetzen" stellt den Standard (100 % ohne Versatz) her und loescht die gespeicherte Korrektur.
@MainActor @Observable final class BildraenderPruefung {
    static let geteilt = BildraenderPruefung()

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let g = BildAusgleich.laden(defaults)
        gespeichert = g
        aktuell = g
    }

    var aktiv = false {
        didSet {
            guard aktiv != oldValue else { return }
            // Beenden verwirft, was nicht gespeichert ist
            if !aktiv { aktuell = gespeichert }
            VideoLage.geteilt.neuLegen()
        }
    }
    /// Pruefmuster (Raster, Mitte, Pfeile an allen vier Kanten)
    var muster = true
    /// Gespeicherte Korrektur dieses Geraets (Standard: keine)
    private(set) var gespeichert: BildAusgleich { didSet { if gespeichert != oldValue { VideoLage.geteilt.neuLegen() } } }
    /// Werte der Pruefung (aus der gespeicherten Korrektur, mit den Knoepfen veraendert)
    private(set) var aktuell: BildAusgleich { didSet { if aktuell != oldValue { VideoLage.geteilt.neuLegen() } } }

    /// Versatz der Ebene in Punkten, x nach rechts, y nach unten
    var versatzX: Double { aktuell.versatzX }
    var versatzY: Double { aktuell.versatzY }
    /// Groesse der Ebene in Prozent des Fensters (um die Mitte)
    var groesse: Double { aktuell.groesse }

    static let groesseBereich = BildAusgleich.groesseBereich
    static let versatzGrenze = BildAusgleich.versatzGrenze
    /// Schritte der Knoepfe
    static let versatzSchritt = 4.0
    static let groesseSchritt = 1.0

    /// Werte der Pruefung weichen vom Standard ab
    var veraendert: Bool { !aktuell.istStandard }
    /// Werte der Pruefung weichen von der gespeicherten Korrektur ab
    var ungespeichert: Bool { aktuell != gespeichert }
    /// Was die Ebene gerade nutzt: in der Pruefung die aktuellen Werte, sonst die gespeicherte Korrektur
    var wirksam: BildAusgleich { aktiv ? aktuell : gespeichert }

    /// Frame der Videoebene in `bounds` ihrer Ansicht. `yNachUnten`: false fuer AppKit (Ursprung unten links).
    func rahmen(in b: CGRect, yNachUnten: Bool = true) -> CGRect { wirksam.rahmen(in: b, yNachUnten: yNachUnten) }

    func setze(versatzX x: Double? = nil, versatzY y: Double? = nil, groesse g: Double? = nil) {
        aktuell = aktuell.mit(versatzX: x, versatzY: y, groesse: g)
    }

    /// Aktuelle Werte als Korrektur dieses Geraets speichern
    func speichern() {
        gespeichert = aktuell
        gespeichert.speichern(defaults)
    }

    /// Standard (100 %, ohne Versatz), auch die gespeicherte Korrektur
    func zuruecksetzen() {
        aktuell = .standard
        gespeichert = .standard
        BildAusgleich.standard.speichern(defaults)
    }

    /// Kurz fuer Tafel und Einstellungen: "Versatz 4, -8 · Größe 96 %"
    static func text(_ a: BildAusgleich) -> String {
        "Versatz \(zahl(a.versatzX)), \(zahl(a.versatzY)) · Größe \(zahl(a.groesse)) %"
    }

    static func json(_ a: BildAusgleich) -> JSONWert {
        .objekt(["versatz_x": .zahl(a.versatzX), "versatz_y": .zahl(a.versatzY), "groesse": .zahl(a.groesse),
                 "standard": .bool(a.istStandard)])
    }

    /// Fuer die Steuerung (`bildraender_lesen`/`_setzen`): Einstellung, Lage der Ebene und des Bildes, Raender,
    /// abgeschnittene Teile, gezeigtes Bild und Bildschirm
    func stand(gezeigt: BildGeometrie?) -> JSONWert {
        var o: [String: JSONWert] = [
            "aktiv": .bool(aktiv), "muster": .bool(muster),
            "versatz_x": .zahl(versatzX), "versatz_y": .zahl(versatzY), "groesse": .zahl(groesse),
            "veraendert": .bool(veraendert),
            // Overscan-Ausgleich je Geraet (Auftrag Engine 36): gespeichert, ob die Werte davon abweichen, was gilt
            "gespeichert": Self.json(gespeichert), "ungespeichert": .bool(ungespeichert),
            "ausgleich_gespeichert": .bool(!gespeichert.istStandard), "wirksam": Self.json(wirksam),
            "bildschirm": .text(Self.bildschirm()),
        ]
        if let g = gezeigt {
            o["quelle"] = .text("\(g.breite)x\(g.hoehe)")
            o["par"] = .text(g.par ?? g.parBild ?? "1:1")
            o["apertur"] = g.apertur.map { .text($0) } ?? (g.aperturBild.map { .text($0) } ?? .null)
            o["gezeigt"] = .text(Self.zahl(g.anzeigeBreite) + "x" + Self.zahl(g.anzeigeHoehe))
            o["gezeigt_kurz"] = .text(g.kurz)
        } else {
            o["gezeigt"] = .null
        }
        if let (m, _) = VideoLage.geteilt.messung() {
            let l = VideoLage.lage(m, anzeige: gezeigt.map { CGSize(width: $0.anzeigeBreite, height: $0.anzeigeHoehe) })
            o["fenster"] = .text("\(Int(m.fenster.width))x\(Int(m.fenster.height))")
            o["ebene"] = VideoLage.json(m.ebene)
            o["video"] = VideoLage.json(l.video)
            o["raender"] = .objekt(["links": .zahl(l.links), "rechts": .zahl(l.rechts), "oben": .zahl(l.oben), "unten": .zahl(l.unten)])
            o["abgeschnitten"] = .objekt(["links": .zahl(l.abgeschnitten.links), "rechts": .zahl(l.abgeschnitten.rechts),
                                          "oben": .zahl(l.abgeschnitten.oben), "unten": .zahl(l.abgeschnitten.unten)])
            o["nichts_abgeschnitten"] = .bool(l.abgeschnitten.keins)
            o["mittig"] = .bool(l.mittig)
        } else {
            o["ebene"] = .text("keine Videoebene im Fenster")
        }
        return .objekt(o)
    }

    /// Bildschirm in Pixeln mit Skalierung, etwa "3840x2160 px (Skalierung 2)"
    static func bildschirm() -> String {
        #if os(macOS)
        guard let s = NSScreen.main else { return "-" }
        let f = s.backingScaleFactor
        return "\(Int(s.frame.width * f))x\(Int(s.frame.height * f)) px (Skalierung \(zahl(f)))"
        #else
        let s = UIScreen.main
        return "\(Int(s.nativeBounds.width))x\(Int(s.nativeBounds.height)) px (Skalierung \(zahl(s.nativeScale)))"
        #endif
    }

    static func zahl(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
}

/// Rahmen, Eckmarken, Pruefmuster und Tafel ueber der Videoebene (in der Wiedergabe, solange die Pruefung aktiv ist)
struct BildraenderAnsicht: View {
    @Environment(PlaybackEngine.self) private var engine
    @State private var gezeigt: BildGeometrie?
    @State private var lage: VideoLage.Lage?
    @State private var messung: VideoLage.Messung?
    private var p: BildraenderPruefung { .geteilt }
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { g in
            let ursprung = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if let lage, let messung {
                    // Fensterpunkte (VideoLage) in Punkte dieser Ansicht
                    let video = lage.video.offsetBy(dx: -ursprung.x, dy: -ursprung.y)
                    let ebene = messung.ebene.offsetBy(dx: -ursprung.x, dy: -ursprung.y)
                    Zeichnung(video: video, ebene: ebene, muster: p.muster, linie: 1 / max(displayScale, 1))
                        .allowsHitTesting(false)
                }
                Tafel(lage: lage, messung: messung, gezeigt: gezeigt)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .task {
            // Zahlen zweimal je Sekunde (Ebene, gezeigtes Bild); die Ebene folgt Versatz und Groesse sofort
            while !Task.isCancelled {
                let d = await engine.diagnostics()
                gezeigt = d.displayedGeometrie
                messung = VideoLage.geteilt.messung()?.0
                lage = messung.map { VideoLage.lage($0, anzeige: gezeigt.map { CGSize(width: $0.anzeigeBreite, height: $0.anzeigeHoehe) }) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Rahmen 1 Pixel innen an der Kante des Videobilds, Eckmarken, Ebene gestrichelt, Pruefmuster
    struct Zeichnung: View {
        let video: CGRect
        let ebene: CGRect
        let muster: Bool
        let linie: CGFloat
        static let farbe = Color(red: 1, green: 0.2, blue: 0.8)
        static let ecke: CGFloat = 60

        var body: some View {
            Canvas { k, _ in
                // Ebene (gestrichelt), wenn sie vom Bild abweicht (Balken bei anderem Seitenverhaeltnis)
                if abs(ebene.width - video.width) > 1 || abs(ebene.height - video.height) > 1 {
                    k.stroke(Path(ebene.insetBy(dx: linie / 2, dy: linie / 2)), with: .color(.gray),
                             style: StrokeStyle(lineWidth: linie * 2, dash: [8, 6]))
                }
                if muster {
                    var raster = Path()
                    for i in 1..<10 {
                        let x = video.minX + video.width * CGFloat(i) / 10
                        let y = video.minY + video.height * CGFloat(i) / 10
                        raster.move(to: CGPoint(x: x, y: video.minY)); raster.addLine(to: CGPoint(x: x, y: video.maxY))
                        raster.move(to: CGPoint(x: video.minX, y: y)); raster.addLine(to: CGPoint(x: video.maxX, y: y))
                    }
                    k.stroke(raster, with: .color(.white.opacity(0.35)), lineWidth: linie)
                    // Pfeile: Spitze genau auf der Kante, je drei pro Seite (Mitte und Viertel)
                    let l = min(video.width, video.height) * 0.06
                    for t in [0.25, 0.5, 0.75] as [CGFloat] {
                        let x = video.minX + video.width * t, y = video.minY + video.height * t
                        // Weiss mit schwarzer Kontur: auf jedem Bildinhalt zu sehen
                        for p in [Self.pfeil(spitze: CGPoint(x: x, y: video.minY), richtung: CGVector(dx: 0, dy: -1), laenge: l),
                                  Self.pfeil(spitze: CGPoint(x: x, y: video.maxY), richtung: CGVector(dx: 0, dy: 1), laenge: l),
                                  Self.pfeil(spitze: CGPoint(x: video.minX, y: y), richtung: CGVector(dx: -1, dy: 0), laenge: l),
                                  Self.pfeil(spitze: CGPoint(x: video.maxX, y: y), richtung: CGVector(dx: 1, dy: 0), laenge: l)] {
                            k.fill(p, with: .color(.white))
                            k.stroke(p, with: .color(.black), lineWidth: linie * 2)
                        }
                    }
                    var mitte = Path()
                    mitte.move(to: CGPoint(x: video.midX - l, y: video.midY)); mitte.addLine(to: CGPoint(x: video.midX + l, y: video.midY))
                    mitte.move(to: CGPoint(x: video.midX, y: video.midY - l)); mitte.addLine(to: CGPoint(x: video.midX, y: video.midY + l))
                    k.stroke(mitte, with: .color(Self.farbe), lineWidth: linie * 2)
                }
                // Rahmen innen an der Kante: die aeussere Pixelreihe des Bildes, dahinter eine schwarze Reihe (Kontrast)
                k.stroke(Path(video.insetBy(dx: linie * 1.5, dy: linie * 1.5)), with: .color(.black), lineWidth: linie)
                k.stroke(Path(video.insetBy(dx: linie / 2, dy: linie / 2)), with: .color(Self.farbe), lineWidth: linie)
                // Eckmarken (dick, innen)
                let e = min(Self.ecke, video.width / 4, video.height / 4), d = linie * 4
                var ecken = Path()
                for (x, y, sx, sy) in [(video.minX, video.minY, 1.0, 1.0), (video.maxX, video.minY, -1.0, 1.0),
                                       (video.minX, video.maxY, 1.0, -1.0), (video.maxX, video.maxY, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                    ecken.addRect(CGRect(x: sx > 0 ? x : x - e, y: sy > 0 ? y : y - d, width: e, height: d))
                    ecken.addRect(CGRect(x: sx > 0 ? x : x - d, y: sy > 0 ? y : y - e, width: d, height: e))
                }
                k.fill(ecken, with: .color(Self.farbe))
                k.stroke(ecken, with: .color(.black), lineWidth: linie)
            }
        }

        static func pfeil(spitze s: CGPoint, richtung r: CGVector, laenge l: CGFloat) -> Path {
            // Dreieck mit der Spitze in s, Basis l hinter der Spitze (nach innen)
            let b = CGPoint(x: s.x - r.dx * l, y: s.y - r.dy * l)
            let q = CGVector(dx: -r.dy * l * 0.45, dy: r.dx * l * 0.45)
            var p = Path()
            p.move(to: s)
            p.addLine(to: CGPoint(x: b.x + q.dx, y: b.y + q.dy))
            p.addLine(to: CGPoint(x: b.x - q.dx, y: b.y - q.dy))
            p.closeSubpath()
            return p
        }
    }

    /// Zahlen und Knoepfe (Fernbedienung: Fokus und Klick; Touch; Maus)
    struct Tafel: View {
        let lage: VideoLage.Lage?
        let messung: VideoLage.Messung?
        let gezeigt: BildGeometrie?
        private var p: BildraenderPruefung { .geteilt }

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bildränder prüfen").font(.headline)
                ForEach(zeilen, id: \.self) { Text(verbatim: $0) }
                    .font(.system(.caption, design: .monospaced))
                Text("Sind alle Pfeilspitzen zu sehen, wird nichts abgeschnitten. Fehlt eine, schneidet der Bildschirm ab (Overscan). „Speichern“ behält die Korrektur für alle Wiedergaben auf diesem Gerät.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                knoepfe
            }
            .padding(16)
            .frame(maxWidth: Self.breite)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .kennung("bildraender")
            #if os(tvOS)
            .onExitCommand { p.aktiv = false }
            #endif
        }

        #if os(tvOS)
        static let breite: CGFloat = 900
        #else
        static let breite: CGFloat = 460
        #endif

        var zeilen: [String] {
            var z: [String] = []
            func f(_ x: CGFloat) -> String { BildraenderPruefung.zahl(Double(x)) }
            if let g = gezeigt {
                z.append("Quelle \(g.breite)×\(g.hoehe) · PAR \(g.par ?? g.parBild ?? "1:1") · Apertur \(g.apertur ?? g.aperturBild ?? "-")")
                z.append("Gezeigt \(BildraenderPruefung.zahl(g.anzeigeBreite))×\(BildraenderPruefung.zahl(g.anzeigeHoehe))")
            } else {
                z.append("Noch kein Bild gezeigt")
            }
            if let m = messung, let l = lage {
                z.append("Fenster \(f(m.fenster.width))×\(f(m.fenster.height)) · Ebene \(f(m.ebene.width))×\(f(m.ebene.height)) @ \(f(m.ebene.minX)),\(f(m.ebene.minY))")
                z.append("Video \(f(l.video.width))×\(f(l.video.height)) @ \(f(l.video.minX)),\(f(l.video.minY))")
                z.append("Ränder l\(f(l.links)) r\(f(l.rechts)) o\(f(l.oben)) u\(f(l.unten))")
                let a = l.abgeschnitten
                z.append(a.keins ? "Abgeschnitten: nichts"
                         : "ABGESCHNITTEN l\(f(a.links)) r\(f(a.rechts)) o\(f(a.oben)) u\(f(a.unten))")
            } else {
                z.append("Keine Videoebene im Fenster")
            }
            z.append("Bildschirm \(BildraenderPruefung.bildschirm())")
            z.append(BildraenderPruefung.text(p.aktuell))
            // Overscan-Ausgleich je Geraet: was gespeichert ist und ob die Werte davon abweichen
            z.append((p.gespeichert.istStandard ? "Gespeichert: nichts (100 %)" : "Gespeichert: " + BildraenderPruefung.text(p.gespeichert))
                     + (p.ungespeichert ? " · ÄNDERUNG NICHT GESPEICHERT" : ""))
            return z
        }

        var knoepfe: some View {
            let s = BildraenderPruefung.versatzSchritt, g = BildraenderPruefung.groesseSchritt
            return VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    knopf("arrow.left", "Nach links", "bildraender_links") { p.setze(versatzX: p.versatzX - s) }
                    knopf("arrow.right", "Nach rechts", "bildraender_rechts") { p.setze(versatzX: p.versatzX + s) }
                    knopf("arrow.up", "Nach oben", "bildraender_hoch") { p.setze(versatzY: p.versatzY - s) }
                    knopf("arrow.down", "Nach unten", "bildraender_runter") { p.setze(versatzY: p.versatzY + s) }
                    knopf("minus.magnifyingglass", "Kleiner", "bildraender_kleiner") { p.setze(groesse: p.groesse - g) }
                    knopf("plus.magnifyingglass", "Größer", "bildraender_groesser") { p.setze(groesse: p.groesse + g) }
                }
                HStack(spacing: 8) {
                    Button(p.muster ? "Muster aus" : "Muster an") { p.muster.toggle() }
                        .kennung("bildraender_muster")
                    Button("Speichern") { p.speichern() }
                        .disabled(!p.ungespeichert)
                        .kennung("bildraender_speichern")
                    Button("Zurücksetzen") { p.zuruecksetzen() }
                        .disabled(!p.veraendert && p.gespeichert.istStandard)
                        .kennung("bildraender_zuruecksetzen")
                    Button("Beenden") { p.aktiv = false }
                        .kennung("bildraender_beenden")
                }
            }
        }

        func knopf(_ bild: String, _ name: LocalizedStringKey, _ id: String, _ tun: @escaping () -> Void) -> some View {
            Button(action: tun) { Image(systemName: bild) }
                .accessibilityLabel(Text(name))
                .kennung(id)
                #if os(macOS)
                .buttonRepeatBehavior(.enabled)
                #endif
        }
    }
}
