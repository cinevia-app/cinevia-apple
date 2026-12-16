import CoreMedia
import Foundation
import Testing
@testable import CineviaEngine

/// Auftrag Engine 28, Punkt 2: am Apple TV brauchte das Einrichten des Wandlers fuer Running Man (720x576 nach Blade
/// Runner 1080p) 1,44 s, weil der Prozessor sein Modell fuer jede neue Groesse uebersetzt (Spike 7: "erste Einrichtung je
/// Groesse"). Das Aufsetzen wartete darauf, bevor der Feeder las. Jetzt liest und puffert der Feeder schon
/// (`WandlerZusage`), der Wandler haengt sich ein, sobald er fertig ist.
///
/// Nachgestellt mit einer Attrappe statt des Prozessors (im VM gibt es ihn nicht): die erste Einrichtung je Groesse
/// dauert 1,2 s, jede weitere 20 ms (wie der Cache des Systems).
@Suite("Wandler-Einrichtung beim Start", .serialized,
       .enabled(if: Testdaten.vorhanden && FileManager.default.fileExists(atPath: Testdaten.url("dvd_umgewandelt_169.mkv").path),
                "Testdaten/ fehlt: werkzeuge/testdateien.sh ausfuehren"))
struct WandlerEinrichtungTests {
    final class Fabrik: @unchecked Sendable {
        let lock = NSLock()
        var gesehen: Set<String> = []
        var protokoll: [(groesse: String, dauer: Double)] = []
        let kalt: Double
        init(kalt: Double) { self.kalt = kalt }
        /// Setzt der Test, sobald der Feeder ohne Wandler gepuffert hat (das Aufsetzen wartet also auf das Einrichten)
        var feederLiest: Bool { get { lock.withLock { _feederLiest } } set { lock.withLock { _feederLiest = newValue } } }
        private var _feederLiest = false

        /// Kalt: wenigstens `kalt` Sekunden und bis der Feeder liest (hoechstens 10 s). Frueher nur die feste Dauer: in der
        /// parallelen Suite (Hauptthread von anderen Tests belegt) war das Einrichten fertig, bevor das Aufsetzen danach
        /// fragte, und es gab nichts zu warten (kein `einrichtenMs`, nicht parallel; pruefung-51, nachweis3/4)
        func einrichten(_ vf: VideoFormat, _ modus: Glaettung) throws -> BildratenWandler {
            let g = "\(vf.dimensions.width)x\(vf.dimensions.height)"
            let neu = lock.withLock { gesehen.insert(g).inserted }
            let dauer = neu ? kalt : 0.02
            Thread.sleep(forTimeInterval: dauer)
            if neu { Self.warteAufFeeder(self) }
            lock.withLock { protokoll.append((g, dauer)) }
            let attrappe: BildratenWandler.ProzessorAttrappe = { _, _, _, fertig in fertig(nil) }
            return try BildratenWandler(format: vf, modus: modus, attrappe: attrappe)
        }

        static func warteAufFeeder(_ f: Fabrik) {
            let bis = Date().addingTimeInterval(10)
            while !f.feederLiest, Date() < bis { Thread.sleep(forTimeInterval: 0.005) }
        }
    }

    struct Ergebnis {
        var start: Wiedergabestart
        /// Groesste Zahl gelesener, noch nicht abgegebener Bilder, solange das Einrichten lief
        var gepuffertWaehrendEinrichten: Int
        var dauer: Double
    }

    /// Das Aufsetzen, in dem der Wandler eingerichtet wurde (sonst das erste): unter Last folgte ihm beim Release-Bau
    /// daneben ein weiteres Aufsetzen ("Sprung" auf 0) ohne Einrichten, und der Test nahm das letzte
    static func einrichtung(_ s: Wiedergabestart) -> Wiedergabestart.Aufsetzen? {
        s.aufsetzen.first { $0.einrichtenMs != nil } ?? s.aufsetzen.first
    }

