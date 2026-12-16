#if DEBUG || TESTBETRIEB
import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Messlauf ohne Menschen (Auftrag Engine 53; nur Debug und Release-Test, nie im App-Store-Build). Der Owner-Vertreter
/// startet die App per `devicectl device process launch … -- -diag.abspielen <titel> -diag.dauer 120 -diag.protokoll 1`,
/// die App spielt (oder oeffnet eine Seite), schreibt Messwerte und Ereignisse nach `Documents/Diagnose` und am Ende
/// `letzter-lauf.json`; `werkzeuge/geraet-messen.sh` holt den Ordner ab. Startargumente in docs/geraetetest.md
/// („Messlauf ohne Menschen“), Bausteine ohne Oberflaeche in CineviaEngine/Diagnose/MesslaufProtokoll.swift.
///
/// Ohne `-diag.`-Argument tut diese Datei nichts.
/// Einmal-Schalter fuer Fristen (wer zuerst kommt, gewinnt)
final class Einmal: @unchecked Sendable {
    private let lock = NSLock()
    private var gesetzt = false
    func zuerst() -> Bool { lock.withLock { defer { gesetzt = true }; return !gesetzt } }
}

/// Schreibt `letzter-lauf.json` mit "haengt", wenn der Hauptthread ueber 15 s kein Lebenszeichen gibt (Beobachter alle
/// 250 ms). Laeuft auf einer eigenen Warteschlange; haelt das System die ganze App an, hilft er nicht (dafuer die
/// Hintergrundaufgabe und das Host-Skript).
final class HauptthreadWaechter: @unchecked Sendable {
    private let lock = NSLock()
    private var letzter = ProcessInfo.processInfo.systemUptime
    private var zuletzt: DiagnoseZusammenfassung?
    private var datei: URL?
    private var timer: DispatchSourceTimer?
    private var beendet = false
    static let grenzeS = 15.0

    func starten(datei: URL) {
        lock.withLock { self.datei = datei; letzter = ProcessInfo.processInfo.systemUptime }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.pruefen() }
        t.resume()
        lock.withLock { timer = t }
    }

    func herzschlag() { lock.withLock { letzter = ProcessInfo.processInfo.systemUptime } }
    func stand(_ z: DiagnoseZusammenfassung) { lock.withLock { zuletzt = z } }

    func fertig() {
        lock.withLock {
            beendet = true
            timer?.cancel()
            timer = nil
        }
    }

    private func pruefen() {
        let (z, d, still) = lock.withLock { (zuletzt, datei, ProcessInfo.processInfo.systemUptime - letzter) }
        guard !lock.withLock({ beendet }), still > Self.grenzeS, var z, let d else { return }
        z.ergebnis = "haengt"
        z.hauptthreadStillS = still.rounded()
        z.aktualisiert = ISO8601DateFormatter().string(from: Date())
        try? DiagnoseAuswertung.schreibe(z, nach: d)
        print("DIAG haengt: Hauptthread steht seit \(Int(still)) s (Phase \(z.phase ?? "-"))")
    }
}

@MainActor
final class DiagnoseLauf {
    static private(set) var aktiv: DiagnoseLauf?

    let auftrag: DiagnoseAuftrag
    let fassade: AppFassade
    let engine: PlaybackEngine
    let sitzung: Sitzung
    let server: ServerVerbindung
    let oberflaeche: Oberflaeche
    let ordner: URL
    let beginn = Date()
    private var protokoll: MesslaufProtokoll?
    private var auswertung: DiagnoseAuswertung
    private var bilder = 0
    private var bilderTask: Task<Void, Never>?
    private var beobachter: Task<Void, Never>?
    /// Schritte nach dem Start (Versatz, Spulen, Kapitel; Auftrag Engine 54) und Messungen nacheinander
    private var schritte: Task<Void, Never>?
    private var messKette: Task<Void, Never>?
    /// Grenzen der Clips der Playlist (Sekunden): dort misst der Lauf den Versatz noch einmal
    private var clipGrenzen: [Double] = []
    private var gemesseneGrenzen: Set<Double> = []
    private let waechter = HauptthreadWaechter()
    /// Ereignisse vor dem Kopf (der wartet auf den Server): danach in Reihenfolge, damit der Kopf die erste Zeile bleibt
    private var vorKopf: [(DiagnoseEreignis, Date)]? = []

    static func starten(fassade: AppFassade, engine: PlaybackEngine, sitzung: Sitzung, server: ServerVerbindung,
                        oberflaeche: Oberflaeche) {
        guard aktiv == nil, let a = DiagnoseAuftrag.aus(ProcessInfo.processInfo.arguments) else { return }
        let l = DiagnoseLauf(a, fassade: fassade, engine: engine, sitzung: sitzung, server: server, oberflaeche: oberflaeche)
        aktiv = l
        Task { @MainActor in
            await l.laufen()
            aktiv = nil
        }
    }

