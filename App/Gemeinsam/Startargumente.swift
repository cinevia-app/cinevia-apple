import CoreMedia
import CineviaEngine
import FilmhortSteuerung
import Foundation
import VideoToolbox

/// Startargumente fuer Tests ohne Bedienung (Simulator: `xcrun simctl launch --console-pty <geraet> <bundle> …`):
///
///   -oeffnen <pfad|url>    Datei oder URL oeffnen und abspielen
///   -diagnose              jede Sekunde den Zustand der Engine als JSON-Zeile ausgeben ("DIAGNOSE {…}")
///   -hud                   Diagnose-Einblendung in der Wiedergabe an (nur dieser Start; DiagnoseHUD.swift)
///   -profilwahl an|aus     Karte "Wer schaut?" beim Start (Standard: an, mit Testargumenten aus; Profile.swift)
///   -hud-pixel             tvOS: im HUD auch die Pixelzaehlung je Display-Takt (aliasiert bei 24-Hz-Ausgabe)
///   -anzeige-umschaltung-nachstellen  tvOS-Simulator: nach dem Setzen der Anzeigekriterien Umschaltung wie am Geraet
///                          melden (Start, Ende nach 2,9 s; Anzeigemodus.swift)
///   -ablauf                nach dem Oeffnen: spielen, spulen, Tonspur wechseln, pausieren (wie engine-probe abspielen)
///   -spulziel <sek>        Ziel fuer das Spulen in -ablauf (Standard 17.5)
///   -untertitel <nr>       Untertitelspur nach dem Oeffnen waehlen (Spurnummer wie in DIAGNOSE/Spurliste)
///   -dekodierprobe <pfad>  VTDecompressionSession-Probe je Videospur (Spike 1 / Spike 3), Ausgabe "PROBE …"
///   -glaettungsprobe       Faehigkeiten des VideoToolbox-Frame-Prozessors (Spike 7), Ausgabe "PROBE Glaettung …"
///   -glaettung <modus>     Bewegungsglaettung fuer diesen Start: automatisch | aus | niedrigeLatenz | hoheQualitaet
///   -glaettungsprobe-neu   Probe der Automatik beim Start neu messen (sonst nur beim ersten Start und nach OS-Update)
///   -glaettung-hdr-8bit    nur Testbetrieb: HDR aus 2160p auch mit 8-Bit-Prozessor in Arbeitsgroesse (Sichtpruefung,
///                          Originale bleiben 10 Bit; Apple TV kennt nur niedrigeLatenz in 420v)
///   -fernsteuerung-plakette aus  nur Testbetrieb: Plakette "Fernsteuerung aktiv" nicht zeigen (Aufnahmen)
///   -steuerung-port <n>    nur Debug: Steuerung an, HTTP auf 127.0.0.1:<n> (mit -steuerung-lan HTTPS auf <n>+1)
///   -steuerung-token <t>   nur Debug: Token mit Rolle verwalten, nur im Speicher (nichts im Schluesselbund)
///   -steuerung-lan         nur Debug: zusaetzlich HTTPS im LAN mit Bonjour
///   -server <adresse>      nur Debug: Mediathek-Server (https://host:port) mit -server-token, nur im Speicher
///   -server-token <t>      nur Debug: Token vom Server (`token anlegen … --rechte lesen,abspielen`)
///   -server-pin <spki>     nur Debug: Schluessel-Fingerabdruck (Base64); ohne gilt der erste gesehene
///   -mediathek-suche <t>   Titel suchen, Ausgabe "MEDIATHEK …"
///   -titel <id>            Titel laden (Fassungen, Spielbarkeit je Spur, "TITEL …") und abspielen; -datei <id> waehlt
///                          die Fassung, sonst das Aushandeln ("TITEL Wahl …"), -ab <sek> die Startposition (sonst der
///                          Stand vom Server); -speicherort <id> liest genau von diesem Ort (Pruefung Ortswechsel)
///   -fassungswahl-pruefen  nur Debug: Selbstpruefung der Fassungswahl, Ausgabe "PRUEFUNG Fassungswahl …"
///   -serien-pruefen        nur Debug: Selbstpruefung der Serien und der Reihe Weiterschauen, "PRUEFUNG Serien …"
///   -katalog-ganz          Mediathek ueber den ganzen Katalog statt GET /serien (Rueckfall, zum Vergleich), "KATALOG …"
///   -ton aus               nur Debug und Release-Test: Testbetrieb ohne Ton (kein Audio-Renderer, keine AudioQueue, kein
///                          Zugriff aufs Tonsystem; Takt an der Uhr des Synchronizers), fuer Glaettungslaeufe auf einem
///                          Geraet mit kaputtem Tonsystem; zur Laufzeit `app.ton_aus` (docs/geraetetest.md)
///   -einrichtung-hinweise an|aus  Einrichtungshinweise (Karte "Bildrate und HDR anpassen") von sich aus zeigen; Standard
///                          an, im Testbetrieb der Steuerung (-steuerung-port/-token) aus (Einrichtung.swift)
///
///   -diag.abspielen <titel> / -diag.seite <seite> / -diag.protokoll 1 / -diag.bilder <s> …  nur Debug und Release-Test:
///                          Messlauf ohne Menschen (DiagnoseLauf.swift, docs/geraetetest.md Abschnitt 2a)
///
/// <pfad|url> darf eine Datei, eine .mpls oder ein Blu-ray-Ordner sein (per HTTP mit "/" am Ende).
@MainActor
enum Startargumente {
    static func wert(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static func gesetzt(_ name: String) -> Bool { ProcessInfo.processInfo.arguments.contains(name) }

    static func url(_ s: String) -> URL {
        if let u = URL(string: s), u.scheme != nil { return u }
        return URL(fileURLWithPath: s)
    }

    /// `-ton aus` (nur Debug und Release-Test): Testbetrieb ohne Ton von Anfang an. Im Release-Build immer false.
    /// Kachelstil der Mediathek auf tvOS: Standard ist seit Befund 16 der einfache Stil (nur vergroessert, weisser Rahmen;
    /// Lauf W am Apple TV 3,7 ms/s Ruckelzeit gegen 14,2 mit dem Karten-Effekt des Systems `.card`). `-kachel-stil
    /// karte` (nur Debug und Release-Test) schaltet den Karten-Effekt zum Vergleich wieder ein; im Release immer einfach.
    static var kachelEinfach: Bool {
        #if DEBUG || TESTBETRIEB
        wert("-kachel-stil") != "karte"
        #else
        true
        #endif
    }

    static var tonAus: Bool {
        #if DEBUG || TESTBETRIEB
        wert("-ton") == "aus"
        #else
        false
        #endif
    }

    /// `-glaettung-hdr-8bit` (nur Debug und Release-Test): HDR aus 2160p mit 8-Bit-Zwischenbildern fuer die Sichtpruefung
    /// (`GlaettungsAutomatik.hdrAchtBitInArbeitsgroesse`). Im Release-Build immer false.
    static var glaettungHDRAchtBit: Bool {
        #if DEBUG || TESTBETRIEB
        gesetzt("-glaettung-hdr-8bit")
        #else
        false
        #endif
    }

    /// Messlauf ohne Menschen (`-diag.…`, DiagnoseLauf.swift; nur Debug und Release-Test): keine Karten beim Start
    /// (Profilwahl, Einrichtungshinweise), die den Lauf verdecken oder auf eine Eingabe warten
    static var messlauf: Bool {
        #if DEBUG || TESTBETRIEB
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-diag.") }
        #else
        false
        #endif
    }

    /// -steuerung-port oder -steuerung-token gesetzt (nur Debug-Builds): automatische Bedienung
    static var steuerungImTest: Bool {
        #if DEBUG || TESTBETRIEB
        wert("-steuerung-port") != nil || wert("-steuerung-token") != nil
        #else
        false
        #endif
    }

    /// Steuerung im Testbetrieb, wenn -steuerung-port oder -steuerung-token gesetzt sind (nur Debug-Builds).
    /// true: Dienst laeuft im Testbetrieb, die gespeicherten Einstellungen bleiben unberuehrt.
    static func steuerung(_ zentrale: SteuerZentrale) async -> Bool {
        #if DEBUG || TESTBETRIEB
        let port = wert("-steuerung-port").flatMap(UInt16.init)
        let token = wert("-steuerung-token")
        guard port != nil || token != nil else { return false }
        await zentrale.testbetrieb(port: port ?? 47811, token: token, lan: gesetzt("-steuerung-lan"))
        let z = zentrale.zustand
        log("STEUERUNG laeuft=\(z.laeuft) http=\(z.loopbackPort.map(String.init) ?? "-") https=\(z.lanPort.map(String.init) ?? "-") "
            + "lan=\(z.lanAdressen.joined(separator: ",")) fingerabdruck=\(z.fingerabdruck ?? "-") fehler=\(z.fehler ?? "-")")
        if let name = wert("-kopplung-pin-datei") { pinDatei(zentrale, name: name) }
        return true
        #else
        return false
        #endif
    }

    #if DEBUG || TESTBETRIEB
    /// Nur Debug und Testbetrieb, fuer `werkzeuge/geraetetest-steuerung.py` im Simulator: schreibt die PIN einer offenen
    /// Kopplung der Steuerung nach tmp/<name> im Container der App (dort liest sie das Skript mit
    /// `simctl get_app_container`); ohne offene Kopplung ist die Datei weg. Am Geraet steht die PIN nur auf dem Bildschirm.
    private static func pinDatei(_ zentrale: SteuerZentrale, name: String) {
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent((name as NSString).lastPathComponent)
        try? FileManager.default.removeItem(at: datei)
        Task { @MainActor in
            var letzte: String?
            while true {
                let pin = zentrale.offeneKopplung?.pin
                if pin != letzte {
                    if let pin { try? Data(pin.utf8).write(to: datei, options: .atomic) } else { try? FileManager.default.removeItem(at: datei) }
                    letzte = pin
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
    #endif

    static func ausfuehren(engine: PlaybackEngine, sitzung: Sitzung, server: ServerVerbindung) async {
        if let pfad = wert("-dekodierprobe") {
            await dekodierprobe(url(pfad))
        }
        #if DEBUG || TESTBETRIEB
        if gesetzt("-fassungswahl-pruefen") {
            let f = Fassungswahl.selbstpruefung()
            log("PRUEFUNG Fassungswahl " + (f.isEmpty ? "gut" : "FEHLER " + f.joined(separator: " | ")))
        }
        if gesetzt("-serien-pruefen") {
            let f = Serie.selbstpruefung()
            log("PRUEFUNG Serien " + (f.isEmpty ? "gut" : "FEHLER " + f.joined(separator: " | ")))
        }
        #endif
        if gesetzt("-glaettungsprobe") {
            log("PROBE Geraet: \(geraet())")
            // Einrichtung dauert beim ersten Mal je Groesse Sekunden, deshalb nicht auf dem Hauptthread
            let zeilen = await Task.detached { DecoderProbe.glaettungsProbe() }.value
            for z in zeilen { log("PROBE " + z) }
            // Probe der Automatik (ms je Bildpaar, Echtzeit, 10 Bit) wie beim ersten Start, hier sofort
            GlaettungsDienst.geteilt.probeStarten()
        }
        if let modus = wert("-glaettung") {
            if let w = GlaettungsWunsch(rawValue: modus) {
                // Nur fuer diesen Start (nicht gemerkt): fester Modus oder Automatik; der Dienst haelt ihn auch ueber das
                // Ende der Probe (die wendet den Wunsch neu an)
                GlaettungsDienst.geteilt.nurDiesenStart(w)
                log("GLAETTUNG \(w.rawValue) verfuegbar=\(w.fest.map(BildratenWandler.verfuegbar) ?? true)")
            } else {
                log("GLAETTUNG unbekannter Modus \(modus) (automatisch | aus | niedrigeLatenz | hoheQualitaet)")
            }
        }
        if diagnose {
            Task {
                while true {
                    let d = await engine.diagnostics()
                    if let json = try? JSONEncoder().encode(d) { log("DIAGNOSE " + String(decoding: json, as: UTF8.self)) }
                    if let a = try? JSONEncoder().encode(Anzeigemodus.geteilt.stand()) { log("DIAGNOSE_ANZEIGE " + String(decoding: a, as: UTF8.self)) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        // Nach -glaettung, damit sie fuer -titel gilt
        await mediathek(engine: engine, sitzung: sitzung, server: server)
        if let ziel = wert("-oeffnen") {
            sitzung.oeffnen(url(ziel), engine: engine)
            if let nr = wert("-untertitel").flatMap(UInt64.init) {
                for _ in 0..<600 where engine.tracks.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                engine.selectSubtitleTrack(nr)
                log("UNTERTITEL Spur #\(nr)")
            }
            if gesetzt("-ablauf") { await ablauf(engine) }
        }
    }

    /// -server, -mediathek-suche, -titel (Server-Anbindung ohne Bedienung)
    private static func mediathek(engine: PlaybackEngine, sitzung: Sitzung, server: ServerVerbindung) async {
        #if DEBUG || TESTBETRIEB
        if let adresse = wert("-server"), let token = wert("-server-token") {
            // Zweiter gekoppelter Server fuer die Serverwahl (Spike 12), Token nur im Speicher
            if let a2 = wert("-server2"), let t2 = wert("-server2-token") {
                await server.testbetriebWeiterer(adresse: a2, token: t2)
                log("SERVER2 \(a2)")
            }
            do {
                let a = try await server.testbetrieb(adresse: adresse, token: token, pin: wert("-server-pin"),
                                                     rechte: wert("-server-rechte")?.split(separator: ",").map(String.init))
                log("SERVER \(a.name) \(adresse) schluessel=\(server.eingetragen?.fingerabdruck ?? "-") protokoll=\(a.protokollVersion)")
            } catch {
                log("SERVER FEHLER \((error as? SteuerFehler)?.meldung ?? "\(error)")")
                return
            }
        }
        #endif
        if let text = wert("-mediathek-suche") {
            do {
                var s = try await server.titelSeite(suche: text, nach: nil, grenze: 10)
                log("MEDIATHEK suche=\(text) gesamt=\(s.gesamt.map(String.init) ?? "-") weiter=\(s.weiter ?? "-") "
                    + s.eintraege.map { "\($0.id) \($0.titel)\($0.jahr.map { " (\($0))" } ?? "")" }.joined(separator: " | "))
                if text.isEmpty, let w = s.weiter {
                    s = try await server.titelSeite(suche: "", nach: w, grenze: 10)
                    log("MEDIATHEK nach=\(w) " + s.eintraege.map(\.id).joined(separator: ","))
                }
            } catch {
                log("MEDIATHEK FEHLER \((error as? SteuerFehler)?.meldung ?? "\(error)")")
            }
        }
        guard let id = wert("-titel") else { return }
        do {
            let t = try await server.titel(id)
            for f in t.fassungen {
                let s = Spielbarkeit(f.technik)
                log("TITEL \(t.id) \(TitelAnsicht.ueberschrift(t)) Fassung \(f.id) \(f.technik.container.rawValue) spielbar=\(s.fassung) "
                    + (s.gruende.isEmpty ? "" : "(\(s.gruende.joined(separator: "; "))) ")
                    + ([s.video].compactMap { $0 } + s.audio + s.untertitel)
                        .map { "\($0.art)#\($0.nummer) \($0.sprache ?? "-") \($0.text) \($0.spielbar ? "ja" : "nein")\($0.hinweis.map { " [\($0)]" } ?? "")" }
                        .joined(separator: " | "))
            }
            let stand = try await server.fortschritt(id)
            log("TITEL Fortschritt \(stand)")
            // Ohne -datei waehlt das Aushandeln (Fassungswahl, 60p bei Glaettung); ohne Aushandeln die erste spielbare
            let wunsch = wert("-datei")
            guard wunsch != nil || t.fassungen.contains(where: { Spielbarkeit($0.technik).fassung }) else {
                return log("TITEL keine spielbare Fassung")
            }
            var ab = wert("-ab").flatMap(Double.init)
            if ab == nil, case .stand(let f) = stand, !f.gesehen { ab = f.position }
            var z = try await server.abspielAdresse(titel: t.id, datei: wunsch, geraet: AppFassade.geraetFuerAushandeln,
                                                    sprachen: [], glaettung: engine.glaettungGewuenscht)
            if z.wahl.hasPrefix("ohne"), wunsch == nil, let erste = t.fassungen.first(where: { Spielbarkeit($0.technik).fassung }) {
                z = try server.streamZiel(datei: erste.id)
                z.wahl = "ohne Aushandeln, erste spielbare Fassung"
            }
            if let ort = wert("-speicherort"), let d = z.dateiID ?? wunsch {
                // Nur Debug-Pruefung: genau diesen Ort lesen (ein falscher Ort prueft den Ortswechsel)
                var o = try server.streamZiel(datei: d, speicherort: ort)
                o.playlist = z.playlist
                o.anzeige = z.anzeige
                o.wahl = z.wahl + ", Ort erzwungen \(ort)"
                z = o
            }
            log("TITEL Wahl \(z.wahl)")
            let datei = z.dateiID ?? wunsch ?? ""

            sitzung.oeffnen(z.url, engine: engine, kopf: z.kopf, netz: z.sitzung, position: ab, playlist: z.playlist, datei: datei,
                           anzeige: z.anzeige, hls: z.hls, begleitton: z.begleitton)
            sitzung.titelID = t.id
            sitzung.dateiID = datei
            sitzung.fassungsWahl = z.wahl
            sitzung.speicherortID = z.speicherort
            sitzung.versagteOrte = []
            log("TITEL spielt \(datei) ab \(ab.map { Zeit.text($0) } ?? "0:00")")
            if gesetzt("-ablauf") { await ablauf(engine) }
        } catch {
            log("TITEL FEHLER \((error as? SteuerFehler)?.meldung ?? "\(error)")")
        }
    }

    /// Diagnose an: Startargument -diagnose oder Schalter in den Einstellungen (app.diagnose)
    static var diagnose: Bool { gesetzt("-diagnose") || UserDefaults.standard.bool(forKey: "app.diagnose") }

    static func log(_ s: String) {
        print(s)
        fflush(stdout)
    }

    private static func ablauf(_ engine: PlaybackEngine) async {
        func warte(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
        let ziel = wert("-spulziel").flatMap(Double.init) ?? 17.5
        await warte(5)
        log("ABLAUF spulen auf \(ziel)")
        engine.seek(to: ziel)
        await warte(3)
        if let andere = engine.tracks.first(where: { $0.kind == "audio" && $0.isPlayable && $0.number != engine.selectedAudioTrack }) {
            log("ABLAUF Tonspur #\(andere.number) \(andere.codec)")
            engine.selectAudioTrack(andere.number)
            await warte(3)
        }
        log("ABLAUF Pause")
        engine.pause()
        await warte(2)
        log("ABLAUF weiter")
        engine.play()
    }

    private static func dekodierprobe(_ url: URL) async {
        log("PROBE Geraet: \(geraet())")
        for (name, c) in [("H.264", kCMVideoCodecType_H264), ("HEVC", kCMVideoCodecType_HEVC),
                          ("MPEG-2", kCMVideoCodecType_MPEG2Video), ("MPEG-1", kCMVideoCodecType_MPEG1Video)] {
            log("PROBE VTIsHardwareDecodeSupported \(name)=\(VTIsHardwareDecodeSupported(c))")
        }
        for (variante, st) in DecoderProbe.mpegVariants() {
            log("PROBE Variante \(variante): VTDecompressionSessionCreate=\(st) (\(DecoderProbe.name(of: st)))")
        }
        do {
            let kopf = try await MediaOpener.open(url: url)
            for t in await kopf.tracks where t.kind == .video {
                let d = try await MediaOpener.open(url: url)
                do {
                    let (f, r) = try await DecoderProbe.run(demuxer: d, track: t)
                    log("PROBE \(url.lastPathComponent) Spur #\(t.number) HDR=\(f.isHDR) \(r)")
                } catch {
                    log("PROBE \(url.lastPathComponent) Spur #\(t.number) FEHLER \(error)")
                }
            }
        } catch {
            log("PROBE \(url.lastPathComponent) FEHLER \(error)")
        }
    }

    private static func geraet() -> String {
        let info = ProcessInfo.processInfo
        var s = info.operatingSystemVersionString
        #if targetEnvironment(simulator)
        s += " Simulator \(info.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "")"
        #endif
        #if os(tvOS)
        s = "tvOS " + s
        #elseif os(iOS)
        s = "iOS " + s
        #else
        s = "macOS " + s
        #endif
        return s
    }
}