    @MainActor
    private func oeffnen(_ e: PlaybackEngine, _ name: String, fabrik: Fabrik? = nil) async throws -> Ergebnis {
        let t0 = Date()
        fabrik?.feederLiest = false
        // Ein neuer Start ist da, wenn `wiedergabestart` waechst: `state` steht beim zweiten Oeffnen noch auf `.paused` vom
        // ersten Film, bis das neue `open` ankommt (in der parallelen Suite brach der Test dort nach 0,6 s ohne Start ab)
        let vorher = await e.diagnostics().wiedergabestart?.count ?? 0
        e.open(url: Testdaten.url(name))
        var gepuffert = 0
        for _ in 0..<2000 {
            try await Task.sleep(for: .milliseconds(10))
            let d = await e.diagnostics()
            if (d.wiedergabestart?.count ?? 0) > vorher, d.wiedergabestart?.last?.erstesBildMs != nil,
               e.state == .paused || e.state == .playing, !e.isSeeking { break }
            if d.wandler == nil { gepuffert = max(gepuffert, d.videoQueued) }
            if d.wandler == nil, d.videoQueued > 0, e.isSeeking { fabrik?.feederLiest = true }
        }
        let d = await e.diagnostics()
        // Unter Last (Release-Bau daneben, Last 35) kamen nach dem Oeffnen zwei Starts dazu, der letzte nur ein "Sprung"
        // auf 0 ohne Einrichten: massgeblich ist der neue Start, in dem der Wandler eingerichtet wurde
        let alle = d.wiedergabestart ?? []
        let neue = Array(alle.suffix(max(1, alle.count - vorher)))
        // Herkunft der Aufsetzen (1y (2)): je neuer Start Art und Aufsetzen mit Grund, Einrichten und Wandler-Zeit
        for s in neue {
            print("EINRICHTEN Start \(name): \(s.art), aufsetzen " + s.aufsetzen.map {
                "\($0.grund) \($0.zielS) s (einrichten \($0.einrichtenMs ?? -1) ms, wandler \($0.wandlerMs ?? -1) ms, parallel \($0.wandlerParallel ?? false))"
            }.joined(separator: "; ") + ", \(Zeitmessung.lastText)")
        }
        let start = try #require(neue.first { $0.aufsetzen.contains { $0.einrichtenMs != nil } } ?? neue.last)
        return Ergebnis(start: start, gepuffertWaehrendEinrichten: gepuffert, dauer: Date().timeIntervalSince(t0))
    }

    @Test("Zwei Groessen nacheinander: der Feeder liest, waehrend der Wandler eingerichtet wird")
    @MainActor
    func zweiGroessen() async throws {
        Zeitmessung.beobachten()
        let fabrik = Fabrik(kalt: 1.2)
        let e = PlaybackEngine()
        e.volume = 0
        e.glaettung = .niedrigeLatenz
        e.wandlerFabrik = { vf, modus, _ in try fabrik.einrichten(vf, modus) }
        defer { e.close() }

        // 1. 1280x720 (erste Groesse, kalt)
        let a = try await oeffnen(e, "kadenz_25p.mkv", fabrik: fabrik)
        // 2. 720x576 (neue Groesse, wieder kalt) wie Running Man nach Blade Runner
        let b = try await oeffnen(e, "dvd_umgewandelt_169.mkv", fabrik: fabrik)
        // 3. wieder 1280x720 (warm)
        let c = try await oeffnen(e, "kadenz_25p.mkv", fabrik: fabrik)
        for (n, x) in [("720p kalt", a), ("576p kalt", b), ("720p warm", c)] {
            let s = x.start, auf = Self.einrichtung(s)
            print("EINRICHTEN \(n): bereit \(s.bereitMs ?? -1) ms, wandler \(auf?.wandlerMs ?? -1) ms, einrichten \(auf?.einrichtenMs ?? -1) ms, "
                  + "parallel \(auf?.wandlerParallel ?? false), vorrat \(auf?.vorratMs ?? -1) ms, erstes Bild \(s.erstesBildMs ?? -1) ms, "
                  + "gepuffert \(x.gepuffertWaehrendEinrichten), weg \(s.weg), gesamt \(Int(x.dauer * 1000)) ms")
        }
        #expect(fabrik.protokoll.map(\.groesse) == ["1280x720", "720x576", "1280x720"], "\(fabrik.protokoll)")
        for x in [a, b] {
            let auf = try #require(Self.einrichtung(x.start))
            #expect(x.start.weg == "glaettung niedrigeLatenz")
            // Das Aufsetzen wartete auf das Einrichten, aber neben dem Lesen: der Feeder hatte schon Bilder gepuffert
            #expect(auf.wandlerParallel == true)
            #expect((auf.einrichtenMs ?? 0) >= 1150, "\(auf)")
            // Gepuffert und erstes Bild haengen an der Uhr (der Test sieht alle 10 ms nach, das erste Bild kommt nach dem
            // Vorrat): auf einem ausgelasteten Rechner nur ausgegeben (oben), sonst geprueft
            if Zeitmessung.ausgelastet {
                print("EINRICHTEN als Messung: gepuffert \(x.gepuffertWaehrendEinrichten), \(Zeitmessung.lastText)")
                continue
            }
            #expect(x.gepuffertWaehrendEinrichten > 0, "nichts gelesen, solange der Wandler eingerichtet wurde")
            // Erstes Bild bald nach dem Einrichten (lokal ist der Vorrat sofort da): nicht Einrichten + Vorrat nacheinander
            let fertig = (x.start.bereitMs ?? 0) + (auf.wandlerMs ?? 0)
            #expect((x.start.erstesBildMs ?? .infinity) - fertig < 300, "\(x.start), \(Zeitmessung.lastText)")
        }
        // Warm: kein spuerbares Warten
        let auf = try #require(c.start.aufsetzen.last)
        #expect((auf.wandlerMs ?? .infinity) < 200, "\(auf)")
        #expect(c.start.weg == "glaettung niedrigeLatenz")
    }