    private init(_ a: DiagnoseAuftrag, fassade: AppFassade, engine: PlaybackEngine, sitzung: Sitzung, server: ServerVerbindung,
                 oberflaeche: Oberflaeche) {
        auftrag = a
        self.fassade = fassade
        self.engine = engine
        self.sitzung = sitzung
        self.server = server
        self.oberflaeche = oberflaeche
        ordner = Self.diagnoseOrdner()
        auswertung = DiagnoseAuswertung(art: a.art, titelId: a.titel, dateiId: a.fassung,
                                        seite: a.titel == nil ? a.seite : nil)
    }

    /// `Documents/Diagnose`; ist Documents nicht beschreibbar (tvOS am Geraet kann das verweigern), `Library/Caches/Diagnose`.
    /// Das Host-Skript sucht an beiden Stellen.
    static func diagnoseOrdner() -> URL {
        let fm = FileManager.default
        for basis in [fm.urls(for: .documentDirectory, in: .userDomainMask).first, fm.urls(for: .cachesDirectory, in: .userDomainMask).first] {
            guard let b = basis else { continue }
            let o = b.appendingPathComponent("Diagnose", isDirectory: true)
            let probe = o.appendingPathComponent(".schreibprobe")
            if (try? fm.createDirectory(at: o, withIntermediateDirectories: true)) != nil,
               (try? Data().write(to: probe)) != nil {
                try? fm.removeItem(at: probe)
                return o
            }
        }
        return fm.temporaryDirectory.appendingPathComponent("Diagnose", isDirectory: true)
    }

    var ergebnisDatei: URL { ordner.appendingPathComponent("letzter-lauf.json") }

    // MARK: Ablauf

    private func laufen() async {
        log("START \(auftrag.art) ordner=\(ordner.path) argumente=\(Self.diagArgumente.joined(separator: " "))")
        FortschrittMelder.ruht = !auftrag.fortschritt
        Self.wachHalten(true)
        // Haelt das System die App im Hintergrund an (Geraet schlaeft, Bildschirmschoner), bleiben ~30 s: dann den Stand
        // mit "abgebrochen" schreiben statt ewig "laeuft" (Messlauf Engine 53, Blu-ray am A10X zweimal haengen geblieben)
        let hintergrund = Self.hintergrundAufgabe { [weak self] in self?.vomSystemAngehalten() }
        defer {
            FortschrittMelder.ruht = false
            Self.wachHalten(false)
            Self.hintergrundEnde(hintergrund)
            waechter.fertig()
        }
        let zustand = Self.appZustand()
        auswertung.appZustandBeimStart = zustand
        auswertung.appZustand = zustand
        auswertung.fehler += auftrag.maengel
        auswertung.wachMin = auftrag.wach
        phase("start")

        if auftrag.protokoll {
            do {
                protokoll = try MesslaufProtokoll(ordner: ordner, name: MesslaufProtokoll.name(zeit: beginn, titel: auftrag.titel ?? auftrag.seite),
                                                  beginn: beginn)
                auswertung.protokoll = protokoll?.datei.lastPathComponent
            } catch {
                auswertung.fehler.append("Protokoll nicht anlegbar: \(error.localizedDescription)")
            }
        }
        // Ergebnisdatei gleich anlegen (mit dem Namen des Protokolls): bricht der Lauf ab, steht dort "laeuft", die Phase
        // und der letzte Stand; der Beobachter schreibt ihn alle 5 s neu, der Waechter auch bei stehendem Hauptthread
        zwischenstand()
        waechter.starten(datei: ergebnisDatei)
        beobachter = Task { @MainActor [weak self] in await self?.beobachten() }
        // Kopf als erste Zeile (wartet hoechstens 20 s auf den Server, fuer Name, Version und Fassung)
        phase("server")
        let titelDaten = await kopfSchreiben(titel: auftrag.titel)
        ereignis("app_zustand", text: zustand)
        // Bildschirmschoner, Ruhezustand: auf einen aktiven Zustand warten, aber nicht ewig. Bleibt die App im Hintergrund,
        // haelt das System sie bald an; dann gleich als kein_start melden, solange sie noch schreiben darf
        phase("aktiv_warten")
        let aktivBeiStart = await warteAufAktiv(sekunden: auftrag.warten)
        if !aktivBeiStart {
            ereignis("app_nicht_aktiv", text: "nach \(Int(auftrag.warten)) s: \(Self.appZustand())")
            auswertung.systemSchlief = true
            fehler("App nicht aktiv nach \(Int(auftrag.warten)) s (\(Self.appZustand())): Geraet schlaeft oder Bildschirmschoner; "
                   + "Geraet aufwecken und neu starten")
            beobachter?.cancel()
            abschliessen("kein_start")
            await wachBleiben()
            return
        }
        if let s = auftrag.bilderAlle { bilderTask = Task { @MainActor [weak self] in await self?.bilderSchleife(alle: s) } }

        let ergebnis: String
        if let titel = auftrag.titel {
            ergebnis = await abspielen(titel, daten: titelDaten)
        } else if let seite = auftrag.seite {
            phase("seite")
            ergebnis = await seiteOeffnen(seite) ? "ok" : "fehler"
            if ergebnis == "ok" { await warte(auftrag.dauer ?? DiagnoseAuftrag.seitenDauer) }
        } else {
            // Nur -diag.protokoll/-diag.bilder: Protokoll der Wiedergaben, die waehrend der Dauer laufen
            phase("laeuft")
            await warte(auftrag.dauer ?? DiagnoseAuftrag.seitenDauer)
            ergebnis = "ok"
        }
        beobachter?.cancel()
        bilderTask?.cancel()
        if auftrag.bilderAlle != nil { await bild() }
        abschliessen(ergebnis)
        await wachBleiben()
    }