    @Test("Einrichten scheitert: ohne Glaettung neu aufsetzen, beim Spulen nicht wieder versuchen")
    @MainActor
    func einrichtenScheitert() async throws {
        final class Zaehler: @unchecked Sendable { let lock = NSLock(); var n = 0 }
        let z = Zaehler()
        let fabrik = Fabrik(kalt: 0.3)
        let e = PlaybackEngine()
        e.volume = 0
        e.glaettung = .niedrigeLatenz
        // Scheitert erst, wenn das Aufsetzen schon liest (wie `zweiGroessen`): sonst kam der Fehler unter Last vor dem
        // Aufsetzen an, das dann gleich ohne Glaettung lief, ohne neu aufzusetzen (Weg `vorherFertig` unten)
        e.wandlerFabrik = { _, _, _ in
            z.lock.withLock { z.n += 1 }
            Thread.sleep(forTimeInterval: 0.3)
            Fabrik.warteAufFeeder(fabrik)
            throw GlaettungFehler.prozessor("Attrappe scheitert")
        }
        defer { e.close() }
        let x = try await oeffnen(e, "kadenz_25p.mkv", fabrik: fabrik)
        #expect(x.start.weg == "normal", "\(x.start)")
        #expect(x.start.aufsetzen.map(\.grund).contains("Glaettung nicht eingerichtet"), "\(x.start.aufsetzen)")
        #expect(e.glaettungAktiv == .aus)
        #expect(e.glaettungProblem?.contains("Attrappe scheitert") == true, "\(e.glaettungProblem ?? "-")")
        #expect(e.state == .paused)
        e.seek(to: 10)
        for _ in 0..<300 where e.isSeeking || e.state != .paused { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(z.lock.withLock { z.n } == 1, "nach dem Spulen erneut eingerichtet")
        #expect(e.glaettungProblem?.contains("Attrappe scheitert") == true)
    }

    /// Herkunft von 1y (2): unter Last stand im Start nur das Aufsetzen "Sprung" auf 0 (das erste Aufsetzen nach `open`
    /// heisst so, wenn es nicht an einer Weiterschauen-Stelle beginnt) ohne Einrichten. Der Hauptthread war von anderen
    /// Tests belegt, das Aufsetzen kam erst nach dem Einrichten dran und musste nicht warten. Nachgestellt, indem der Test
    /// den Hauptthread blockiert, bis das Einrichten fertig (bzw. gescheitert) ist: kein `einrichtenMs`, kein Neuaufsetzen.
    @Test("Einrichten vor dem Aufsetzen fertig: kein Warten, bei Fehler gleich ohne Glaettung", arguments: [false, true])
    @MainActor
    func vorherFertig(scheitert: Bool) async throws {
        final class Signal: @unchecked Sendable { let lock = NSLock(); var fertig = false }
        let sig = Signal()
        let e = PlaybackEngine()
        e.volume = 0
        e.glaettung = .niedrigeLatenz
        e.wandlerFabrik = { vf, modus, _ in
            defer { sig.lock.withLock { sig.fertig = true } }
            Thread.sleep(forTimeInterval: 0.2)
            if scheitert { throw GlaettungFehler.prozessor("Attrappe scheitert") }
            return try BildratenWandler(format: vf, modus: modus, attrappe: { _, _, _, fertig in fertig(nil) })
        }
        defer { e.close() }
        let vorher = await e.diagnostics().wiedergabestart?.count ?? 0
        e.open(url: Testdaten.url("kadenz_25p.mkv"))
        // Bis das Format feststeht und das Einrichten beginnt, laeuft das Oeffnen auf dem Hauptthread weiter; danach
        // blockieren, bis das Einrichten fertig ist (so wie ein belegter Hauptthread in der parallelen Suite)
        for _ in 0..<500 where e.glaettungEntscheidung == nil { try await Task.sleep(for: .milliseconds(1)) }
        guard Self.blockiere({ sig.lock.withLock { sig.fertig } }) else {
            // Unter starker Last war das Einrichten nach 2 s nicht fertig: dann ist der Weg nicht nachgestellt (der
            // Hauptthread soll die parallele Suite nicht laenger aufhalten)
            print("EINRICHTEN vorher fertig: nicht nachgestellt, Einrichten nach 2 s nicht fertig, \(Zeitmessung.lastText)")
            return
        }
        for _ in 0..<1000 {
            try await Task.sleep(for: .milliseconds(10))
            let d = await e.diagnostics()
            if (d.wiedergabestart?.count ?? 0) > vorher, d.wiedergabestart?.last?.erstesBildMs != nil, e.state == .paused, !e.isSeeking { break }
        }
        let start = try #require(await e.diagnostics().wiedergabestart?.last)
        print("EINRICHTEN vorher fertig (scheitert \(scheitert)): \(start.art), weg \(start.weg), aufsetzen "
              + start.aufsetzen.map { "\($0.grund) \($0.zielS) s, einrichten \($0.einrichtenMs ?? -1) ms, wandler \($0.wandlerMs ?? -1) ms" }.joined(separator: "; "))
        #expect(start.aufsetzen.map(\.grund) == ["Sprung"], "\(start.aufsetzen)")
        let auf = try #require(start.aufsetzen.first)
        #expect(auf.einrichtenMs == nil && auf.wandlerParallel == nil, "nichts zu warten: \(auf)")
        #expect((auf.wandlerMs ?? .infinity) < 100, "\(auf)")
        if scheitert {
            #expect(start.weg == "normal")
            #expect(e.glaettungProblem?.contains("Attrappe scheitert") == true, "\(e.glaettungProblem ?? "-")")
        } else {
            #expect(start.weg == "glaettung niedrigeLatenz")
            #expect(e.glaettungAktiv == .niedrigeLatenz)
        }
    }

    /// Blockiert den aufrufenden Thread (hier den Hauptthread), bis `fertig` gilt (hoechstens 2 s), und 50 ms danach
    static func blockiere(_ fertig: () -> Bool) -> Bool {
        let bis = Date().addingTimeInterval(2)
        while !fertig(), Date() < bis { Thread.sleep(forTimeInterval: 0.005) }
        Thread.sleep(forTimeInterval: 0.05)
        return fertig()
    }

    @Test("Konfiguration je Quelle wie im Wandler: Arbeitsgroesse und Zwischenbilder")
    func konfiguration() {
        let k = { (b: Int, h: Int, fps: Double, a: Bildklasse?) in
            BildratenWandler.konfiguration(GlaettungsQuelle(breite: b, hoehe: h, fps: fps), modus: .niedrigeLatenz, arbeitsgroesse: a, raster: .frei)
        }
        // Running Man umgewandelt: passt in 720p, bleibt 720x576; 25 -> 50 ein Zwischenbild
        #expect(k(720, 576, 25, .p720) == WandlerKonfiguration(modus: .niedrigeLatenz, breite: 720, hoehe: 576, zwischenbilder: 1))
        // Blade Runner 1080p 23,976 in Arbeitsgroesse 720p: wie die Probe (1280x720, 2 Zwischenbilder), also warm
        #expect(k(1920, 1080, 24000.0 / 1001, .p720) == WandlerKonfiguration(modus: .niedrigeLatenz, breite: 1280, hoehe: 720, zwischenbilder: 2))
        // Breitbild 2,40:1 in 720p: eigene Groesse, beim ersten Mal kalt
        #expect(k(1920, 800, 24000.0 / 1001, .p720)?.hoehe == 534)
        #expect(k(1920, 1080, 25, nil) == WandlerKonfiguration(modus: .niedrigeLatenz, breite: 1920, hoehe: 1080, zwischenbilder: 1))
        // Ab 48 Bildern/s kein Wandler
        #expect(k(1920, 1080, 50, nil) == nil)
        // Seit 4948628 gilt eine Arbeitsgroesse in beiden Modi (2160p mit hoheQualitaet am Mac und iPad); ob es eine gibt,
        // entscheidet die Automatik (1080p mit hoheQualitaet: keine, ArbeitsgroesseTests)
        let hq = BildratenWandler.konfiguration(GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 24), modus: .hoheQualitaet, arbeitsgroesse: nil)
        #expect(hq?.breite == 1920 && hq?.zwischenbilder == 0)
        let hq4k = BildratenWandler.konfiguration(GlaettungsQuelle(breite: 3840, hoehe: 2160, fps: 24), modus: .hoheQualitaet, arbeitsgroesse: .p1080)
        #expect(hq4k == WandlerKonfiguration(modus: .hoheQualitaet, breite: 1920, hoehe: 1080, zwischenbilder: 0))
    }

    @Test("Vorwaermen: jede Konfiguration einmal, nacheinander, nicht neben der Wiedergabe")
    @MainActor
    func vorwaermen() async throws {
        final class Protokoll: @unchecked Sendable { let lock = NSLock(); var k: [WandlerKonfiguration] = []; var gleichzeitig = 0; var laufend = 0 }
        let p = Protokoll()
        let e = PlaybackEngine()
        e.glaettung = .niedrigeLatenz
        e.vorwaermer = { k in
            p.lock.withLock { p.laufend += 1; p.gleichzeitig = max(p.gleichzeitig, p.laufend) }
            Thread.sleep(forTimeInterval: 0.05)
            p.lock.withLock { p.laufend -= 1; p.k.append(k) }
            return 0.05
        }
        let sd = GlaettungsQuelle(breite: 720, hoehe: 576, fps: 25)
        let hd = GlaettungsQuelle(breite: 1920, hoehe: 1080, fps: 24000.0 / 1001)
        let neu = e.vorwaermen([sd, hd, sd])
        #expect(neu.count == 2)
        // Schon eingereiht: nichts Neues
        #expect(e.vorwaermen([hd]).isEmpty)
        for _ in 0..<100 where p.lock.withLock({ p.k.count }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(p.lock.withLock { p.k.map(\.description) } == ["niedrigeLatenz 720x576 n=1", "niedrigeLatenz 1920x1080 n=2"])
        #expect(p.lock.withLock { p.gleichzeitig } == 1)
        // Erledigt: kein zweites Mal
        #expect(e.vorwaermen([sd, hd]).isEmpty)
        #expect(e.vorwaermProtokoll.count == 2, "\(e.vorwaermProtokoll)")
        // Fester Modus aus: nichts
        e.glaettung = .aus
        #expect(e.vorwaermen([GlaettungsQuelle(breite: 1280, hoehe: 536, fps: 24)]).isEmpty)
    }
}