    /// Nach dem Lauf im Vordergrund bleiben und Bildschirmschoner/Ruhezustand verhindern (`-diag.wach`, Standard 15 min),
    /// damit der naechste Lauf ein waches Geraet findet (Buero-Apple-TV 12.12.2026: zweiter Lauf `kein_start`)
    private func wachBleiben() async {
        guard auftrag.wach > 0 else { return }
        Self.wachHalten(true)
        log("WACH \(Int(auftrag.wach)) min im Vordergrund")
        let bis = Date().addingTimeInterval(auftrag.wach * 60)
        while Date() < bis, !Task.isCancelled, Self.aktiv === self || Self.aktiv == nil {
            Self.wachHalten(true)
            try? await Task.sleep(for: .seconds(5))
        }
        Self.wachHalten(false)
        log("WACH vorbei")
    }

    /// Fassung aus -diag.fassung: Datei-ID einer Fassung (`dat-…`, `fassungen[].id` aus GET /titel) oder ein Speicherort
    /// (`ort-…`) einer Fassung. Unbekannt: Fehler mit den vorhandenen Fassungen (statt format_nicht_verfuegbar vom Server).
    static func fassungAufloesen(_ wunsch: String, titel t: Titel) -> (datei: String?, hinweis: String?, fehler: String?) {
        if t.fassungen.contains(where: { $0.id == wunsch }) { return (wunsch, nil, nil) }
        if let f = t.fassungen.first(where: { $0.speicherorte.contains { $0.id == wunsch } }) {
            return (f.id, "\(wunsch) ist ein Speicherort der Fassung \(f.id); spielt \(f.id)", nil)
        }
        let liste = t.fassungen.map { f in
            "\(f.id) (\(f.technik.container.rawValue)\(f.technik.video.map { " \($0.breite)x\($0.hoehe)" } ?? ""), Orte "
                + f.speicherorte.map(\.id).joined(separator: ",") + ")"
        }.joined(separator: "; ")
        return (nil, nil, "Fassung \(wunsch) gibt es bei \(t.id) nicht; vorhanden: \(liste.isEmpty ? "keine" : liste)")
    }

    /// Titel spielen, Dauer abwarten (oder bis zum Ende), Wiedergabe beenden, Startbildschirm
    private func abspielen(_ titel: String, daten: Titel?) async -> String {
        phase("abspielen")
        var datei = auftrag.fassung
        if let w = auftrag.fassung, let t = daten {
            let r = Self.fassungAufloesen(w, titel: t)
            if let h = r.hinweis { ereignis("fassung", text: h) }
            if let f = r.fehler {
                fehler(f)
                await zumStart()
                return "kein_start"
            }
            datei = r.datei
            auswertung.dateiId = datei
        }
        ereignis("start", text: "titel \(titel)\(datei.map { " fassung \($0)" } ?? "")\(auftrag.ab.map { " ab \($0) s" } ?? "")"
                 + " hls_abbild=\(HLSAbbild.eingeschaltet ? "an" : "aus")")
        oberflaeche.einstellungen = false
        oberflaeche.pfad = [.mediathek, .titel(titel)]
        // Der Start wartet selbst auf Server (bis serverWarteS) und Quelle (bis 65 s); mehr als 150 s heisst: er haengt
        let start: Result<Void, Error>? = await Self.mitFrist(150) { [self] in
            do {
                _ = try await fassade.starte(Wiedergabeauftrag(quelle: .titel(id: titel, datei: datei), position: auftrag.ab, autoplay: true))
                return .success(())
            } catch { return .failure(error) }
        }
        let startFehler: String? = switch start {
        case nil: "Start haengt (nach 150 s keine Antwort)"
        case .failure(let e)?: (e as? SteuerFehler).map { "\($0.code): \($0.meldung)" } ?? "\(e)"
        case .success?: nil
        }
        if let text = startFehler {
            fehler("Start gescheitert: \(text)")
            if Self.appZustand() != "aktiv" { auswertung.systemSchlief = true }
            aushandelnMerken()
            await zumStart()
            return "kein_start"
        }
        aushandelnMerken()
        wegMerken(anlass: "start")
        tonwegMerken()
        clipGrenzen = await engine.clipGrenzen
        if !clipGrenzen.isEmpty { ereignis("clips", text: clipGrenzen.map { String(format: "%.1f", $0) }.joined(separator: " ")) }
        schritte = Task { @MainActor [weak self] in await self?.schritteAusfuehren() }
        phase("laeuft")
        let ende = auftrag.dauer.map { Date().addingTimeInterval($0) }
        // Bis zur Dauer oder bis die Wiedergabe von selbst endet (ohne Dauer hoechstens 4 h)
        let grenze = ende ?? Date().addingTimeInterval(4 * 3600)
        while Date() < grenze, sitzung.spielt {
            if case .ended = engine.state { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        schritte?.cancel()
        // Laufende Messung noch abwarten (hoechstens 30 s), damit sie in der Zusammenfassung steht
        if let k = messKette { _ = await Self.mitFrist(30) { await k.value } }
        phase("beenden")
        var ergebnis = "ok"
        if case .failed(let m) = engine.state {
            fehler("Wiedergabe: \(m)")
            ergebnis = "fehler"
        } else if !sitzung.spielt, let e = ende, Date() < e.addingTimeInterval(-1) {
            ereignis("vorzeitig_beendet", position: engine.currentTime)
        }
        ereignis("ende", text: ende != nil && Date() >= ende! ? "dauer erreicht" : "von selbst (\(Self.zustandKurz(engine.state)))",
                 position: engine.currentTime)
        if sitzung.spielt { sitzung.schliessen(engine: engine) }
        await zumStart()
        return ergebnis
    }

    /// Nach dem Lauf: Startbildschirm (oder die mit -diag.seite gewuenschte Seite)
    private func zumStart() async {
        phase("startseite")
        let ziel = auftrag.seite ?? "start"
        // Laden der Listen hat keine eigene Frist: hoechstens 30 s, dann weiter zur Zusammenfassung
        if await Self.mitFrist(30, { [self] in await seiteOeffnen(ziel) }) == nil { fehler("Seite \(ziel) nach 30 s nicht offen") }
    }

    @discardableResult
    private func seiteOeffnen(_ seite: String) async -> Bool {
        do {
            if seite.hasPrefix("titel:") {
                _ = try await fassade.mitServerVerbindung { try await self.fassade.navigiere(Navigation(titelId: String(seite.dropFirst(6)))) }
            } else if seite == "einstellungen" {
                _ = try await fassade.navigiere(Navigation(bildschirm: "einstellungen"))
            } else if let b = Oberflaeche.Bereich(rawValue: seite) {
                if sitzung.spielt { sitzung.schliessen(engine: engine) }
                _ = try await fassade.navigiere(Navigation(bildschirm: "mediathek"))
                oberflaeche.bereich = b
            } else {
                fehler("Seite \(seite) gibt es nicht")
                return false
            }
            ereignis("seite", text: "\(seite) → \(fassade.ansichtLink())")
            return true
        } catch {
            fehler("Seite \(seite): \((error as? SteuerFehler).map { "\($0.code): \($0.meldung)" } ?? "\(error)")")
            return false
        }
    }

    // MARK: Beobachten

    /// Je Sekunde die Messwerte, alle 250 ms Zustand, Stocker, Weg, Rueckfall und App-Zustand
    private func beobachten() async {
        var letzteMessung: WiedergabeMesswerte?
        var zustand = "\(engine.state)"
        var puffert = engine.isBuffering
        var stockerBeginn: Date?
        var hls = engine.hlsSpieler != nil
        var rueckfall = engine.hlsRueckfall
        var app = Self.appZustand()
        var ersteSpielt: Date?
        var takt = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            takt += 1
            waechter.herzschlag()
            if ersteSpielt == nil, case .playing = engine.state { ersteSpielt = Date() }
            if let m = engine.messwerte, m != letzteMessung {
                letzteMessung = m
                auswertung.messwerte(m)
                protokoll?.messwerte(m)
            }
            let z = "\(engine.state)"
            if z != zustand {
                zustand = z
                if case .failed(let m) = engine.state { fehler("Engine: \(m)") } else { ereignis("zustand", text: Self.zustandKurz(engine.state), position: engine.currentTime) }
            }
            if engine.isBuffering != puffert {
                puffert = engine.isBuffering
                if puffert {
                    stockerBeginn = Date()
                    ereignis("stocker_beginn", position: engine.currentTime)
                } else if let b = stockerBeginn {
                    let ms = Date().timeIntervalSince(b) * 1000
                    // Anlauf: Puffer fuellt sich nach dem Sprung an die Startstelle (bis 5 s nach dem ersten Spielen)
                    let anlauf = ersteSpielt.map { b.timeIntervalSince($0) < DiagnoseAuswertung.anlaufS } ?? true
                    auswertung.stockerEnde(ms: ms, imAnlauf: anlauf)
                    ereignis(anlauf ? "stocker_anlauf" : "stocker", position: engine.currentTime, dauerMs: ms.rounded())
                    stockerBeginn = nil
                }
            }
            if (engine.hlsSpieler != nil) != hls {
                hls = engine.hlsSpieler != nil
                wegMerken(anlass: "wechsel")
            }
            if engine.tonweg.rawValue != auswertung.tonweg { tonwegMerken() }
            if let p = engine.begleittonProblem, p != begleittonProblem {
                begleittonProblem = p
                fehler("Begleitton: \(p)")
            }
            clipWechselPruefen()
            if engine.hlsRueckfall != rueckfall {
                rueckfall = engine.hlsRueckfall
                if let r = rueckfall {
                    auswertung.rueckfall = r
                    ereignis("rueckfall", text: r, position: engine.currentTime)
                    wegMerken(anlass: "rueckfall")
                }
            }
            let a = Self.appZustand()
            if a != app {
                app = a
                auswertung.appZustand = a
                ereignis("app_zustand", text: a)
            }
            if takt % 20 == 0 { zwischenstand() }
        }
    }

    private var begleittonProblem: String?
    private var letztePosition: Double?

    /// Tonweg (Auftrag Engine 54, Punkt 5): Begleitton eigene Engine/HLS, DTS-Kern, Ton aus derselben Datei
    private func tonwegMerken() {
        let w = engine.tonweg.rawValue
        guard w != auswertung.tonweg else { return }
        auswertung.tonweg = w
        let spur = engine.tracks.first { $0.number == engine.selectedAudioTrack }
        ereignis("tonweg", text: w + (spur.map { " (\($0.codec) \($0.language)\($0.name.map { " " + $0 } ?? ""))" } ?? ""),
                 position: engine.currentTime)
    }

    /// Ueberschreitet die Wiedergabe eine Clip-Grenze der Playlist (ohne Sprung), Ereignis und Versatz an der Grenze
    private func clipWechselPruefen() {
        let jetzt = engine.currentTime
        defer { letztePosition = engine.isSeeking ? nil : jetzt }
        guard let vorher = letztePosition, !engine.isSeeking, jetzt > vorher, jetzt - vorher < 2 else { return }
        for g in clipGrenzen where vorher < g && g <= jetzt && !gemesseneGrenzen.contains(g) {
            gemesseneGrenzen.insert(g)
            ereignis("clip_wechsel", position: g)
            versatzMerken("clip_wechsel", bei: max(0, g - 2))
        }
    }

    /// Nach dem Start: Versatz messen, nach `schritt` s spulen (`-diag.spulen`), nach weiteren `schritt` s Kapitelsprung
    /// (`-diag.kapitel`), jeweils danach wieder messen
    private func schritteAusfuehren() async {
        guard await warteBisSpielt(30) else { return }
        try? await Task.sleep(for: .seconds(2))
        versatzMerken("start")
        if let ziel = auftrag.spulen {
            try? await Task.sleep(for: .seconds(auftrag.schritt))
            guard !Task.isCancelled, sitzung.spielt else { return }
            ereignis("spulen", text: String(format: "von %.1f nach %.1f s", engine.currentTime, ziel), position: engine.currentTime)
            engine.seek(to: ziel)
            if await warteBisSpielt(30) {
                try? await Task.sleep(for: .seconds(2))
                versatzMerken("spulen")
            } else {
                fehler(String(format: "nach dem Spulen auf %.1f s in 30 s nicht wieder gespielt", ziel))
            }
        }
        if let n = auftrag.kapitel {
            try? await Task.sleep(for: .seconds(auftrag.schritt))
            guard !Task.isCancelled, sitzung.spielt else { return }
            let kapitel = engine.chapters
            guard n <= kapitel.count else {
                fehler("Kapitel \(n) gibt es nicht (\(kapitel.count) Kapitel)")
                return
            }
            let ziel = kapitel[n - 1].start.seconds
            ereignis("kapitel", text: String(format: "%d ab %.1f s (von %.1f s)", n, ziel, engine.currentTime), position: engine.currentTime)
            engine.seek(to: ziel)
            if await warteBisSpielt(30) {
                try? await Task.sleep(for: .seconds(2))
                versatzMerken("kapitel")
            } else {
                fehler(String(format: "nach dem Kapitelsprung auf %.1f s in 30 s nicht wieder gespielt", ziel))
            }
        }
    }

    /// Wartet, bis die Engine spielt und nicht sucht oder puffert; false nach der Frist
    private func warteBisSpielt(_ s: Double) async -> Bool {
        let bis = Date().addingTimeInterval(s)
        try? await Task.sleep(for: .milliseconds(300))
        while Date() < bis, !Task.isCancelled {
            if case .playing = engine.state, !engine.isSeeking, !engine.isBuffering { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Versatz an der aktuellen Stelle (oder `bei`) messen, eine Messung nach der anderen
    private func versatzMerken(_ anlass: String, bei: Double? = nil) {
        guard auftrag.versatzMessen else { return }
        let tonweg = engine.tonweg.rawValue
        let tonStart = bei == nil ? engine.tonStartAbstandMs : nil
        let pos = bei ?? engine.currentTime
        let vorige = messKette
        messKette = Task { @MainActor [weak self] in
            await vorige?.value
            guard let self else { return }
            let m = await self.engine.tonBildVersatzMessen(bei: pos)
            let v = DiagnoseVersatz(ereignis: anlass, messung: m, tonweg: tonweg, tonStartMs: tonStart)
            self.auswertung.versatz(v)
            var text = "\(anlass) \(tonweg) " + (m.versatzMs.map { String(format: "%.2f ms", $0) } ?? m.methode)
            if let g = m.guete { text += String(format: " (Guete %.3f)", g) }
            if let t = tonStart { text += String(format: ", Ton-Start %.1f ms", t) }
            if let f = m.fehler { text += ", \(f)" }
            if v.imZiel == false { text += " – ausserhalb des Ziels" }
            self.ereignis("versatz", text: text, position: m.position)
        }
    }

    private func aushandelnMerken() {
        guard let w = sitzung.fassungsWahl, w != auswertung.aushandeln else { return }
        auswertung.aushandeln = w
        if auswertung.dateiId == nil { auswertung.dateiId = sitzung.dateiID }
        ereignis("aushandeln", text: w)
    }

    /// Gewaehlter Weg: HLS (AVPlayer) oder die eigene Engine, mit Grund
    private func wegMerken(anlass: String) {
        let weg = engine.hlsSpieler != nil ? "hls" : "eigene"
        let grund: String
        if weg == "hls" {
            grund = "Server bietet HLS-Remux fuer das UHD-Abbild"
        } else if let r = engine.hlsRueckfall {
            grund = "Rueckfall: \(r)"
        } else if !HLSAbbild.eingeschaltet {
            grund = "app.hls_abbild aus"
        } else if let w = sitzung.fassungsWahl, w.contains("kein HLS-Angebot") {
            grund = "kein HLS-Angebot vom Server"
        } else {
            grund = "keine HLS-Fassung (kein UHD-Abbild oder nicht ausgehandelt)"
        }
        guard weg != auswertung.weg || grund != auswertung.wegGrund else { return }
        auswertung.weg = weg
        auswertung.wegGrund = grund
        ereignis("weg", text: "\(weg): \(grund) (\(anlass))", position: engine.currentTime)
    }

    // MARK: Kopf

    @discardableResult
    private func kopfSchreiben(titel: String?) async -> Titel? {
        let info = Bundle.main.infoDictionary ?? [:]
        var k = DiagnoseKopf(geraet: WiedergabeApp.geraetName, modell: Geraetemodell.modell,
                             system: Self.system, appVersion: info["CFBundleShortVersionString"] as? String ?? "?",
                             appBuild: info["CFBundleVersion"] as? String ?? "?",
                             appCommit: (info["FilmhortCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                             konfiguration: Self.konfiguration, titelId: titel, hlsAbbild: HLSAbbild.eingeschaltet,
                             argumente: Self.diagArgumente)
        // Server und Titel: kurz warten, bis die Verbindung steht (Start der App); scheitert es, bleibt der Kopf knapp
        let seite = oberflaeche.serverSeite
        var daten: Titel?
        if server.gekoppelt {
            if seite.auskunft == nil { _ = await Self.mitFrist(20) { [self] in await seite.ladeServer(server); return true } }
            k.serverName = seite.auskunft?.name ?? server.eingetragen?.name
            k.serverVersion = seite.auskunft?.software?.version
            k.serverProtokoll = seite.auskunft?.protokollVersion
            if let titel, let t = await Self.mitFrist(60, { [self] in try? await fassade.mitServerVerbindung { try await self.server.titel(titel) } }) ?? nil {
                daten = t
                k.titel = TitelAnsicht.ueberschrift(t)
                let f = auftrag.fassung.flatMap { w in Self.fassungAufloesen(w, titel: t).datei }.flatMap { id in t.fassungen.first { $0.id == id } }
                    ?? t.fassungen.first { Spielbarkeit($0.technik).fassung } ?? t.fassungen.first
                if let f { k.fassung = Self.fassung(f, gewaehlt: auftrag.fassung != nil) }
            }
        }
        protokoll?.kopf(k)
        for (e, t) in vorKopf ?? [] { protokoll?.ereignis(e, jetzt: t) }
        vorKopf = nil
        return daten
    }

    static func fassung(_ d: Datei, gewaehlt: Bool) -> DiagnoseKopf.Fassung {
        let t = d.technik
        var f = DiagnoseKopf.Fassung(datei: d.id + (gewaehlt ? "" : " (vermutet, Aushandeln waehlt)"), container: t.container.rawValue)
        if let v = t.video {
            f.aufloesung = "\(v.breite)x\(v.hoehe)"
            f.codec = v.codec.rawValue
            f.profil = v.profil
            f.bildrate = v.bildrate
            f.hdr = v.hdr.map(\.rawValue)
        }
        f.ton = t.audio.map { a in
            [a.codec.rawValue, a.kanaele.map { "\($0)ch" }, a.atmos == true ? "atmos" : nil, a.sprache].compactMap { $0 }.joined(separator: " ")
        }
        f.dauer = t.dauer
        f.bitrateMbit = t.bitrate.map { (Double($0) / 100_000).rounded() / 10 }
        return f
    }

    // MARK: Bilder

    private func bilderSchleife(alle s: Double) async {
        while !Task.isCancelled {
            await bild()
            try? await Task.sleep(for: .milliseconds(Int(s * 1000)))
        }
    }

    /// Ein Bild der App-Oberflaeche (wie `ansicht_bild` der Steuerung: Fenster gezeichnet, das zuletzt gezeigte Videobild
    /// eingesetzt, soweit vorhanden) nach `bilder/`, hoechstens 50
    private func bild() async {
        let o = ordner.appendingPathComponent("bilder", isDirectory: true)
        do {
            let f = try await fassade.ansichtBild(BildWahl(maxBreite: 1920, jpeg: true, qualitaet: 0.8))
            try FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
            MesslaufProtokoll.aufraeumen(ordner: o, endung: "jpg", behalten: 49)
            bilder += 1
            let name = MesslaufProtokoll.name(zeit: Date(), titel: nil) + String(format: "-%03d.jpg", bilder)
            try f.png.write(to: o.appendingPathComponent(name), options: .atomic)
            auswertung.bilder = bilder
            ereignis("bild", text: "\(name) \(f.breite)x\(f.hoehe)\(f.hinweis.map { " · \($0)" } ?? "")")
        } catch {
            ereignis("bild_fehler", text: (error as? SteuerFehler)?.meldung ?? "\(error)")
        }
    }

    // MARK: Ende

    private func abschliessen(_ ergebnis: String) {
        phase("fertig")
        waechter.fertig()
        var e = ergebnis
        if e == "ok", !auswertung.fehler.isEmpty { e = "fehler" }
        let z = auswertung.ergebnis(e, beginn: beginn, ende: Date())
        abgeschlossen = true
        if let p = protokoll {
            p.zusammenfassung(z)
            p.schliessen()
        }
        schreibeErgebnis(z)
        for zeile in z.zeilen { log(zeile) }
        log("ENDE \(e) \(ergebnisDatei.path)")
    }

    /// Zwischenstand "laeuft" nach letzter-lauf.json, dazu dem Waechter geben (der schreibt ihn bei stehendem Hauptthread)
    /// Zusammenfassung geschrieben: danach keine Zwischenstaende mehr (eine letzte Runde des abgebrochenen Beobachters
    /// ueberschrieb sonst `letzter-lauf.json` wieder mit "laeuft")
    private var abgeschlossen = false

    private func zwischenstand() {
        guard !abgeschlossen else { return }
        auswertung.appZustand = Self.appZustand()
        let z = auswertung.ergebnis("laeuft", beginn: beginn, ende: nil)
        waechter.stand(z)
        schreibeErgebnis(z)
    }

    private func phase(_ p: String) {
        guard auswertung.phase != p else { return }
        auswertung.phase = p
        ereignis("phase", text: p)
        if protokoll != nil || p != "start" { zwischenstand() }
    }

    /// Das System haelt die App an (Hintergrund, Frist der Hintergrundaufgabe laeuft ab): Stand sichern
    private func vomSystemAngehalten() {
        guard auswertung.phase != "fertig" else { return }
        auswertung.appZustand = Self.appZustand()
        if auswertung.phase == "aktiv_warten" || auswertung.phase == "server" || auswertung.phase == "start" { auswertung.systemSchlief = true }
        auswertung.fehler.append("vom System angehalten in Phase \(auswertung.phase ?? "-") (App \(Self.appZustand()))")
        ereignis("angehalten", text: auswertung.phase)
        let z = auswertung.ergebnis("abgebrochen", beginn: beginn, ende: Date())
        for (e, t) in vorKopf ?? [] { protokoll?.ereignis(e, jetzt: t) }
        vorKopf = nil
        protokoll?.zusammenfassung(z)
        protokoll?.schliessen()
        waechter.fertig()
        schreibeErgebnis(z)
    }

    private func schreibeErgebnis(_ z: DiagnoseZusammenfassung) {
        do { try DiagnoseAuswertung.schreibe(z, nach: ergebnisDatei) } catch { log("letzter-lauf.json nicht schreibbar: \(error)") }
    }

    // MARK: Hilfen

    private func ereignis(_ art: String, text: String? = nil, position: Double? = nil, dauerMs: Double? = nil) {
        let e = DiagnoseEreignis(art, text: text, position: position.map { ($0 * 10).rounded() / 10 }, dauerMs: dauerMs)
        if vorKopf != nil, protokoll != nil { vorKopf?.append((e, Date())) } else { protokoll?.ereignis(e) }
        log("\(art)\(text.map { " \($0)" } ?? "")\(position.map { String(format: " @%.1f", $0) } ?? "")\(dauerMs.map { " \(Int($0)) ms" } ?? "")")
    }

    private func fehler(_ text: String) {
        auswertung.fehler.append(text)
        ereignis("fehler", text: text, position: engine.currentTime)
    }

    /// Wartet hoechstens `s` Sekunden auf `op`; nil bei Ablauf (op laeuft weiter, sein Ergebnis verfaellt)
    static func mitFrist<T: Sendable>(_ s: Double, _ op: @escaping @MainActor () async -> T) async -> T? {
        let einmal = Einmal()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                let r = await op()
                if einmal.zuerst() { c.resume(returning: r) }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(Int(s * 1000)))
                if einmal.zuerst() { c.resume(returning: nil) }
            }
        }
    }

    private func warte(_ s: Double) async {
        let ende = Date().addingTimeInterval(s)
        while Date() < ende, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
    }

    private func warteAufAktiv(sekunden: Double) async -> Bool {
        #if os(macOS)
        // Mac: die App spielt auch ohne Fokus; nicht warten
        return true
        #endif
        let ende = Date().addingTimeInterval(sekunden)
        while Self.appZustand() != "aktiv" {
            guard Date() < ende else { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    private func log(_ s: String) { Startargumente.log("DIAG " + s) }

    static var diagArgumente: [String] {
        let a = Array(ProcessInfo.processInfo.arguments.dropFirst())
        // Nur -diag.* und -app.* mit Wert (kein Token o. ae. ins Protokoll)
        var r: [String] = []
        var i = 0
        while i < a.count {
            if a[i].hasPrefix("-diag.") || a[i].hasPrefix("-app.") {
                r.append(a[i])
                if i + 1 < a.count, !a[i + 1].hasPrefix("-") { r.append(a[i + 1]); i += 1 }
            }
            i += 1
        }
        return r
    }

    static var konfiguration: String {
        #if DEBUG
        "Debug"
        #else
        "Release-Test"
        #endif
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let n = "tvOS"
        #elseif os(iOS)
        let n = "iOS"
        #else
        let n = "macOS"
        #endif
        return "\(n) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func zustandKurz(_ s: PlaybackEngine.State) -> String {
        switch s {
        case .idle: "leer"
        case .loading: "laedt"
        case .ready: "bereit"
        case .playing: "spielt"
        case .paused: "pause"
        case .ended: "ende"
        case .failed: "fehler"
        }
    }

    /// aktiv, inaktiv, hintergrund
    static func appZustand() -> String {
        #if canImport(UIKit)
        switch UIApplication.shared.applicationState {
        case .active: "aktiv"
        case .inactive: "inaktiv"
        case .background: "hintergrund"
        @unknown default: "unbekannt"
        }
        #else
        NSApp.isActive ? "aktiv" : (NSApp.isHidden ? "hintergrund" : "inaktiv")
        #endif
    }

    #if canImport(UIKit)
    static func hintergrundAufgabe(_ ablauf: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "Messlauf") {
            MainActor.assumeIsolated { ablauf() }
            UIApplication.shared.endBackgroundTask(id)
        }
        return id
    }

    static func hintergrundEnde(_ id: UIBackgroundTaskIdentifier) {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
    #else
    static func hintergrundAufgabe(_ ablauf: @escaping @MainActor () -> Void) -> Int { 0 }
    static func hintergrundEnde(_ id: Int) {}
    #endif

    /// Bildschirmschoner und Ruhezustand waehrend des Laufs verhindern
    static func wachHalten(_ an: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = an
        #endif
    }
}
#endif
