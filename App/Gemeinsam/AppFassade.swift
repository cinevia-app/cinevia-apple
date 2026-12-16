import CineviaEngine
import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI
#if os(tvOS)
import AVKit
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Die App fuer die Steuerung: dieselben Funktionen wie die Oberflaeche (Sitzung, Engine, Oberflaeche).
@MainActor
final class AppFassade: AppSteuerung {
    let engine: PlaybackEngine
    let sitzung: Sitzung
    let oberflaeche: Oberflaeche
    let einstellung: AppEinstellungen
    let server: ServerVerbindung
    let geraetName: String
    var geraetID: () -> String = { "app" }
    var kopplungOffen: () -> Bool = { false }
    /// Gemeinsame Dienste (Feedback, Update) fuer einstellungen_lesen
    weak var dienste: Dienste?
    weak var bib: BildImBild?
    /// Fortschritt (liegengebliebene Staende fuer verbindung_lesen)
    weak var melder: FortschrittMelder?

    init(engine: PlaybackEngine, sitzung: Sitzung, oberflaeche: Oberflaeche, einstellungen: AppEinstellungen,
         server: ServerVerbindung, geraetName: String) {
        self.engine = engine
        self.sitzung = sitzung
        self.oberflaeche = oberflaeche
        einstellung = einstellungen
        self.server = server
        self.geraetName = geraetName
        // Umschalten des Anzeigemodus: Sicherheitsnetz der Glaettung mit neuem Anlauf (Befund 8051163: die Bilder waehrend
        // der dunklen Umschaltung zaehlten als "Geraet kommt nicht nach")
        var namen: [Notification.Name] = [.filmhortAnzeigemodusUmgeschaltet]
        #if os(tvOS)
        namen.append(.AVDisplayManagerModeSwitchStart)
        #endif
        for n in namen {
            modusBeobachter.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.engine.anzeigeUmgeschaltet() }
            })
        }
    }

    private var modusBeobachter: [NSObjectProtocol] = []
    /// Testbetrieb ohne Ton per Steuerung gesetzt (`app.ton_aus`): Quelle in diagnose_lesen
    private var tonAusQuelle: String?
    /// Elemente der Mediathek fuer `ansicht_lesen` je Eintrag (Auftrag Engine 33, Punkt 3), siehe `ansicht()`
    private var mediathekElemente: [String: (MediathekEintrag, Ansicht.Element)] = [:]
    private var mediathekListe: (schluessel: String, elemente: [Ansicht.Element])?

    // MARK: Geraet und Zustand

    static var plattform: String {
        #if os(tvOS)
        "tvos"
        #elseif os(iOS)
        "ios"
        #else
        "macos"
        #endif
    }

    static var art: GeraetArt {
        #if os(tvOS)
        .tv
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .telefon
        #else
        .rechner
        #endif
    }

    /// Was die Engine kann (Analyse 7.2). Video wie VideoToolbox es meldet (VideoDecoderSupport): MPEG-2 nur auf dem
    /// Mac (Spike 3), VC-1 nirgends.
    nonisolated static var faehigkeiten: Faehigkeiten {
        var video: [VideoCodec] = [.hevc, .h264]
        if VideoDecoderSupport.isAvailable(.mpeg2) { video.append(.mpeg2) }
        if VideoDecoderSupport.isAvailable(.vc1) { video.append(.vc1) }
        // Dolby Vision gesondert je Profil: 5 und 8.1 direkt, 7 (BL+EL+RPU) setzt die Engine auf 8.1 um, aber nur
        // in MKV. UHD-Discs (M2TS, auch im Abbild) tragen die EL als zweite PID; dort zeigt die Engine HDR10 (Spike 4).
        // Das sagt die Regel `dvVonDisc`: fuer diese Container gilt dv7 nicht, der Server nimmt die HDR10-Basis.
        // Bildraten: was die Engine ohne Wandlung spielt; 60p-Fassungen des Umwandlers eingeschlossen.
        // img/iso: Blu-ray- und DVD-Abbild (UDF) direkt ueber /dateien/{id}/stream, mpeg_ps: VOB (Spike 10).
        // DVDs sind MPEG-2: auf tvOS/iOS fehlt der Decoder, die Fassung ist dann wegen des Videos nicht spielbar.
        // mp4/mov (MP4, M4V, MOV): eigener ISO-BMFF-Leser der Engine (MP4Demuxer, Auftrag Engine 36), Untertitel tx3g
        // mp3: MP3-Ton ueber AudioToolbox (Auftrag Engine 37), aus MP4/MOV und MKV
        return Faehigkeiten(container: [.mkv, .m2ts, .img, .iso, .mpegPs, .mp4, Container(rawValue: "mov")], video: video,
                            hdr: [.sdr, .hdr10, .hlg, .dv5, .dv7, .dv8],
                            audio: [.ac3, .eac3, .aac, .pcm, .dts, AudioCodec(rawValue: "mp3")], audioDurchreichen: [], untertitel: [.srt, .pgs, .vobsub, .tx3g],
                            maxAufloesung: Aufloesung(breite: 3840, hoehe: 2160),
                            bildraten: [23.976, 24, 25, 29.97, 30, 50, 59.94, 60], regeln: [dvVonDisc])
    }

    /// Dolby Vision Profil 7 nur aus MKV; von M2TS, Blu-ray-Abbild und Ordner bleibt die HDR10-Basis.
    nonisolated static let dvVonDisc = Faehigkeitsregel(
        wenn: Regelbedingung(container: [.m2ts, .img, .iso]),
        nur: Regelfolge(hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8]),
        hinweis: "Dolby Vision Profil 7 von der Disc nur als HDR10 (7 -> 8.1 nur in MKV)")

    /// Geraet mit Faehigkeiten fuer das Aushandeln, wenn die Fassade nicht greifbar ist (Mediathek, Startargumente).
    static var geraetFuerAushandeln: Geraet {
        Geraet(id: "", name: "", art: art, plattform: plattform, verbunden: true, steuerbar: true, faehigkeiten: faehigkeiten)
    }

    func geraet() -> Geraet {
        Geraet(id: geraetID(), name: geraetName, art: Self.art, plattform: Self.plattform, verbunden: true, steuerbar: true,
               faehigkeiten: Self.faehigkeiten, zustand: zustand())
    }

    func zustand() -> Wiedergabezustand {
        let offen = engine.state != .idle
        var meldung: String?
        let status: WiedergabeStatus
        switch engine.state {
        case .idle: status = .leer
        case .loading: status = .laedt
        case .ready, .paused: status = .pausiert
        case .playing: status = engine.isBuffering ? .laedt : .spielt
        case .ended: status = .beendet
        case .failed(let m):
            status = .fehler
            meldung = m
        }
        return Wiedergabezustand(status: status, titelId: sitzung.titelID, dateiId: sitzung.dateiID,
                                 position: offen ? engine.currentTime : nil, dauer: offen && engine.duration > 0 ? engine.duration : nil,
                                 audioSpur: engine.selectedAudioTrack.map { Int($0) }, untertitelSpur: engine.selectedSubtitleTrack.map { Int($0) },
                                 meldung: meldung ?? engine.videoProblem, lautstaerke: (Double(engine.volume) * 1000).rounded() / 1000, zeit: Self.jetzt())
    }

    static func jetzt() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    func spuren() -> [Spur] {
        engine.tracks.map { t in
            Spur(nummer: Int(t.number), art: t.kind == "subtitle" ? "untertitel" : (["video", "audio"].contains(t.kind) ? t.kind : "andere"),
                 codec: t.codec, sprache: t.language, name: t.name, standard: t.isDefault, abspielbar: t.isPlayable,
                 gewaehlt: t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack || t.number == engine.videoTrack,
                 details: t.note.map { t.detail.isEmpty ? $0 : "\(t.detail); \($0)" } ?? t.detail,
                 quelle: t.kind == "subtitle" ? (t.isServerFile ? "datei" : t.isServerImages ? "server_bilder" : "container") : nil,
                 erzwungen: t.kind == "subtitle" ? t.detail.contains("erzwungen") : nil,
                 sdh: t.kind == "subtitle" ? t.isSDH : nil,
                 datei: t.isServerFile ? t.name : nil,
                 erkannt: t.isServerFile ? t.isRecognized : nil)
        }
    }

    func kapitel() -> [FilmhortSteuerung.Kapitel] {
        engine.chapters.enumerated().map { i, c in FilmhortSteuerung.Kapitel(nummer: i + 1, titel: c.title, start: c.start.seconds, ende: c.end?.seconds) }
    }

    func einrichtung() async -> JSONWert { oberflaeche.einrichtung.json() }

    func naechsteFolge() async -> JSONWert { oberflaeche.naechsteFolge.json(an: einstellung.naechsteFolge) }

    func steuereNaechsteFolge(_ aktion: String) async throws -> JSONWert {
        let n = oberflaeche.naechsteFolge
        guard ["jetzt", "abbrechen"].contains(aktion) else { throw SteuerFehler("ungueltige_anfrage", "aktion: jetzt oder abbrechen.", status: 400) }
        guard n.karte != nil else { throw SteuerFehler("keine_karte", "Keine Karte \"Naechste Folge\" offen.", status: 409) }
        if aktion == "jetzt" {
            await n.jetzt()
            for _ in 0..<200 where sitzung.startLaeuft { try await Task.sleep(for: .milliseconds(50)) }
        } else {
            n.abbrechen()
        }
        return n.json(an: einstellung.naechsteFolge)
    }

    func profile() async -> JSONWert {
        await oberflaeche.profile.lade(server)
        return oberflaeche.profile.json()
    }

    // MARK: Winkel und Tasten (Engine-Sitzung 16)

    func waehleWinkel(_ w: Int?) async throws -> JSONWert {
        guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        if let w {
            guard engine.winkelAnzahl > 1 else {
                throw SteuerFehler("keine_winkel", "Diese Datei hat nur einen Winkel.", status: 409)
            }
            guard (1...engine.winkelAnzahl).contains(w) else {
                throw SteuerFehler("ungueltige_anfrage", "Winkel \(w) gibt es nicht (1 bis \(engine.winkelAnzahl)).", status: 400)
            }
            engine.waehleWinkel(w)
            // Der Wechsel oeffnet die Quelle neu: warten, bis er durch ist (hoechstens 15 s)
            for _ in 0..<300 where engine.winkel != w && engine.winkelFehler == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        return ["winkel": .ganz(engine.winkel), "winkel_anzahl": .ganz(engine.winkelAnzahl),
                "fehler": engine.winkelFehler.map { .text($0) } ?? .null]
    }

    func drueckeTaste(_ taste: String) async throws -> JSONWert {
        #if os(tvOS)
        // Build 12 (Auftrag Engine 47): dieselben Kuerzel wie Mac und iPad auf die bestehenden Wege der Siri Remote
        // abgebildet, damit ein Cockpit auf allen Geraeten dasselbe senden kann. Echte Tasten der Fernbedienung
        // (Fokus-Engine) sind das nicht; dafuer fokus_bewegen bzw. pyatv von aussen.
        let o = oberflaeche
        let wirkung: String
        switch taste {
        case "leertaste":
            guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
            o.eingabe()
            engine.togglePlayPause()
            wirkung = engine.state == .playing ? "spielt" : "Pause"
        case "links", "rechts":
            guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
            let r = taste == "links" ? -1 : 1
            o.eingabe()
            engine.skip(by: Double(r * einstellung.spulschritt))
            wirkung = "\(r * einstellung.spulschritt) s"
        case "escape":
            // Wie die Menue-Taste: Karte, Liste, Wiedergabe, sonst einen Schritt zurueck
            if o.naechsteFolge.karte != nil { o.naechsteFolge.abbrechen(); wirkung = "naechste Folge abgebrochen" }
            else if o.spurenSichtbar { o.spurenSichtbar = false; wirkung = "Liste zu" }
            else if o.kapitelSichtbar { o.kapitelSichtbar = false; wirkung = "Kapitelleiste zu" }
            else if sitzung.spielt { sitzung.schliessen(engine: engine); wirkung = "Wiedergabe beendet" }
            else {
                let vorher = bildschirm
                zurueck()
                wirkung = bildschirm == vorher && o.pfad.isEmpty ? "schon am Anfang" : "zurueck"
            }
        case "i":
            guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
            einstellung.hud.toggle()
            wirkung = einstellung.hud ? "Diagnose an" : "Diagnose aus"
        case "hoch", "runter", "f", "s", "a":
            throw SteuerFehler("nicht_unterstuetzt", "Taste \(taste) gibt es auf tvOS nicht (Lautstaerke regelt der Fernseher; Spuren: ansicht_navigieren, "
                               + "tonspur_waehlen, untertitel_waehlen). Auf tvOS: leertaste, links, rechts, escape, i.", status: 409)
        default:
            throw SteuerFehler("ungueltige_anfrage", "Taste \(taste) gibt es nicht.", status: 400)
        }
        return .objekt(["taste": .text(taste), "wirkung": .text(wirkung),
                        "lautstaerke": .zahl(Double((engine.volume * 100).rounded()) / 100),
                        "ton": engine.selectedAudioTrack.map { .ganz(Int($0)) } ?? .null,
                        "untertitel": engine.selectedSubtitleTrack.map { .ganz(Int($0)) } ?? .null,
                        "hud": .bool(einstellung.hud)])
        #else
        // Vollbild gehoert dem Fenster, nicht der Wiedergabe: f und Escape wirken auch ohne (Lauf AL: nach dem "stopp" von
        // kadenz-pruefen.py stand das Fenster noch im Vollbild, Escape gab 409 nichts_offen)
        #if os(macOS)
        let fenster = ["f", "escape"].contains(taste)
        #else
        let fenster = false
        #endif
        guard sitzung.spielt || fenster else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        let o = oberflaeche
        var wirkung: String
        switch taste {
        case "leertaste":
            o.eingabe()
            engine.togglePlayPause()
            wirkung = engine.state == .playing ? "spielt" : "Pause"
        case "links", "rechts":
            let r = taste == "links" ? -1 : 1
            o.eingabe()
            engine.skip(by: Double(r * einstellung.spulschritt))
            wirkung = "\(r * einstellung.spulschritt) s"
        case "hoch", "runter":
            WiedergabeTasten.lautstaerke(engine, o, taste == "hoch" ? 0.1 : -0.1)
            wirkung = o.tastenHinweis ?? ""
        case "s":
            WiedergabeTasten.untertitel(engine, o)
            wirkung = o.tastenHinweis ?? "keine Untertitel"
        case "a":
            WiedergabeTasten.tonspur(engine, o)
            wirkung = o.tastenHinweis ?? "nur eine Tonspur"
        case "i":
            einstellung.hud.toggle()
            wirkung = einstellung.hud ? "Diagnose an" : "Diagnose aus"
        case "f":
            #if os(macOS)
            guard let w = WiedergabeTasten.hauptfenster else { throw SteuerFehler("nicht_moeglich", "Kein Fenster.", status: 409) }
            let vorher = w.styleMask.contains(.fullScreen)
            w.toggleFullScreen(nil)
            wirkung = vorher ? "Vollbild aus" : "Vollbild an"
            #else
            throw SteuerFehler("nicht_unterstuetzt", "Vollbild gibt es nur am Mac.", status: 409)
            #endif
        case "escape":
            #if os(macOS)
            if !sitzung.spielt {
                guard let w = WiedergabeTasten.hauptfenster, w.styleMask.contains(.fullScreen) else {
                    throw SteuerFehler("nichts_offen", "Es laeuft nichts, und das Fenster ist nicht im Vollbild.", status: 409)
                }
                w.toggleFullScreen(nil)
                wirkung = "Vollbild verlassen"
                break
            }
            #endif
            wirkung = WiedergabeTasten.esc(engine, sitzung, o)
        default:
            throw SteuerFehler("ungueltige_anfrage", "Taste \(taste) gibt es nicht.", status: 400)
        }
        var r: [String: JSONWert] = ["taste": .text(taste), "wirkung": .text(wirkung),
                                     "lautstaerke": .zahl(Double((engine.volume * 100).rounded()) / 100),
                                     "ton": engine.selectedAudioTrack.map { .ganz(Int($0)) } ?? .null,
                                     "untertitel": engine.selectedSubtitleTrack.map { .ganz(Int($0)) } ?? .null,
                                     "hud": .bool(einstellung.hud)]
        #if os(macOS)
        // Vollbild schaltet animiert: kurz warten, dann den Stand lesen
        if taste == "f" || taste == "escape" { try? await Task.sleep(for: .milliseconds(1200)) }
        r["vollbild"] = .bool(WiedergabeTasten.hauptfenster?.styleMask.contains(.fullScreen) ?? false)
        #endif
        return .objekt(r)
        #endif
    }

    func waehleProfil(_ id: String?, pin: String?, karte: Bool) async throws -> JSONWert {
        let p = oberflaeche.profile
        if p.stand != .da { await p.lade(server) }
        guard p.stand == .da else { throw SteuerFehler("keine_profile", "Der Server kennt keine Profile.", status: 409) }
        if let id {
            try await p.waehle(id, pin: pin, server: server)
        } else if karte {
            oberflaeche.einstellungen = false
            p.karteOffen = true
            try? await Task.sleep(for: .milliseconds(400))
        } else {
            throw SteuerFehler("ungueltige_anfrage", "profil_id oder karte: true.", status: 400)
        }
        return p.json()
    }

    func auftraege(titel: String?) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.auftraege
        await l.lade(server)
        let liste = l.liste.filter { titel == nil || $0.titelId == titel }
        var o: [String: JSONWert] = ["stand": .text(l.stand.rawValue), "eintraege": .liste(liste.map(l.struktur))]
        if let m = l.meldung { o["meldung"] = .text(m) }
        if let titel {
            let s = oberflaeche.titelStand(titel)
            await s.ladeWennNoetig(server)
            if let dvd = s.umwandeln {
                let a = l.umwandlung(titel: titel)
                o["umwandeln"] = ["noetig": true, "datei_id": .text(dvd.id), "auftrag": a.map(l.struktur) ?? .null,
                                  "spielt_danach": .bool(l.spielenNachUmwandeln.contains(titel)),
                                  "darf_anlegen": server.darfPflegen.map { .bool($0) } ?? .null]
            } else {
                let alle = s.titel?.fassungen ?? []
                o["umwandeln"] = ["noetig": false, "umgewandelt": alle.first { DVDFassung.istUmgewandelt($0, in: alle) }.map { .text($0.id) } ?? .null,
                                  "kann_mpeg2": .bool(DVDFassung.kannMPEG2)]
            }
        }
        return .objekt(o)
    }

    func legeAuftragAn(titel: String, datei: String?) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let s = oberflaeche.titelStand(titel)
        await s.ladeWennNoetig(server)
        let d = datei ?? (s.titel?.fassungen ?? []).first(where: DVDFassung.istDVDOriginal)?.id
        let a = try await Umwandeln.anlegen(titel: titel, datei: d, lager: oberflaeche.auftraege, server: server)
        return oberflaeche.auftraege.struktur(a)
    }

    func legeErkennenAn(datei: String, spur: Int, sprache: String?) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let a = try await oberflaeche.auftraege.erkennen(datei: datei, titel: nil, spur: spur, sprache: sprache, server: server)
        return oberflaeche.auftraege.struktur(a)
    }

    func legeAuftraegeAn(titel: [String]?, serie: String?, staffel: Int?) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.auftraege
        if l.stand == .unbekannt { await l.lade(server) }
        let e = try await l.stapel(AuftragsStapel(art: .videoUmwandeln, titelIds: titel, serieId: serie, staffel: staffel), server: server)
        oberflaeche.titelListe.setzeUmwandlung(Set(e.eintraege.compactMap(\.titelId)), .wartet)
        return l.struktur(e)
    }

    func dvdsEinreihen(probe: Bool) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let u = oberflaeche.umwandler
        if probe {
            let e = try await u.ladeVorschau(server)
            return u.struktur(e)
        }
        let e = try await u.einreihen(server, auftraege: oberflaeche.auftraege)
        oberflaeche.titelListe.setzeUmwandlung(Set(e.titel.map(\.titelId)), .wartet)
        await oberflaeche.auftraege.lade(server)
        await oberflaeche.auftraege.ladeUmzuwandeln(server)
        await u.ladeUebersicht(server)
        return u.struktur(e)
    }

    func auftraegeUebersicht() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let u = oberflaeche.umwandler
        await u.ladeUebersicht(server)
        switch u.uebersichtStand {
        case .da: if let x = u.uebersicht { return u.struktur(uebersicht: x) }
        case .nicht_unterstuetzt: throw SteuerFehler("nicht_unterstuetzt", "Der Server kennt GET /auftraege/uebersicht nicht.", status: 404)
        case .kein_zugriff: throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht lesen.", status: 403)
        default: break
        }
        throw SteuerFehler("server_fehler", "Uebersicht nicht lesbar.", status: 502)
    }

    func umwandlerEinstellungen() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let u = oberflaeche.umwandler
        await u.ladeEinstellungen(server)
        switch u.einstellungenStand {
        case .da: if let e = u.einstellungen { return u.struktur(einstellungen: e) }
        case .nicht_unterstuetzt: throw SteuerFehler("nicht_unterstuetzt", "Der Server kennt GET /einstellungen nicht.", status: 404)
        case .kein_zugriff: throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht verwalten.", status: 403)
        default: break
        }
        throw SteuerFehler("server_fehler", u.einstellungenFehler ?? "Einstellungen nicht lesbar.", status: 502)
    }

    func setzeUmwandlerEinstellungen(_ aenderung: [String: JSONWert]) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let a: EinstellungenAenderung
        do {
            a = try JSONDecoder().decode(EinstellungenAenderung.self, from: JSONEncoder().encode(JSONWert.objekt(aenderung)))
        } catch {
            throw SteuerFehler("ungueltige_anfrage", "Einstellungen ungueltig: \(error)", status: 400)
        }
        let u = oberflaeche.umwandler
        return u.struktur(einstellungen: try await u.setze(a, server: server))
    }

    func umzuwandeln() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.auftraege
        await l.ladeUmzuwandeln(server)
        return ["anzahl": .ganz(l.umzuwandelnAnzahl ?? 0), "titel": .liste(l.umzuwandeln.map { t in
            var o: [String: JSONWert] = ["titel_id": .text(t.id), "titel": .text(AuftraegeAnsicht.name(t))]
            if let j = t.jahr { o["jahr"] = .ganz(j) }
            if let s = t.serie {
                o["serie_id"] = .text(Serie.schluessel(s))
                o["staffel"] = .ganz(s.staffel)
                o["folge"] = .ganz(s.folge)
            }
            return .objekt(o)
        })]
    }

    func brecheAuftragAb(_ id: String) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.auftraege
        if l.stand == .unbekannt { await l.lade(server) }
        guard l.liste.contains(where: { $0.id == id }) else { throw SteuerFehler("nicht_gefunden", "Auftrag \(id) gibt es nicht.", status: 404) }
        try await l.abbrechen(id, server: server)
        return ["stand": .text(l.stand.rawValue), "eintraege": .liste(l.liste.map(l.struktur))]
    }

    func serverStand() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.serverSeite
        await l.ladeServer(server)
        await l.ladeGesundheit(server)
        if l.gruende.contains(.umwandlerOhneWerkzeug) { await oberflaeche.umwandler.ladeUebersicht(server) }
        if server.darfVerwalten != false { await oberflaeche.umwandler.ladeEinstellungen(server) }
        return l.json(server, umwandler: oberflaeche.umwandler)
    }

    /// Der Server kann die Operation nicht (Faehigkeiten, Checkliste 1.0.0 Abschnitt 4): 409 statt eines 404 vom Server
    static func nichtUnterstuetzt(_ was: String) -> SteuerFehler {
        SteuerFehler("nicht_unterstuetzt", "\(was): kann dieser Server nicht (server_lesen.faehigkeiten).", status: 409)
    }

    /// Selbstaktualisierung lesen (`GET /aktualisierung`, mit `jetzt` vorher `POST /aktualisierung/pruefen`)
    func serverAktualisierung(jetzt: Bool) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.serverSeite
        await l.ladeServer(server)
        if jetzt, server.darfVerwalten == true { await l.aktualisierungPruefen(server) } else { await l.ladeAktualisierung(server) }
        return l.aktualisierungJSON(server)
    }

    /// Angebotene Fassung einspielen; `version` muss die angebotene sein (Bestaetigung ueber die Steuerung)
    func serverAktualisierungEinspielen(version: String, trotzStream: Bool) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        guard server.darfVerwalten != false else {
            throw SteuerFehler("kein_recht", "Einspielen braucht das Recht verwalten des Zugangs der App.", status: 403)
        }
        let l = oberflaeche.serverSeite
        await l.ladeAktualisierung(server)
        guard let a = l.aktualisierung else {
            throw SteuerFehler(l.aktualisierungStand == .kein_zugriff ? "kein_recht" : "nicht_unterstuetzt",
                               "Stand der Aktualisierung nicht lesbar (\(l.aktualisierungStand.rawValue)).",
                               status: l.aktualisierungStand == .kein_zugriff ? 403 : 409)
        }
        guard let v = a.verfuegbar?.version else {
            throw SteuerFehler("keine_aktualisierung", "Der Server bietet keine neuere Fassung an (zustand \(a.zustand.rawValue)).", status: 409)
        }
        guard v == version else {
            throw SteuerFehler("version_passt_nicht", "Angeboten ist \(v), nicht \(version).", status: 409)
        }
        try await l.aktualisierungEinspielen(server, version: v, trotzStream: trotzStream)
        return l.aktualisierungJSON(server)
    }

    func setzeSicherung(_ uhrzeit: String?) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.serverSeite
        do {
            try await l.setzeSicherung(uhrzeit, server: server, umwandler: oberflaeche.umwandler)
        } catch let f as SteuerFehler where f.code == "ungueltige_anfrage" {
            // Der Server lehnt die Uhrzeit ab (400, MediathekClient macht daraus 502): die Eingabe kam vom Aufrufer, also 400
            // mit der Meldung uhrzeit_format des Servers ("Uhrzeit HH:MM, etwa 03:30") in der Sprache der App
            throw SteuerFehler("ungueltige_anfrage", f.meldung, status: 400, serverMeldung: f.serverMeldung, anzeige: Fehlertext.anzeige(f))
        }
        return l.sicherungJSON(server, umwandler: oberflaeche.umwandler)
    }

    func quellen(vorschau: Bool) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.serverSeite
        await l.ladeQuellen(server)
        if vorschau {
            for q in l.quellen where !(l.verwaist(q.id) ?? []).isEmpty { _ = try? await l.vorschau(q.id, server) }
        }
        return l.quellenJSON(server)
    }

    func quelleBefunde(_ quelle: String) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.serverSeite
        if l.quellen.isEmpty { await l.ladeQuellen(server) }
        guard l.quellen.contains(where: { $0.id == quelle }) else {
            throw SteuerFehler("nicht_gefunden", "Quelle \(quelle) unbekannt (quellen_lesen).", status: 404)
        }
        if l.auskunft == nil { await l.ladeServer(server) }
        guard l.faehigkeiten.kann(.befunde) else { throw Self.nichtUnterstuetzt("Befunde (GET /quellen/{id}/befunde)") }
        await l.ladeBefunde(quelle, server)
        guard l.faehigkeiten.kann(.befunde) else { throw Self.nichtUnterstuetzt("Befunde (GET /quellen/{id}/befunde)") }
        guard let b = l.befunde[quelle] else { throw SteuerFehler("nicht_gefunden", "Quelle \(quelle) unbekannt.", status: 404) }
        guard b.daten != nil else {
            let recht = server.darfVerwalten == false
            throw SteuerFehler(recht ? "kein_zugriff" : "server_fehler", b.meldung ?? "Befunde nicht lesbar.", status: recht ? 403 : 502)
        }
        return l.befundeJSON(quelle)
    }

    /// Vorschau fuer quelle_scannen ueber die Steuerung: Quelle, Dateien, zuletzt eingelesen, laufender Scan
    func scanVorschau(_ id: String) -> String {
        let l = oberflaeche.serverSeite
        guard let q = l.quellen.first(where: { $0.id == id }) else { return "Quelle \(id) unbekannt (quellen_lesen)" }
        var t = ["\(q.name): \(ServerSeiteLager.quelleText(q))"]
        if let a = l.scan[id] { t.append("Scan \(a.id) \(a.status.rawValue)") }
        if server.darfPflegen == false { t.append("ohne Recht pflegen") }
        return t.joined(separator: "; ")
    }

    func verbindung(pruefen: Bool) async throws -> JSONWert {
        let w = oberflaeche.verbindung
        if pruefen { await w.jetztVersuchen() }
        var o = w.json(wiedergabe: NetzWiederverbindung.geteilt.aktuell)
        if case .objekt(var x) = o {
            x["neustart"] = oberflaeche.neustart.json()
            x["fortschritt_ausstehend"] = .ganz(melder?.ausstehendAnzahl ?? 0)
            x["fortschritt_nachgemeldet"] = .ganz(melder?.nachgemeldet ?? 0)
            o = .objekt(x)
        }
        return o
    }

    func nichtVerfuegbar() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.nichtAbspielbar
        await l.lade(server)
        return l.json(oberflaeche.freigabe)
    }

    func wiederholeAuftrag(_ id: String) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let l = oberflaeche.auftraege
        if l.stand == .unbekannt { await l.lade(server) }
        guard l.liste.contains(where: { $0.id == id }) else { throw SteuerFehler("nicht_gefunden", "Auftrag \(id) gibt es nicht.", status: 404) }
        let neu = try await l.wiederholen(id, server: server)
        return ["neu": l.struktur(neu), "stand": .text(l.stand.rawValue), "eintraege": .liste(l.liste.map(l.struktur))]
    }

    func merkliste() async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        await oberflaeche.merkliste.ladeWennAlt(server, liste: oberflaeche.titelListe, alter: 5)
        return oberflaeche.merkliste.json()
    }

    func setzeMerkliste(_ titel: String, _ an: Bool) async throws -> JSONWert {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        let m = oberflaeche.merkliste
        if m.stand == .unbekannt { await m.lade(server, liste: oberflaeche.titelListe) }
        try await m.setze(titel, an, server: server, liste: oberflaeche.titelListe)
        return m.json()
    }

    func zuordnungAendern(_ titel: String, _ felder: [String: JSONWert]) async throws -> JSONWert {
        if case .titel(let offen)? = oberflaeche.pfad.last, offen == titel, !sitzung.spielt {} else { try await oeffneTitel(titel) }
        guard server.darfPflegen == true else { throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen.", status: 403) }
        let s = oberflaeche.titelStand(titel)
        s.aendernOeffnen()
        func text(_ k: String) -> String? {
            switch felder[k] {
            case .text(let t)?: t
            case .ganz(let n)?: String(n)
            case .zahl(let z)?: String(Int(z))
            case .null?: ""
            default: nil
            }
        }
        if let t = text("titel") { s.zuordnungEingabe.titel = t }
        if let j = text("jahr") { s.zuordnungEingabe.jahr = j }
        if let a = text("art") {
            guard a == "film" || a == "folge" else { throw SteuerFehler("ungueltige_anfrage", "art: film oder folge.", status: 400) }
            s.zuordnungEingabe.folge = a == "folge"
        }
        if let v = text("serie") { s.zuordnungEingabe.serie = v }
        if let v = text("staffel") { s.zuordnungEingabe.staffel = v }
        if let v = text("folge") { s.zuordnungEingabe.nummer = v }
        if let f = await s.aendern(server, oberflaeche: oberflaeche) { throw SteuerFehler("zuordnung", f, status: 400) }
        let i = s.titel?.identitaet
        return .objekt(["titel_id": .text(titel), "status": .text(i?.status.rawValue ?? "-"),
                        "meldung": s.zuordnungMeldung.map { .text($0) } ?? .null, "rueckgaengig": .bool(s.zuordnungRueckgaengig != nil),
                        "identitaet": i.flatMap { try? JSONWert.aus($0) } ?? .null])
    }

    func bestaetigeHinweis(_ id: String, aktion: String) async throws -> JSONWert {
        try oberflaeche.einrichtung.bestaetige(id, aktion: aktion)
    }

    func altersfreigabe() async -> JSONWert {
        await oberflaeche.freigabe.ladeWennNoetig(server)
        return oberflaeche.freigabe.json(ausgeblendet: oberflaeche.titelListe.ausgeblendet)
    }

    func setzeAltersfreigabe(_ a: JSONWert) async throws -> JSONWert {
        let f = oberflaeche.freigabe
        let stufe = a["stufe"]?.ganz
        if a["stufe"] != nil, a["stufe"] != .null, stufe == nil { throw SteuerFehler("ungueltige_anfrage", "stufe: Zahl (0, 6, 12, 16, 18) oder null.", status: 400) }
        let aus = a["aus"]?.bool == true || a["stufe"] == .null
        try f.setze(pin: a["pin"]?.text, stufe: stufe, aus: aus, ohneFSKZeigen: a["ohne_fsk_zeigen"]?.bool, neuePin: a["neue_pin"]?.text)
        await f.lade(server)
        if case .titel(let id)? = oberflaeche.pfad.last, let t = oberflaeche.titelStand(id).titel, !f.zeigt(f.urteil(t)) {
            if sitzung.spielt, sitzung.titelID == id { sitzung.schliessen(engine: engine) }
        }
        return f.json(ausgeblendet: oberflaeche.titelListe.ausgeblendet)
    }

    func entsperreTitel(_ titel: String, pin: String) throws -> JSONWert {
        try oberflaeche.freigabe.entsperre(titel, pin: pin)
        return oberflaeche.freigabe.json(ausgeblendet: oberflaeche.titelListe.ausgeblendet)
    }

    func setzeMediathekFilter(_ f: MediathekFilter) async throws -> Ansicht {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server; erst server_verbinden und server_koppeln.", status: 409) }
        let l = oberflaeche.titelListe
        var k = l.kriterien
        var art = l.filter
        if let a = f.art {
            guard let neu = TitelListe.Filter(rawValue: a) else { throw SteuerFehler("ungueltige_anfrage", "art: alle, filme oder serien.", status: 400) }
            art = neu
        }
        if let g = f.genre {
            let t = g.trimmingCharacters(in: .whitespaces)
            // Name statt ID: die ID aus GET /genres nehmen, wenn der Name passt (der Server nimmt auch Namen)
            k.genre = t.isEmpty ? nil : l.genreID(name: t) ?? t
        }
        for (wert, pfad) in [(f.jahrVon, \TitelListe.Kriterien.jahrVon), (f.jahrBis, \TitelListe.Kriterien.jahrBis)] {
            guard let j = wert else { continue }
            guard j == 0 || (1000...9999).contains(j) else { throw SteuerFehler("ungueltige_anfrage", "Jahr vierstellig oder 0.", status: 400) }
            k[keyPath: pfad] = j == 0 ? nil : j
        }
        if let v = k.jahrVon, let b = k.jahrBis, v > b { throw SteuerFehler("ungueltige_anfrage", "jahr_von liegt nach jahr_bis.", status: 400) }
        if let o = f.sortierung {
            guard o.isEmpty || TitelListe.Kriterien.sortierungen.contains(o) || o == "-name" else {
                throw SteuerFehler("ungueltige_anfrage", "sortierung: name, jahr, hinzugefuegt, laufzeit, mit - absteigend, oder leer.", status: 400)
            }
            k.sortierung = o.isEmpty || o == "name" ? nil : o
        }
        oberflaeche.einstellungen = false
        if sitzung.spielt { sitzung.schliessen(engine: engine) }
        if oberflaeche.pfad != [.mediathek] { oberflaeche.pfad = [.mediathek] }
        l.filter = art
        oberflaeche.bereich = .zu(art)
        l.kriterien = k
        if let s = f.suche { l.suche = s }
        await l.ladeWennNoetig(server)
        await oberflaeche.weiterschauen.ladeWennAlt(server, liste: l)
        return ansicht()
    }

    func setzeDiagnoseAnzeige(an: Bool) async -> JSONWert {
        einstellung.hud = an
        // Kurz warten, damit eine eben eingeblendete Messung erste Werte hat
        if an, sitzung.spielt { try? await Task.sleep(for: .milliseconds(1200)) }
        return ["an": .bool(einstellung.hud), "werte": an ? await hudWerte() : [:]]
    }

    func bildraender() async -> JSONWert {
        BildraenderPruefung.geteilt.stand(gezeigt: await engine.diagnostics().displayedGeometrie)
    }

    func setzeBildraender(aktiv: Bool?, muster: Bool?, versatzX: Double?, versatzY: Double?, groesse: Double?,
                          zuruecksetzen: Bool, speichern: Bool) async -> JSONWert {
        let p = BildraenderPruefung.geteilt
        // Einschalten zuerst, Ausschalten zuletzt (verwirft Ungespeichertes): so gelten Werte und Speichern einer
        // Anfrage mit aktiv false noch
        if aktiv == true { p.aktiv = true }
        if zuruecksetzen { p.zuruecksetzen() }
        if let muster { p.muster = muster }
        p.setze(versatzX: versatzX, versatzY: versatzY, groesse: groesse)
        if speichern { p.speichern() }
        if aktiv == false { p.aktiv = false }
        // Ebene neu gelegt und eine Messung der Tafel abwarten
        try? await Task.sleep(for: .milliseconds(300))
        return await bildraender()
    }

    /// Zahlen des HUD (leer, solange es nicht in der Wiedergabe misst)
    func hudWerte() async -> JSONWert {
        guard HUDMessung.geteilt.laeuft else { return [:] }
        return .objekt(HUDStand.lies(engine, await engine.diagnostics()).werte)
    }

    func diagnose() async -> JSONWert {
        Ruckelprotokoll.geteilt.arbeit("diagnose_lesen")
        let roh = await engine.diagnostics()
        var d = (try? JSONWert.aus(roh)) ?? [:]
        if case .objekt(var o) = d {
            // Hoertest (Lauf AM): Tonweg, Zaehler und Eingriffe mit Pruefung je Punkt
            o["hoertest"] = Hoertest.stand(roh, titelID: sitzung.titelID, dateiID: sitzung.dateiID,
                                           tonPCM: einstellung.tonSelbstDekodieren)
            if HUDMessung.geteilt.laeuft { o["hud"] = await hudWerte() }
            o["anzeige"] = Anzeigemodus.geteilt.stand()
            // ansicht_navigieren titel_id: wie oft die Detailseite neu gesetzt werden musste (docs/offen.md 1r)
            // und wer den Pfad zuletzt schrieb (app oder stapel = NavigationStack), die letzten 40 Aenderungen
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            o["steuerung"] = .objekt(["pfad_nachgesetzt": .ganz(pfadNachgesetzt),
                                      "pfad_protokoll": .liste(oberflaeche.pfadProtokoll.map {
                                          ["zeit": .text(f.string(from: $0.zeit)), "von": .text($0.von), "stelle": .liste($0.stelle.map(JSONWert.text)),
                                           "alt": .liste($0.alt.map(JSONWert.text)), "neu": .liste($0.neu.map(JSONWert.text))]
                                      })])
            // Lage der Videoebene und Geometrie der Bilder (Befund Apple TV 13, Balken links)
            o["geometrie"] = VideoLage.geteilt.stand(gezeigt: roh.displayedGeometrie, arten: roh.bildGeometrie)
            // Bildrate anpassen und Kadenz (docs/offen.md 0s (1)): Anzeige-Hz, Inhaltsrate, verworfen je s, Streuung
            let gemessen = HUDMessung.geteilt.displayHz ?? Anzeigemodus.geteilt.stand().objekt?["gemessen_hz"]?.zahl
            o["bildrate_anpassen"] = BildrateAnpassen.geteilt.stand(gemessenHz: gemessen)
            o["kadenz"] = kadenzStand(gemessenHz: gemessen, hud: o["hud"]?.objekt)
            // Speicher je Bereich auch ohne Glaettung (Vergleich; mit Glaettung zusaetzlich unter glaettung_zahlen.speicher)
            o["speicher"] = .objekt(["bereiche": Self.speicherBereicheJSON(SpeicherBereiche.messenGepuffert())])
            // Energie (Auftrag Engine 26, Punkt 4): Akku, Verbrauch je Minute mit und ohne Glaettung, Reichweite, Thermik
            // ueber die Zeit; auch ohne Glaettung (Vergleichslauf), mit Glaettung zusaetzlich unter glaettung_zahlen.strom
            let strom = Energie.json(engine, dienst: GlaettungsDienst.geteilt)
            o["strom"] = strom
            if var g = Self.glaettungZahlen(roh.wandler, zuletzt: roh.wandlerZuletzt, netz: roh.glaettungNetz)?.objekt {
                // Automatik (Auftrag Engine 18): Wunsch, Wahl mit Grund, Ruhe, Rueckfaelle und Wechsel mit Stelle
                g["wunsch"] = .text(GlaettungsDienst.geteilt.wunsch.rawValue)
                if let e = roh.glaettungWahl {
                    g["gewaehlt"] = .text(e.modus.rawValue); g["automatisch"] = .bool(e.automatisch); g["wahl_grund"] = .text(e.grund)
                }
                g["ruht"] = .bool(roh.glaettungRuht ?? false)
                if let p = roh.glaettungProtokoll { g["protokoll"] = .liste(p.map { .text($0) }) }
                // Start und Spulen (Auftrag Engine 20, Punkt 3): der letzte, mit erstem Bild und erstem Zwischenbild
                if let st = roh.wiedergabestart?.last { g["start"] = Self.startJSON(st) }
                g["strom"] = strom
                o["glaettung_zahlen"] = .objekt(g)
            }
            // Alle Starts dieser Wiedergabe (Oeffnen, Spulen, Neuaufsetzen), auch ohne Glaettung; die App-Startfolge
            // (Anfragen beim App-Start) steht weiter unter "startfolge"
            o["wiedergabestart"] = .liste((roh.wiedergabestart ?? []).map(Self.startJSON))
            // Vorgewaermte Prozessor-Konfigurationen (Detailseite, Auftrag Engine 28): "niedrigeLatenz 720x576 n=1: 1440 ms"
            o["vorgewaermt"] = .liste((roh.vorgewaermt ?? []).map { .text($0) })
            if let w = sitzung.fassungsWahl, sitzung.titelID != nil { o["fassungswahl"] = .text(w) }
            // Aenderungen der Zuordnung nachgezogen (eigene und zuordnung.geaendert vom Server)
            o["zuordnung"] = oberflaeche.zuordnungsNachzug.stand
            // Einstellungen > Auftraege: je Oeffnen ms bis zum Erscheinen und Auswertungen von body (offen.md 1m)
            o["auftraege_oeffnen"] = AuftraegeMessung.json()
            // mit dem Fokus (wie ansicht_lesen.fokus, aber ohne die Elementliste: bei 10.000 Titeln 1 MB und 200 ms im
            // Hauptfaden, das stoert eine Messung beim Rollen)
            var fl = Fluessigkeit.geteilt.json()
            if case .objekt(var f) = fl {
                f["fokus"] = oberflaeche.fokus.map { .text($0) } ?? .null
                // Befund 14/16: schlichte Vergroesserung (Standard) oder Karten-Effekt des Systems (`-kachel-stil karte`)
                f["kachel_stil"] = .text(Startargumente.kachelEinfach ? "einfach" : "karte")
                fl = .objekt(f)
            }
            o["oberflaeche"] = fl
            o["mediathek_last"] = KatalogLast.json(liste: oberflaeche.titelListe, poster: PosterLager.aktuell)
            o["ton_pcm"] = Self.tonPCMStand(einstellung: einstellung.tonSelbstDekodieren)
            o["ton_aus"] = tonAusStand()
            o["server_last"] = ServerLastWaechter.geteilt.json()
            // 429 des Servers: Abweisungen, aufgegeben, gewartet (Anfragegrenze, nie Schleife)
            if let g = try? JSONWert.aus(await Anfragegrenze.geteilt.stand()) { o["anfragegrenze"] = g }
            // Gestaffelter Start: wann der Kern fertig war und wann die nachrangigen Abfragen losgingen (Startfolge.swift)
            o["startfolge"] = .liste(Startfolge.protokoll.map { .text($0) })
            o["wiederherstellung"] = oberflaeche.wiederherstellung.json()
            // Szenenwechsel mit Uhrzeit, Zusammenhang und Vermutung; wie der vorige Lauf endete (Befund 11)
            o["lebenslauf"] = Lebenslauf.json()
            // Was Feedback & Support anhaengen wuerde (Haekchen an oder aus), zum Pruefen auf Tokens und Namen
            o["feedback_anhang"] = .text(await DiagnoseAnhang.erstellen(engine: engine, server: server))
            // Ruckel-Protokoll der letzten Minute (Lauf AL): Hauptthread, verworfene Bilder, Netz, regelmaessige Arbeiten
            o["ruckeln"] = Ruckelprotokoll.geteilt.json()
            #if os(macOS)
            // Mac im Alltag: Ruhezustand gesperrt, Fenster gemerkt, Vollbild, Ausgabegeraet des Tons
            var mac: [String: JSONWert] = [:]
            for (k, v) in MacAlltag.stand() {
                if let b = v as? Bool { mac[k] = .bool(b) } else if let t = v as? String { mac[k] = .text(t) }
            }
            mac["ton_geraet"] = roh.tonGeraet.map { .text($0) } ?? .null
            mac["ton_geraet_wechsel"] = .ganz(roh.tonGeraetWechsel)
            o["mac"] = .objekt(mac)
            #endif
            o["suche"] = sucheStand()
            d = .objekt(o)
        }
        return d
    }

    /// Suche der Mediathek beim Tippen: Anfragen, abgebrochene (neue Eingabe), hoechstens gleichzeitig im Flug (soll 1)
    func sucheStand() -> JSONWert {
        let z = oberflaeche.titelListe.suchZahlen
        return .objekt(["anfragen": .ganz(z.anfragen), "nachgeladen": .ganz(z.nachgeladen), "abgebrochen": .ganz(z.abgebrochen), "im_flug": .ganz(z.imFlug),
                        "hoechstens_im_flug": .ganz(z.hoechstensImFlug), "letzte_ms": z.letzteMs.map { .zahl($0) } ?? .null,
                        "letzter_text": z.letzterText.map { .text($0) } ?? .null,
                        "letzte_treffer": z.letzteTreffer.map { .ganz($0) } ?? .null,
                        "verzoegerung_ms": .ganz(250)])
    }

    /// Mac: Anzeigemodus im Vollbild umschalten (nur dort)
    func anzeigeUmschaltenEinstellung() -> [Einstellung] {
        #if os(macOS)
        [Einstellung(name: "app.anzeige_umschalten", wert: .bool(einstellung.anzeigeUmschalten), typ: "boolean",
                     beschreibung: "Mac: im Vollbild den Anzeigemodus auf eine feste Rate mit ganzem Vielfachen schalten (25 Bilder/s → 50 Hz), beim Verlassen zurueck; Stand in diagnose_lesen unter bildrate_anpassen.modus")]
        #else
        []
        #endif
    }

    // MARK: Diagnose-Export (Geraetelaeufe)

    /// Eine Datei fuer Geraetelaeufe: Ruckel-Protokoll, Kadenz, Hoertest und Feedback-Anhang oben, dazu App, Geraet,
    /// Wiedergabe und der Rest von diagnose_lesen. Am Mac per Sicherungsdialog (Hilfe ▸ Diagnose exportieren …) oder
    /// `diagnose_exportieren` mit `pfad`; auf iOS und tvOS kommt sie in der Antwort von `diagnose_exportieren` zurueck.
    func diagnosePaket() async -> (name: String, daten: Data, inhalt: JSONWert) {
        let d = await diagnose()
        var rest = d.objekt ?? [:]
        var o: [String: JSONWert] = ["art": .text("cinevia-diagnose"), "version": .ganz(1)]
        let jetzt = Date()
        o["erstellt"] = .text(ISO8601DateFormatter().string(from: jetzt))
        let info = Bundle.main.infoDictionary ?? [:]
        o["app"] = .objekt(["version": .text(info["CFBundleShortVersionString"] as? String ?? "?"),
                            "build": .text(info["CFBundleVersion"] as? String ?? "?"), "plattform": .text(Self.plattform),
                            "system": .text(ProcessInfo.processInfo.operatingSystemVersionString)])
        if let g = try? JSONWert.aus(geraet()) { o["geraet"] = g }
        if let z = try? JSONWert.aus(zustand()) { o["wiedergabe"] = z }
        for k in ["ruckeln", "kadenz", "hoertest", "feedback_anhang"] {
            o[k] = rest.removeValue(forKey: k) ?? .null
        }
        o["diagnose"] = .objekt(rest)
        let inhalt = JSONWert.objekt(o)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let daten = (try? e.encode(inhalt)) ?? Data()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let geraet = geraetName.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined()
        return ("cinevia-diagnose-\(geraet)-\(f.string(from: jetzt)).json", daten, inhalt)
    }

    func diagnoseExportieren(pfad: String?) async throws -> JSONWert {
        let p = await diagnosePaket()
        var o: [String: JSONWert] = ["datei_name": .text(p.name), "bytes": .ganz(p.daten.count)]
        guard let pfad, !pfad.isEmpty else {
            o["inhalt"] = p.inhalt
            return .objekt(o)
        }
        #if os(macOS)
        // Sandbox: schreiben geht in den Container und (Berechtigung files.downloads) in den Download-Ordner;
        // "downloads" ist die Abkuerzung dafuer
        var url = pfad.lowercased() == "downloads"
            ? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()))
            : URL(fileURLWithPath: (pfad as NSString).expandingTildeInPath)
        var ordner: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &ordner), ordner.boolValue {
            url.appendPathComponent(p.name)
        }
        do {
            try p.daten.write(to: url, options: .atomic)
        } catch {
            throw SteuerFehler("nicht_moeglich", "Diagnose nicht geschrieben nach \(url.path): \(error.localizedDescription) "
                               + "(die App laeuft in der Sandbox: pfad \"downloads\" schreibt in den Download-Ordner; ohne pfad steht "
                               + "die Datei in der Antwort)", status: 409)
        }
        // Container/Data/Downloads ist in der Sandbox ein Verweis auf den echten Download-Ordner
        o["pfad"] = .text(url.resolvingSymlinksInPath().path)
        return .objekt(o)
        #else
        throw SteuerFehler("nicht_unterstuetzt", "pfad gibt es nur am Mac; ohne pfad steht die Datei in der Antwort (inhalt, datei_name).",
                           status: 422)
        #endif
    }

    #if os(macOS)
    /// Hilfe ▸ Diagnose exportieren …: Sicherungsdialog mit vorgeschlagenem Namen
    func diagnoseSichern() async {
        let p = await diagnosePaket()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = p.name
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Ruckel-Protokoll, Kadenz, Hörtest und Feedback-Anhang in einer Datei")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try p.daten.write(to: url, options: .atomic)
            Startargumente.log("DIAGNOSE exportiert \(url.path) (\(p.daten.count) Bytes)")
        } catch {
            let a = NSAlert(error: error)
            a.runModal()
        }
    }
    #endif

    /// Zaehler des Wandlers fuer diagnose_lesen (`glaettung_zahlen`, nur solange er laeuft): Schnitte, an denen er das
    /// alte Bild wiederholte statt zu mischen, und was er interpolierte (Befund des Owners: Mischbilder an Schnitten)
    /// `glaettung_zahlen` in diagnose_lesen: Zaehler des Wandlers (nach dem Abschalten die letzten, `wandler_aktiv` false)
    /// und das Sicherheitsnetz (Anlauf, Fenster, Urteil, Grund)
    /// Wiedergabestart als JSON (ms seit open bzw. seek; "gezeigt" aus dem Takt gerechnet, Wiedergabestart.swift)
    static func startJSON(_ st: Wiedergabestart) -> JSONWert {
        func z(_ v: Double?) -> JSONWert { v.map { .zahl(($0 * 10).rounded() / 10) } ?? .null }
        var o: [String: JSONWert] = ["art": .text(st.art), "ziel_s": .zahl(st.zielS), "weg": .text(st.weg), "text": .text(st.kurz),
                                     "bereit_ms": z(st.bereitMs), "erstes_bild_ms": z(st.erstesBildMs), "spielen_ms": z(st.spielenMs),
                                     "gezeigt_ms": z(st.gezeigtMs), "zwischenbild_eingereiht_ms": z(st.paarEingereihtMs),
                                     "zwischenbild_gezeigt_ms": z(st.paarMs), "aufgesetzt": .ganz(st.aufsetzen.count)]
        o["aufsetzen"] = .liste(st.aufsetzen.map { a in
            ["grund": .text(a.grund), "ziel_s": .zahl(a.zielS), "beginn_ms": z(a.beginnMs), "wandler_ms": z(a.wandlerMs),
             "einrichten_ms": z(a.einrichtenMs), "wandler_parallel": a.wandlerParallel.map { .bool($0) } ?? .null,
             "spulen_ms": z(a.spulenMs), "vorrat_ms": z(a.vorratMs)]
        })
        if let l = st.anlauf {
            o["anlauf"] = ["modus": .text(l.modus), "versteckt": .ganz(l.versteckt), "erstes_dekodiert_ms": z(l.erstesDekodiertMs),
                           "erste_ausgabe_ms": z(l.ersteAusgabeMs), "quellbilder": .ganz(l.quellbilder),
                           "erster_aufruf_beginn_ms": z(l.ersterAufrufBeginnMs), "erster_aufruf_ms": z(l.ersterAufrufMs),
                           "erster_aufruf_fehler": l.ersterAufrufFehler.map(JSONWert.text) ?? .null,
                           "erstes_zwischenbild_ms": z(l.erstesZwischenbildMs), "warten_ab_ms": z(l.wartenAbMs)]
        }
        return .objekt(o)
    }

    /// Speicher des Prozesses je Bereich: Ledger (Fussabdruck, anonym, Grafik/Medien/Neural, purgeable) und Regionen nach Tag.
    /// purgeable (nicht fluechtig) zaehlt im Fussabdruck, liegt aber zum Teil schon in intern/grafik (nicht addieren)
    static func speicherBereicheJSON(_ b: SpeicherBereiche) -> JSONWert {
        .objekt([
            "footprint_mb": .zahl(b.footprintMB), "footprint_spitze_mb": .zahl(b.footprintSpitzeMB),
            "intern_mb": .zahl(b.internMB), "komprimiert_mb": .zahl(b.komprimiertMB), "grafik_mb": .zahl(b.grafikMB),
            "medien_mb": .zahl(b.medienMB), "neural_mb": .zahl(b.neuralMB), "purgeable_mb": .zahl(b.purgeableMB),
            "purgeable_fluechtig_mb": .zahl(b.purgeableFluechtigMB),
            "regionen": .objekt(Dictionary(uniqueKeysWithValues: b.bereiche.map { r in
                (r.name, JSONWert.objekt(["mb": .zahl(r.mb), "resident_mb": .zahl(r.residentMB), "anzahl": .ganz(r.regionen)]))
            })),
            "messung_ms": .zahl(b.messungMs)])
    }

    static func glaettungZahlen(_ aktiv: BildratenWandler.Statistik?, zuletzt: BildratenWandler.Statistik? = nil,
                                netz: GlaettungsNetz.Stand? = nil) -> JSONWert? {
        var sn: JSONWert?
        if let n = netz {
            var o: [String: JSONWert] = [
                "urteil": .text(n.urteil), "anlauf_grund": .text(n.anlaufGrund), "anlauf_rest_s": .zahl((n.anlaufRestS * 10).rounded() / 10),
                "fenster_zu_spaet": .ganz(n.fensterSpaet), "fenster_ausgegeben": .ganz(n.fensterAusgegeben),
                "zu_spaet_im_anlauf": .ganz(n.spaetImAnlauf), "hoechster_anteil": .zahl((n.hoechsterAnteil * 1000).rounded() / 1000),
                "grenze_zu_spaet": .ganz(n.grenzeSpaet), "grenze_anteil": .zahl(n.grenzeAnteil),
                "anlauf_s": .zahl(n.anlaufS), "fenster_s": .zahl(n.fensterS),
                "modus": .text(n.modus), "meldungen": .ganz(n.meldungen), "renderer_zaehler": .bool(n.rendererZaehler),
                // Pipeline-Latenz: beim Einreihen gegen den Takt (kein Urteil daraus; Befund 36bca63)
                "pipeline_spaet_eingereiht": .ganz(n.spaetAlle), "pipeline_spaet_ueber_ein_bild": .ganz(n.spaetDeutlich),
                "pipeline_verspaetung_ms_mittel": .zahl(n.verspaetungMsMittel), "pipeline_verspaetung_ms_max": .zahl(n.verspaetungMsMax)]
            if let v = n.rendererVerworfen { o["renderer_verworfen"] = .ganz(v) }
            // Kadenz-Urteil (zweiter Befund 68af257), Ruhe und Wiederanlauf, Wechsel, Last des Geraets
            o["kadenz_defekt"] = .ganz(n.kadenzDefekt); o["kadenz_ausgegeben"] = .ganz(n.kadenzAusgegeben)
            o["kadenz_hoechster_anteil"] = .zahl(n.kadenzHoechsterAnteil)
            o["kadenz_grenze_anteil"] = .zahl(GlaettungsNetz.kadenzAnteil); o["kadenz_fenster_s"] = .zahl(GlaettungsNetz.kadenzFensterS)
            // Verworfene zaehlen nur mit Ursache (Befund 671e162); ohne Ursache nur gezaehlt
            o["kadenz_verworfen"] = .ganz(n.kadenzVerworfen); o["kadenz_ohne_zwischenbild"] = .ganz(n.kadenzOhneZwischenbild)
            if let u = n.kadenzUrsache { o["kadenz_ursache"] = .text(u) }
            o["kadenz_ohne_ursache"] = .ganz(n.kadenzOhneUrsache)
            o["kadenz_ohne_ursache_hoechster_anteil"] = .zahl(n.kadenzOhneUrsacheHoechsterAnteil)
            o["kadenz_ursache_bilder"] = .ganz(GlaettungsNetz.kadenzUrsacheBilder)
            o["rueckfaelle"] = .ganz(n.rueckfaelle); o["wiederanlaeufe"] = .ganz(n.wiederanlaeufe); o["wechsel"] = .ganz(n.wechsel)
            if let v = n.ruhigS { o["ruhig_s"] = .zahl(v) }
            if let v = n.wiederanlaufInS { o["wiederanlauf_in_s"] = .zahl(v) }
            if let v = n.letzterRueckfall { o["letzter_rueckfall"] = .text(v) }
            if let l = n.last {
                o["last"] = .objekt(["system_prozent": .zahl(l.systemProzent), "app_prozent": .zahl(l.eigeneProzent),
                                     "fremd_prozent": .zahl((l.fremdProzent * 10).rounded() / 10), "kerne": .ganz(l.kerne),
                                     "thermik": .text(l.thermik), "stromsparen": .bool(l.stromsparen)])
            }
            if let u = n.lastUrsache { o["ursache"] = .text(u) }
            if let v = n.vorsprungMsMittel { o["pipeline_vorsprung_ms_mittel"] = .zahl(v) }
            if let v = n.vorsprungMsMin { o["pipeline_vorsprung_ms_min"] = .zahl(v) }
            if let g = n.grund { o["grund"] = .text(g) }
            sn = .objekt(o)
        }
        // Speicher je Bereich (Auftrag Engine 22): frisch gemessen, nicht aus den letzten Zahlen des Wandlers
        let bereiche = speicherBereicheJSON(SpeicherBereiche.messenGepuffert())
        guard let w = aktiv ?? zuletzt else { return sn.map { .objekt(["wandler_aktiv": .bool(false), "sicherheitsnetz": $0]) } }
        var o: [String: JSONWert] = [
            "wandler_aktiv": .bool(aktiv != nil), "signatur_us_max": .zahl((w.signaturUsMax * 10).rounded() / 10),
            "schnitterkennung": .bool(w.schnitterkennung), "schnitte_erkannt": .ganz(w.schnitteErkannt),
            "helligkeitsspruenge": .ganz(w.helligkeitsspruenge), "nachlauf": .ganz(w.nachlauf),
            "interpoliert": .ganz(w.zwischenbilder), "wiederholt": .ganz(w.wiederholt), "durchgereicht": .ganz(w.durchgereicht),
            "ohne_signatur": .ganz(w.ohneSignatur), "signatur_us": .zahl((w.signaturUsMittel * 10).rounded() / 10)]
        if let t = w.letzterSchnittS { o["letzter_schnitt_s"] = .zahl((t * 1000).rounded() / 1000) }
        if let v = w.letzterSchnittWert { o["letzter_schnitt_wert"] = .zahl((v * 1000).rounded() / 1000) }
        if let m = w.letzterSchnittMedian { o["letzter_schnitt_median"] = .zahl((m * 1000).rounded() / 1000) }
        // Latenzgrenze (Befund 36bca63) und Verlauf alle 10 s
        o["uebersprungene_paare"] = .ganz(w.uebersprungenePaare)
        o["uebersprungene_bilder"] = .ganz(w.uebersprungeneBilder)
        o["aufhol_phasen"] = .ganz(w.aufholPhasen)
        o["prozessor_ms_mittel"] = .zahl((w.prozessorMsMittel * 10).rounded() / 10)
        o["prozessor_ms_max"] = .zahl((w.prozessorMsMax * 10).rounded() / 10)
        o["prozessor_ms_schaetzung"] = .zahl(w.prozessorMsSchaetzung)
        // Scheitert der Prozessor (Befund 206b016: niedrigeLatenz am Mac), mit Code
        o["prozessor_aufrufe"] = .ganz(w.prozessorAufrufe)
        o["prozessor_fehler"] = .ganz(w.prozessorFehler)
        if let f = w.letzterFehler { o["letzter_fehler"] = .text(f) }
        o["latenz_ms_mittel"] = .zahl((w.latenzMsMittel * 10).rounded() / 10)
        o["ruhe"] = .bool(w.ruhe); o["ruhe_bilder"] = .ganz(w.ruheBilder)
        if let v = w.vorsprungMsLetzter { o["vorsprung_ms_letzter"] = .zahl(v) }
        if let v = w.vorsprungMsMin { o["vorsprung_ms_min"] = .zahl((v * 10).rounded() / 10) }
        // Prozessor-Spitzen mit Art (Befund 671e162: 485 ms) und Aufrufe ohne Anschluss (submissionMode random)
        o["spitzen_gesamt"] = .ganz(w.spitzenGesamt); o["nicht_fortlaufend"] = .ganz(w.nichtFortlaufend)
        // Anlaeufe nach einer Luecke ohne Aufruf (Pause, Ruhe, Puffern; Befund f657137) und der letzte Anlauf
        o["kalt_anlaeufe"] = .ganz(w.kaltAnlaeufe)
        // Watchdog (Befund f657137-2): Aufrufe ueber der Grenze, Paare im Notlauf mit Quellbildern
        o["ueberfaellige_aufrufe"] = .ganz(w.ueberfaelligeAufrufe)
        o["notlauf_paare"] = .ganz(w.notlaufPaare)
        o["aufruf_grenze_ms"] = .zahl(BildratenWandler.aufrufGrenzeS * 1000)
        if let ms = w.letzterUeberfaelligerAufrufMs { o["letzter_ueberfaelliger_aufruf_ms"] = .zahl(ms) }
        let an = w.anlauf
        var anl: [String: JSONWert] = ["modus": .text(an.modus), "quellbilder": .ganz(an.quellbilder)]
        if let v = an.nachLueckeS { anl["nach_luecke_s"] = .zahl(v) }
        if let v = an.ersterAufrufMs { anl["erster_aufruf_ms"] = .zahl(v) }
        if let v = an.wartenAbMs { anl["warten_ab_ms"] = .zahl(v) }
        if let v = an.erstesZwischenbildMs { anl["erstes_zwischenbild_ms"] = .zahl(v) }
        o["anlauf"] = .objekt(anl)
        o["spitzen"] = .liste(w.spitzen.map { sp in
            var e: [String: JSONWert] = ["t": .zahl(sp.t), "pts": .zahl(sp.pts), "ms": .zahl(sp.ms), "art": .text(sp.art),
                                         "wartend_ausgabe": .ganz(sp.wartendAusgabe), "speicher_mb": .zahl(sp.speicherMB)]
            if let v = sp.vorsprungMs { e["vorsprung_ms"] = .zahl(v) }
            return .objekt(e)
        })
        // Speicher je Halter (Auftrag Engine 19 (c)) und kompakte Ausgabe (420v statt RGhA)
        let sp = w.speicher
        o["speicher"] = .objekt([
            "prozess_mb": .zahl(sp.prozessMB), "grund_mb": .zahl(sp.grundMB), "einrichtung_mb": .zahl(sp.einrichtungMB),
            "bildpuffer_anzahl": .ganz(sp.eindeutigAnzahl), "bildpuffer_mb": .zahl(sp.eindeutigMB), "rest_mb": .zahl(sp.restMB),
            "halter": .objekt(Dictionary(uniqueKeysWithValues: sp.halter.map { h in
                (h.name, JSONWert.objekt(["anzahl": .ganz(h.anzahl), "mb": .zahl(h.mb), "formate": .text(h.formate)]))
            })),
            // Pools im Fluss (Befund f657137: Rest 608 MB): verschiedene Flaechen der letzten 10 s je Pool
            // lebende Flaechen je Pool, davon frei im Pool, und Neuanlagen seit dem Einrichten (Engine 22)
            "pools": .objekt(Dictionary(uniqueKeysWithValues: sp.pools.map { h in
                (h.name, JSONWert.objekt(["anzahl": .ganz(h.anzahl), "mb": .zahl(h.mb), "formate": .text(h.formate),
                                          "frei": .ganz(h.frei), "frei_mb": .zahl(h.freiMB), "neu": .ganz(h.neu),
                                          // Engine 24, Punkt 3: davon fluechtig (zaehlt nicht im Fussabdruck)
                                          "fluechtig": .ganz(h.fluechtig), "fluechtig_mb": .zahl(h.fluechtigMB)]))
            })),
            "mit_pools_mb": .zahl(sp.mitPoolsMB), "rest_ohne_pools_mb": .zahl(sp.restOhnePoolsMB),
            "pools_fluechtig": .objekt(["an": .bool(sp.poolsFluechtigAn), "mb": .zahl(sp.poolsFluechtigMB),
                                        "gesetzt": .ganz(sp.fluechtigGesetzt), "fest": .ganz(sp.fluechtigFest),
                                        "vom_kernel_geleert": .ganz(sp.fluechtigGeleert)]),
            "pools_geleert": .ganz(w.poolsGeleert), "pools_geleert_grund": w.poolsGeleertGrund.map { .text($0) } ?? .null,
            "decoder_pool_leeren": w.decoderPoolLeeren.map { .text($0) } ?? .null,
            "bereiche": bereiche])
        var k: [String: JSONWert] = ["aktiv": .bool(w.kompaktAktiv), "bilder": .ganz(w.kompaktBilder),
                                     "ms_mittel": .zahl(w.kompaktMsMittel), "ms_max": .zahl(w.kompaktMsMax), "fehler": .ganz(w.kompaktFehler)]
        if let f = w.kompaktFormat { k["format"] = .text(f) }
        if let g = w.kompaktGrund { k["grund"] = .text(g) }
        o["kompakt"] = .objekt(k)
        // Arbeitsgroesse des Prozessors ("1280x720 statt 1920x1080"), fehlt bei Quellgroesse (Befund Apple TV 10, Punkt 3)
        if let a = w.arbeitsgroesse { o["arbeitsgroesse"] = .text(a) }
        // Quelle, Hochskalierung der Zwischenbilder und Speicherrahmen (Auftrag Engine 33: 4K in Arbeitsgroesse)
        if let q = w.quelle { o["quelle"] = .text(q) }
        if let h = w.hochskalierung { o["hochskalierung"] = .text(h) }
        if let m = w.msJePaarMitSkalierung { o["ms_je_paar_mit_skalierung"] = .zahl(m) }
        o["speicherrahmen"] = .objekt(["ausgabe_bilder": .ganz(w.ausgabeGrenze), "vorlauf_ms": .zahl(w.vorlaufMs), "bild_mb": .zahl(w.bildMB)])
        // A/B-Vergleich der Sichtpruefung (Auftrag Engine 27, Punkt 3): Quellbilder ohne Zwischenbilder, nicht als Ruhe
        o["vergleich"] = .objekt(["aus": .bool(w.vergleichAus), "bilder": .ganz(w.vergleichBilder),
                                  "umschaltungen": .ganz(w.vergleichUmschaltungen)])
        // Kompakter Eingang (Befund 405b2b6): Decoder 420v, RGhA erst vor dem Prozessor
        var e: [String: JSONWert] = ["aktiv": .bool(w.eingangAktiv), "decoder_format": .text(w.decoderFormat),
                                     "bilder": .ganz(w.eingangBilder), "wiederverwendet": .ganz(w.eingangWiederverwendet),
                                     "ms_mittel": .zahl(w.eingangMsMittel), "ms_max": .zahl(w.eingangMsMax), "fehler": .ganz(w.eingangFehler)]
        if let g = w.eingangGrund { e["grund"] = .text(g) }
        o["eingang"] = .objekt(e)
        o["verlauf"] = .liste(w.verlauf.map { p in
            var e: [String: JSONWert] = ["t": .zahl(p.t), "paare": .ganz(p.paare), "interpoliert": .ganz(p.interpoliert),
                                         "uebersprungen": .ganz(p.uebersprungen), "prozessor_ms": .zahl(p.prozessorMsMittel),
                                         "prozessor_ms_max": .zahl(p.prozessorMsMax), "latenz_ms": .zahl(p.latenzMsMittel),
                                         "signatur_us": .zahl(p.signaturUsMittel), "wartend_paare": .ganz(p.wartendPaare),
                                         "wartend_ausgabe": .ganz(p.wartendAusgabe), "decodes": .ganz(p.decodesInArbeit),
                                         "sortierpuffer": .ganz(p.sortierpuffer), "speicher_mb": .zahl(p.speicherMB),
                                         "ruhe": .ganz(p.ruhe), "bildpuffer_mb": .zahl(p.bilderMB),
                                         "renderer_bilder": .ganz(p.rendererBilder)]
            if let v = p.vorsprungMsMin { e["vorsprung_ms_min"] = .zahl(v) }
            return .objekt(e)
        })
        if let sn { o["sicherheitsnetz"] = sn }
        return .objekt(o)
    }

    /// Kurzform fuer Lauf AL und kadenz-pruefen.py: die Zahlen, an denen Ruckeln haengt. Die Kadenz misst das HUD
    /// (diagnose_anzeige_setzen an), ohne HUD stehen nur Anzeige und Inhalt da (`messung: aus`).
    func kadenzStand(gemessenHz: Double?, hud: [String: JSONWert]?) -> JSONWert {
        var k: [String: JSONWert] = ["messung": .text(hud == nil ? "aus" : "hud")]
        if let hz = gemessenHz { k["anzeige_hz"] = .zahl((hz * 100).rounded() / 100) }
        if let i = engine.videoFormat?.frameRate { k["inhalt_bilder_s"] = .zahl((i * 1000).rounded() / 1000) }
        if let a = HUDMessung.sollRate(engine) { k["ausgabe_bilder_s"] = .zahl((a * 1000).rounded() / 1000) }
        if let z = BildrateAnpassen.geteilt.ziel { k["ziel_hz"] = .zahl((z * 1000).rounded() / 1000) }
        // Stimmt "Bildrate anpassen" mit der Rate ab, die die Engine jetzt ausgibt? (Befund des Owners: Glaettung waehrend
        // der Wiedergabe eingeschaltet, Anzeige blieb auf dem Modus fuer 23,976)
        if let soll = inhaltsrate(engine) {
            let ist = BildrateAnpassen.geteilt.inhalt
            k["anzeige_folgt_ausgabe"] = .bool(ist.map { abs($0 - soll) < 0.01 } ?? false)
            if let ist { k["anzeige_abgestimmt_auf_bilder_s"] = .zahl((ist * 1000).rounded() / 1000) }
        }
        for (von, nach) in [("renderer_verworfen_bilder_s", "verworfen_bilder_s"), ("renderer_verworfen", "verworfen"),
                            ("kadenz_streuung_ms", "streuung_ms"), ("kadenz_mittel_ms", "mittel_ms"),
                            ("kadenz_muster", "muster"), ("kadenz_folge", "folge"), ("kadenz_bilder_s", "gezeigt_bilder_s"),
                            ("kadenz_gleichmaessig", "gleichmaessig"), ("takte_je_bild", "takte_je_bild"),
                            ("zeilensprung", "zeilensprung"), ("zeilensprung_verfahren", "zeilensprung_verfahren"),
                            ("soll_streuung_ms", "soll_streuung_ms"), ("soll_muster", "soll_muster"), ("soll_versatz", "soll_versatz"),
                            ("soll_grenze_min_ms", "soll_grenze_min_ms"), ("soll_grenze_mittel_ms", "soll_grenze_mittel_ms"),
                            ("soll_abweichend_anteil", "soll_abweichend_anteil"), ("soll_abweichend", "soll_abweichend"),
                            ("soll_abtastung_passend_ms", "soll_abtastung_passend_ms"), ("soll_abtastung_abweichend_ms", "soll_abtastung_abweichend_ms")] {
            if let v = hud?[von] { k[nach] = v }
        }
        return .objekt(k)
    }

    /// Eigener Tonweg fuer Dolby Digital (Vergleichsweg Spike AC-3): was das naechste Oeffnen nimmt und woher
    nonisolated static func tonPCMStand(einstellung: Bool) -> JSONWert {
        let start = ProcessInfo.processInfo.arguments.contains("-ton-pcm")
        let umgebung = ProcessInfo.processInfo.environment["ENGINE_TONWEG"] == "pcm"
        let gespeichert = UserDefaults.standard.bool(forKey: "app.ton_pcm")
        let aktiv = AC3PCM.aktiv
        let quelle = !aktiv ? "aus" : gespeichert && einstellung ? "einstellung" : start ? "startargument"
            : umgebung ? "umgebung" : "einstellung"
        return ["aktiv": .bool(aktiv), "quelle": .text(quelle), "einstellung": .bool(einstellung),
                "startargument": .bool(start), "umgebung": .bool(umgebung), "gilt": .text("ab dem naechsten Oeffnen")]
    }

    func eigenerTonweg() -> String? {
        guard AC3PCM.aktiv else { return nil }
        return "Dolby Digital selbst dekodiert (eigener Tonweg, ab dem naechsten Oeffnen)"
    }

    // MARK: Wiedergabe

    /// So lange wartet `wiedergabe_starten` mit `titel_id` auf den Server, wenn er (noch) nicht erreichbar ist
    static let serverWarteS = 20.0

    /// Fuehrt `op` aus; ist der Server nicht erreichbar (502 `server_nicht_erreichbar`, etwa kurz nach dem Start der App),
    /// jede Sekunde erneut, hoechstens `serverWarteS` Sekunden. Danach 503 `server_nicht_verbunden` mit Hinweis
    /// (die Steuerung setzt `Retry-After`).
    func mitServerVerbindung<T>(_ op: () async throws -> T) async throws -> T {
        let ende = Date().addingTimeInterval(Self.serverWarteS)
        while true {
            do { return try await op() } catch let f as SteuerFehler where f.code == "server_nicht_erreichbar" {
                guard Date() < ende else {
                    throw SteuerFehler("server_nicht_verbunden",
                                       "Server noch nicht verbunden (nach \(Int(Self.serverWarteS)) s: \(f.meldung)). In einigen Sekunden erneut versuchen.",
                                       status: 503)
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func starte(_ a: Wiedergabeauftrag) async throws -> Wiedergabezustand {
        var kopf: [String: String] = [:]
        var netz: URLSession?
        let url: URL
        var playlist: String?
        var anzeige: (breite: Int, hoehe: Int)?
        var untertitelAngebot: [Angebot.Untertitel]?
        var hls: URL?
        var begleitton: [BegleittonSpur] = []
        var titel: (String, String?)?
        switch a.quelle {
        case .adresse(let s):
            url = try Self.url(s)
            sitzung.warteschlange = []
        case .playlist(let l):
            let urls = try l.map(Self.url)
            guard let erste = urls.first else { throw SteuerFehler("ungueltige_anfrage", "playlist ist leer.", status: 400) }
            url = erste
            sitzung.warteschlange = Array(urls.dropFirst())
        case .titel(let id, let datei):
            // Kurz nach dem Start der App ist der Server oft noch nicht verbunden (Befund: 502 nach 12 s, 200 nach 32 s)
            try await mitServerVerbindung { try await Altersfreigabe.pruefeAbspielen(id, server: self.server) }
            let z: ServerVerbindung.Abspielziel
            do {
                z = try await mitServerVerbindung {
                    try await self.server.abspielAdresse(titel: id, datei: datei, geraet: self.geraet(),
                                                                sprachen: [a.audioSprache ?? self.einstellung.audiosprache].filter { !$0.isEmpty },
                                                                glaettung: self.engine.glaettungGewuenscht)
                }
            } catch let f as SteuerFehler where f.code == "server_nicht_verbunden" {
                throw f
            } catch let f as SteuerFehler where f.code == "umwandlung_noetig" {
                // Wie ein Abspielversuch in der Oberflaeche: Detailseite mit der Karte, danach spielt sie von selbst
                oberflaeche.auftraege.spielenNachUmwandeln.insert(id)
                try? await oeffneTitel(id)
                throw f
            } catch {
                // Nicht verfuegbarer Titel (verfuegbar_grund): 409 titel_nicht_verfuegbar mit dem Grund
                throw Verfuegbarkeit.meldung(error, titel: id)
            }
            url = z.url
            kopf = z.kopf
            netz = z.sitzung
            playlist = z.playlist
            anzeige = z.anzeige
            untertitelAngebot = z.untertitel
            hls = z.hls
            begleitton = z.begleitton
            titel = (id, z.dateiID ?? datei)
            sitzung.warteschlange = []
            sitzung.fassungsWahl = z.wahl
            print("MEDIATHEK \(id) \(z.wahl)")
        }
        oberflaeche.einstellungen = false
        sitzung.oeffnen(url, engine: engine, autoplay: a.autoplay, kopf: kopf, netz: netz, position: a.position,
                        audioSpur: a.audioSpur.map { UInt64($0) }, audiosprache: a.audioSprache ?? einstellung.audiosprache,
                        playlist: playlist, datei: titel?.1, anzeige: anzeige, untertitelAngebot: untertitelAngebot, hls: hls,
                        begleitton: begleitton)
        sitzung.titelID = titel?.0
        sitzung.dateiID = titel?.1
        // Warten, bis die Quelle offen ist (Disc per Netz bis 30 s) und Startposition/Autoplay gewirkt haben.
        for _ in 0..<1300 where sitzung.startLaeuft { try await Task.sleep(for: .milliseconds(50)) }
        if case .failed(let m) = engine.state {
            // 404 datei_fehlt beim Stream: Abbild verschoben (die Engine wiederholt das nicht)
            if let id = titel?.0, m.contains("datei_fehlt") { throw Verfuegbarkeit.nichtVerfuegbar(titel: id, grund: "abbild_fehlt") }
            throw SteuerFehler("datei_nicht_lesbar", m)
        }
        return zustand()
    }

    static func url(_ s: String) throws -> URL {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let u = URL(string: t), let schema = u.scheme?.lowercased() {
            guard ["http", "https", "file"].contains(schema) else {
                throw SteuerFehler("ungueltige_anfrage", "Nur Dateien, http und https.", status: 400)
            }
            return u
        }
        guard t.hasPrefix("/") || t.hasPrefix("~") else {
            // Relativ: im Dokumente-Ordner der App (tvOS/iOS: per simctl oder Dateifreigabe abgelegt).
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return docs.appendingPathComponent(t)
        }
        return URL(fileURLWithPath: (t as NSString).expandingTildeInPath)
    }

    func steuere(_ b: Steuerbefehl) async throws -> Wiedergabezustand {
        if engine.state == .idle, b.befehl != .stopp {
            throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409)
        }
        switch b.befehl {
        case .pause: engine.pause()
        case .weiter: engine.play()
        case .stopp: sitzung.schliessen(engine: engine)
        case .springen:
            guard let p = b.position else { throw SteuerFehler("ungueltige_anfrage", "springen braucht position.", status: 400) }
            engine.seek(to: p)
        case .relativ:
            guard let s = b.sekunden else { throw SteuerFehler("ungueltige_anfrage", "relativ braucht sekunden.", status: 400) }
            engine.skip(by: s)
        case .kapitel:
            guard let n = b.kapitel, n >= 1, n <= engine.chapters.count else {
                throw SteuerFehler("ungueltige_anfrage", "Kapitel \(b.kapitel ?? 0) gibt es nicht (1 bis \(engine.chapters.count)).", status: 400)
            }
            engine.seek(to: engine.chapters[n - 1].start.seconds)
        case .audioSpur:
            guard let n = b.spur, let t = engine.tracks.first(where: { $0.number == UInt64(n) && $0.kind == "audio" }) else {
                throw SteuerFehler("ungueltige_anfrage", "Tonspur \(b.spur ?? -1) gibt es nicht; siehe spuren_auflisten.", status: 400)
            }
            guard t.isPlayable else { throw SteuerFehler("nicht_unterstuetzt", "Tonspur \(n) (\(t.codec)) ist nicht abspielbar.") }
            engine.selectAudioTrack(t.number)
        case .untertitel:
            if let n = b.spur {
                guard let t = engine.tracks.first(where: { $0.number == UInt64(n) && $0.kind == "subtitle" }) else {
                    throw SteuerFehler("ungueltige_anfrage", "Untertitelspur \(n) gibt es nicht.", status: 400)
                }
                guard t.isPlayable else { throw SteuerFehler("nicht_unterstuetzt", "Untertitel \(n) (\(t.codec)) wird nicht angezeigt.") }
                engine.selectSubtitleTrack(t.number)
            } else {
                engine.selectSubtitleTrack(nil)
            }
        case .lautstaerke:
            guard let w = b.wert else { throw SteuerFehler("ungueltige_anfrage", "lautstaerke braucht wert (0 bis 1).", status: 400) }
            engine.volume = Float(w)
        default:
            throw SteuerFehler("ungueltige_anfrage", "Befehl \(b.befehl.rawValue) unbekannt.", status: 400)
        }
        await warteAufRuhe()
        return zustand()
    }

    // MARK: Glaettung

    func glaettung() -> GlaettungsStand {
        let d = GlaettungsDienst.geteilt
        let e = engine.glaettungEntscheidung
        return GlaettungsStand(
            modus: d.wunsch.rawValue, aktiv: engine.glaettungAktiv.rawValue, problem: engine.glaettungProblem,
            verfuegbar: Glaettung.allCases.filter(BildratenWandler.verfuegbar).map(\.rawValue),
            gewaehlt: e?.modus.rawValue, automatisch: e?.automatisch, grund: e?.grund, ruht: engine.glaettungRuht,
            probeLaeuft: d.laeuft, probeGeraet: d.probe?.geraet, probeSystem: d.probe?.system,
            probe: d.probe.map { p in p.eintraege.map {
                .init(modus: $0.modus, klasse: $0.klasse, lauffaehig: $0.lauffaehig, ms: $0.msMittel, msLaufend: $0.msLaufend,
                      msLaufendVom: $0.msLaufendDatum?.formatted(.iso8601), msLaufendVerworfen: $0.msLaufendVerworfen,
                      msBloecke: $0.msBloecke, aufwaermAufrufe: $0.aufwaermAufrufe, msSkalierung: $0.msSkalierung,
                      echtzeit: $0.echtzeit24, zehnBit: $0.zehnBit, grund: $0.grund)
            } },
            strom: engine.glaettungStrom.map { s in
                .init(stromsparen: s.stromsparen, akkuProzent: s.akku.map { Int(($0 * 100).rounded()) }, amNetz: s.amNetz,
                      grund: engine.glaettungStromGrund, ruht: engine.glaettungStromRuht)
            },
            schonung: engine.glaettungSchonung.map { s in
                .init(anzeige: s.anzeige, thermik: s.thermik, gruende: s.gruende, ruht: engine.glaettungSchonungRuht)
            })
    }

    func setzeGlaettung(_ modus: String) async throws -> GlaettungsStand {
        guard let w = GlaettungsWunsch(rawValue: modus) else {
            throw SteuerFehler("ungueltige_anfrage", "modus: \(GlaettungsWunsch.allCases.map(\.rawValue).joined(separator: ", ")).", status: 400)
        }
        if let m = w.fest, !BildratenWandler.verfuegbar(m) {
            throw SteuerFehler("nicht_unterstuetzt", "Glaettung \(modus) gibt es auf diesem Geraet nicht (\(glaettung().verfuegbar.joined(separator: ", "))).")
        }
        GlaettungsDienst.geteilt.setzeWunsch(w)
        // Ein Wechsel setzt an der aktuellen Stelle neu auf; kurz warten, damit `aktiv` stimmt.
        await warteAufRuhe()
        return glaettung()
    }

    /// A/B-Vergleich (nur Testbetrieb, GlaettungVergleich.swift): wie Taste G, Dreifachtipp, Play/Pause 2 s halten
    func glaettungUmschalten() async throws -> GlaettungsVergleichStand {
        #if DEBUG || TESTBETRIEB
        guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts.", status: 409) }
        let t = GlaettungVergleichEingabe.umschalten(engine, oberflaeche, geste: "steuerung")
        guard let v = engine.glaettungVergleich else { throw SteuerFehler("nicht_moeglich", t, status: 409) }
        return GlaettungsVergleichStand(aus: v.aus, modus: v.modus, arbeitsgroesse: v.arbeitsgroesse, prozessorMs: v.prozessorMs,
                                        prozessorMsMittel: v.prozessorMsMittel, ausgabeBilderS: v.ausgabeBilderS,
                                        quelleBilderS: v.quelleBilderS, ruht: v.ruht, problem: v.problem,
                                        umschaltungen: v.umschaltungen, einblendung: t)
        #else
        throw SteuerFehler("nur_testbetrieb", "glaettung_umschalten gibt es nur im Testbetrieb (Debug, Release-Test).", status: 409)
        #endif
    }

    func setzeGeschwindigkeit(_ rate: Double) async throws -> Wiedergabezustand {
        engine.setPlaybackRate(Float(rate))
        return zustand()
    }

    func geschwindigkeit() -> Double { Double(engine.playbackRate) }

    // MARK: Geschwindigkeit und Schlummer

    /// Raten der Oberflaeche (Menue, Spurenliste); die Steuerung nimmt jede von 0,75 bis 2
    static let raten = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static func rateText(_ r: Float) -> String { "\(Double(r).formatted(.number.precision(.fractionLength(0...2))))x" }

    func topShelf() throws -> JSONWert { try TopShelfSchreiber.stand() }

    func schlummer() -> SchlummerStand { sitzung.schlummer.stand(engine: engine) }

    func bildImBild() -> BildImBildStand {
        guard let b = bib else { return BildImBildStand(unterstuetzt: false, moeglich: false, aktiv: false, automatisch: false) }
        return BildImBildStand(unterstuetzt: BildImBild.unterstuetzt, moeglich: b.moeglich, aktiv: b.aktiv,
                               automatisch: Self.plattform == "ios" && b.automatisch, fehler: b.fehler)
    }

    func setzeBildImBild(an: Bool?, automatisch: Bool?) async throws -> BildImBildStand {
        guard let b = bib, BildImBild.unterstuetzt else { throw SteuerFehler.nichtVerfuegbar("Bild-in-Bild") }
        if let automatisch { b.setzeAutomatisch(automatisch) }
        if let an, an != b.aktiv {
            if an { try b.starte() } else { b.beende() }
            // Start und Ende laufen animiert; bis zu 3 s auf den neuen Stand warten
            for _ in 0..<60 where b.aktiv != an && b.fehler == nil { try? await Task.sleep(for: .milliseconds(50)) }
            if let f = b.fehler, an { throw SteuerFehler("nicht_moeglich", "Bild-in-Bild startet nicht: \(f)", status: 409) }
        }
        return bildImBild()
    }

    func setzeSchlummer(minuten: Int?, bis: String?, aus: Bool) throws -> SchlummerStand {
        let s = sitzung.schlummer
        if aus {
            s.aus(engine: engine)
            return schlummer()
        }
        guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409) }
        switch (minuten, bis) {
        case (let m?, nil):
            guard (1...600).contains(m) else { throw SteuerFehler("ungueltige_anfrage", "minuten: 1 bis 600.", status: 400) }
            s.starte(minuten: m, engine: engine)
        case (nil, "kapitelende"?): try s.starteBisKapitelende(engine: engine)
        case (nil, "titelende"?): s.starteBisTitelende(engine: engine)
        default: throw SteuerFehler("ungueltige_anfrage", "Genau eins: minuten, bis (kapitelende, titelende) oder aus.", status: 400)
        }
        return schlummer()
    }

    // MARK: Untertitel-Darstellung

    static let untertitelBeschreibung = [
        "groesse": "Schriftgroesse der Untertitel als Faktor (0,5 bis 2; 1 = 4,5 % der Bildhoehe)",
        "farbe": "Schriftfarbe #RRGGBB oder weiss, gelb, gruen, cyan, magenta, rot, blau, schwarz",
        "hintergrund": "Hintergrund: keiner (Schatten), halb (Kasten 50 %), voll (Kasten deckend)",
        "position": "Textuntertitel unten oder oben",
        "bildgroesse": "Bilduntertitel (PGS, VobSub) skalieren, 0,5 bis 1,5",
    ]

    func untertitelDarstellung() -> UntertitelDarstellung {
        UntertitelDarstellung(system: SystemUntertitel.geteilt.werte, einstellung: einstellung.untertitelStil, wiedergabe: sitzung.untertitelStil)
    }

    func setzeUntertitelDarstellung(_ werte: [String: JSONWert], dauerhaft: Bool) throws -> UntertitelDarstellung {
        var w = dauerhaft ? einstellung.untertitelStil : sitzung.untertitelStil
        for (f, x) in werte.sorted(by: { $0.key < $1.key }) { try w.setze(f, x) }
        if dauerhaft { einstellung.untertitelStil = w } else {
            guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; fuer die Einstellung dauerhaft: true.", status: 409) }
            sitzung.untertitelStil = w
        }
        return untertitelDarstellung()
    }

    // MARK: Versatz

    func versatz() throws -> VersatzStand {
        guard engine.state != .idle else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409) }
        return VersatzStand(tonMs: VersatzLager.ms(engine.audioOffset), untertitelMs: VersatzLager.ms(engine.subtitleOffset),
                            fassung: sitzung.fassung, gespeichert: sitzung.versatz.gespeichert(sitzung.fassung), amServer: sitzung.versatzAmServer)
    }

    func setzeVersatz(tonMs: Int?, untertitelMs: Int?) async throws -> VersatzStand {
        guard engine.state != .idle else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409) }
        let tonNeu = tonMs.map { VersatzLager.sekunden($0) != engine.audioOffset } ?? false
        sitzung.setzeVersatz(tonMs: tonMs, untertitelMs: untertitelMs, engine: engine)
        // Ein neuer Tonversatz setzt an der Stelle neu auf; danach stimmt der Zustand
        if tonNeu { await warteAufRuhe() }
        return try versatz()
    }

    /// Spulen und Spurwechsel laufen in der Engine nacheinander; kurz warten, damit der Zustand stimmt.
    private func warteAufRuhe() async {
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(50))
            if !engine.isSeeking { return }
        }
    }

    func warteschlange() -> [String] { sitzung.warteschlange.map(\.absoluteString) }

    // MARK: Oberflaeche

    var bildschirm: String {
        // Karte eines Einrichtungshinweises liegt ueber allem (auch den Einstellungen)
        if oberflaeche.einrichtung.karte != nil { return "einrichtung" }
        if oberflaeche.profile.karteOffen, !oberflaeche.einstellungen, !sitzung.spielt { return "profilwahl" }
        if oberflaeche.wiederherstellung.karte != nil, !oberflaeche.einstellungen, !sitzung.spielt { return "wiederherstellen" }
        if oberflaeche.einstellungen {
            return oberflaeche.auftraegeOffen ? "auftraege" : oberflaeche.nichtAbspielbar.offen ? "nicht_abspielbar"
                : oberflaeche.serverSeite.offen ? "server_stand" : oberflaeche.serverWahl.offen ? "server_wahl" : "einstellungen"
        }
        if sitzung.spielt { return "wiedergabe" }
        switch oberflaeche.pfad.last {
        case .server?: return "server"
        case .mediathek?: return "mediathek"
        case .serie?: return "serie"
        case .titel?: return "titel"
        case nil: return "auswahl"
        }
    }

    func ansicht() -> Ansicht {
        // Lage der Ruckler (Befund 12): wie lange die Steuerung den Hauptthread fuer die Ansicht braucht
        let beginn = CACurrentMediaTime()
        defer { Fluessigkeit.geteilt.ereignis("steuerung", "ansicht \(String(format: "%.1f", (CACurrentMediaTime() - beginn) * 1000)) ms") }
        var e: [Ansicht.Element] = []
        var sichtbar: [String] = []
        var titel: String?
        var suche: String?
        var mehr: Bool?
        var hinweis: String?
        switch bildschirm {
        case "profilwahl":
            let p = oberflaeche.profile
            titel = String(localized: "Wer schaut?")
            for x in p.liste {
                var d: [String] = []
                if let f = x.fsk { d.append("bis \(MetadatenZeilen.fskText(f))") }
                if x.pinGesetzt { d.append("mit PIN") }
                if x.id == p.aktiv { d.append("aktiv") }
                e.append(.init(id: "profil:\(x.id)", art: "knopf", text: x.name, details: d.isEmpty ? nil : d.joined(separator: ", ")))
            }
        case "wiederherstellen":
            if let w = oberflaeche.wiederherstellung.karte {
                titel = w.name
                e.append(.init(id: "wiederherstellen", art: "karte", text: "Weiterschauen bei \(Zeit.text(w.position))?", aktiv: false,
                               details: "\(w.titelID) · \(w.name)"))
                e.append(.init(id: "wiederherstellen_fortsetzen", art: "knopf", text: "Fortsetzen"))
                e.append(.init(id: "wiederherstellen_mediathek", art: "knopf", text: "Mediathek"))
            }
        case "einrichtung":
            let r = oberflaeche.einrichtung
            if let h = r.karte.flatMap(Einrichtungshinweis.mit) {
                titel = h.titel
                if r.erledigt {
                    e.append(.init(id: "hinweis_erledigt", art: "text", text: String(localized: "Erledigt"), aktiv: false))
                } else {
                    e.append(.init(id: "hinweis:\(h.id)", art: "text", text: h.titel, aktiv: false, details: h.warum))
                    if let f = r.fehltText(h.id) { e.append(.init(id: "hinweis_gemessen", art: "text", text: f, aktiv: false)) }
                    for (i, t) in h.schritte.enumerated() { e.append(.init(id: "hinweis_schritt:\(i + 1)", art: "text", text: t, aktiv: false)) }
                    e.append(.init(id: "hinweis_bild", art: "bild", text: h.bild.kopf, aktiv: false,
                                   details: h.bild.zeilen.map { "\($0.0) \($0.1)" }.joined(separator: ", ")))
                    e.append(.init(id: "hinweis_einstellungen", art: "knopf", text: String(localized: "Einstellungen öffnen")))
                    e.append(.init(id: "hinweis_spaeter", art: "knopf", text: String(localized: "Später")))
                }
            }
        case "auftraege":
            let l = oberflaeche.auftraege
            titel = String(localized: "Aufträge")
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let m = l.meldung { e.append(.init(id: "auftraege_meldung", art: "text", text: m, aktiv: false)) }
            let u = oberflaeche.umwandler
            if u.uebersichtStand == .da, let x = u.uebersicht {
                e.append(.init(id: "umwandler_uebersicht", art: "text", text: String(localized: "Warteschlange"), aktiv: false))
                if let h = UmwandlerText.ohneWerkzeugHinweis(x.umwandler) {
                    e.append(.init(id: "umwandler_ohne_werkzeug", art: "text", text: h, aktiv: false))
                }
                for (i, z) in UmwandlerText.uebersichtZeilen(x).enumerated() {
                    e.append(.init(id: "umwandler_uebersicht:\(i + 1)", art: "text", text: z, aktiv: false))
                }
            }
            if let t = u.einreihenText { e.append(.init(id: "einreihen_ergebnis", art: "text", text: t, aktiv: false)) }
            if u.vorschauOffen {
                e.append(.init(id: "einreihen_vorschau", art: "text", text: String(localized: "Alle DVDs umwandeln"), aktiv: false))
                if let f = u.einreihenFehler { e.append(.init(id: "einreihen_meldung", art: "text", text: f, aktiv: false)) }
                if let v = u.vorschau {
                    for (i, z) in UmwandlerText.vorschauZeilen(v, u.uebersicht).enumerated() {
                        e.append(.init(id: "einreihen_zeile:\(i + 1)", art: "text", text: z, aktiv: false))
                    }
                    if v.neu > 0 {
                        e.append(.init(id: "einreihen_bestaetigen", art: "knopf", text: String(localized: "\(v.neu) DVD-Titel umwandeln lassen")))
                    }
                    for g in UmwandlerText.uebersprungenGruppen(v) {
                        e.append(.init(id: "einreihen_uebersprungen:\(g.code)", art: "text", text: g.text, aktiv: false,
                                       details: g.folgen > 0 ? "\(g.anzahl) (\(g.folgen) Folgen)" : "\(g.anzahl)"))
                    }
                }
                e.append(.init(id: "einreihen_abbrechen", art: "knopf", text: String(localized: "Abbrechen")))
            }
            if let n = l.umzuwandelnAnzahl, n > 0 {
                if server.darfPflegen != false {
                    e.append(.init(id: "dvds_einreihen", art: "knopf", text: String(localized: "Alle DVDs für dieses Gerät umwandeln …")))
                }
                e.append(.init(id: "umzuwandeln", art: "text", text: String(localized: "DVDs, die für dieses Gerät umgewandelt werden müssen (\(n))"),
                               aktiv: false))
                for t in l.umzuwandeln {
                    e.append(.init(id: "umzuwandeln:\(t.id)", art: "eintrag", text: AuftraegeAnsicht.name(t), details: t.jahr.map(String.init)))
                }
            }
            if u.einstellungenStand == .da, let x = u.einstellungen {
                e.append(.init(id: "umwandler_einstellungen", art: "text", text: String(localized: "Umwandler"), aktiv: false,
                               details: UmwandlerText.einstellungenKurz(x)))
                let f = UmwandlerText.fenster(x.umwandlungNachtfenster)
                e.append(.init(id: "umwandler_nachtfenster", art: "schalter", text: "Nur nachts umwandeln: \(f == nil ? "aus" : "an")"))
                if let f {
                    e.append(.init(id: "umwandler_fenster_von", art: "auswahl", text: "Beginn \(f.von)"))
                    e.append(.init(id: "umwandler_fenster_bis", art: "auswahl", text: "Ende \(f.bis)"))
                }
                e.append(.init(id: "umwandler_reihenfolge", art: "auswahl", text: "Reihenfolge \(x.umwandlungReihenfolge)"))
                e.append(.init(id: "umwandler_gleichzeitig", art: "auswahl", text: "Gleichzeitig \(x.umwandlungGleichzeitig.map(String.init) ?? "ohne Grenze")"))
                e.append(.init(id: "umwandler_je_tag", art: "auswahl", text: "Je Tag \(x.umwandlungenJeTag.map(String.init) ?? "ohne Grenze")"))
            }
            if l.stand == .da, l.liste.isEmpty { e.append(.init(id: "auftraege_leer", art: "text", text: "Keine Auftraege", aktiv: false)) }
            for a in l.liste {
                var d = [AuftragText.art(a.art), AuftragText.status(a.status)]
                if AuftragText.stand(a) != AuftragText.status(a.status) { d.append(AuftragText.stand(a)) }
                if let m = AuftragText.zusatz(a) { d.append(m) }
                if l.istEigen(a) { d.append("eigen") }
                e.append(.init(id: "auftrag:\(a.id)", art: "text", text: a.titelId.map { l.namen[$0] ?? $0 } ?? AuftragText.art(a.art), aktiv: false,
                               details: d.joined(separator: " · ")))
                for (i, z) in AuftragText.einzelheiten(a).enumerated() {
                    e.append(.init(id: "auftrag_einzelheit:\(a.id):\(i + 1)", art: "text", text: z, aktiv: false))
                }
                if server.darfPflegen != false, AuftragText.wiederholbar(a) {
                    e.append(.init(id: "auftrag_wiederholen:\(a.id)", art: "knopf", text: String(localized: "Wiederholen")))
                }
                if l.istEigen(a), server.darfPflegen != false, a.status == .wartet || a.status == .laeuft {
                    e.append(.init(id: "auftrag_abbrechen:\(a.id)", art: "knopf", text: "Auftrag abbrechen"))
                }
            }
        case "nicht_abspielbar":
            let l = oberflaeche.nichtAbspielbar
            titel = String(localized: "Nicht abspielbar")
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let m = l.meldung { e.append(.init(id: "nicht_abspielbar_meldung", art: "text", text: m, aktiv: false)) }
            if l.stand == .da, l.eintraege.isEmpty {
                e.append(.init(id: "nicht_abspielbar_leer", art: "text", text: "Alle Titel sind abspielbar", aktiv: false))
            }
            if !l.eintraege.isEmpty {
                e.append(.init(id: "nicht_abspielbar", art: "text", text: "Nicht abspielbar", aktiv: false,
                               details: l.anzahl.map(String.init) ?? "?"))
                for t in l.eintraege where oberflaeche.freigabe.sichtbar(t.id) {
                    e.append(.init(id: "nicht_abspielbar:\(t.id)", art: "eintrag", text: AuftraegeAnsicht.name(t),
                                   details: [t.jahr.map(String.init), Verfuegbarkeit.text(t.verfuegbarGrund)].compactMap { $0 }.joined(separator: " · ")))
                }
                if l.weiter != nil { e.append(.init(id: "nicht_abspielbar_mehr", art: "knopf", text: "Weitere laden")) }
            }
        case "server_stand":
            let l = oberflaeche.serverSeite
            titel = String(localized: "Server-Stand")
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let a = l.auskunft {
                e.append(.init(id: "server_version", art: "text", text: [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ").nilWennLeer ?? "-", aktiv: false))
                e.append(.init(id: "server_protokoll", art: "text", text: a.protokollVersion, aktiv: false))
                let (ampel, grund) = LastAmpel.bewerte(a.last)
                e.append(.init(id: "server_last", art: "text", text: ampel.rawValue, aktiv: false,
                               details: [ServerSeiteLager.lastText(a.last), grund].compactMap { $0 }.joined(separator: " — ")))
            }
            e.append(.init(id: "app_version", art: "text", text: Produkt.version, aktiv: false))
            for g in l.gruende {
                e.append(.init(id: "server_hinweis:\(g.rawValue)", art: "text",
                               text: ServerHinweis.text(g, umwandler: oberflaeche.umwandler.uebersicht?.umwandler), aktiv: false))
            }
            if let m = l.meldung { e.append(.init(id: "server_meldung", art: "text", text: m, aktiv: false)) }
            // Einrichtung offen, Selbstaktualisierung (ServerAktualisierung.swift)
            if l.auskunft?.einrichtung == .offen {
                e.append(.init(id: "einrichtung_offen", art: "text", text: "Server noch nicht eingerichtet (Web-Einrichtung)", aktiv: false,
                               details: ServerSeiteLager.einrichtungsAdresse(server)))
            }
            if let a = l.aktualisierung {
                e.append(.init(id: "aktualisierung_zustand", art: "text", text: ServerSeiteLager.aktualisierungZustandText(a), aktiv: false,
                               details: [a.zustand.rawValue, a.schritt, a.prozent.map { "\($0) %" }, a.grund?.rawValue].compactMap { $0 }.joined(separator: " ")))
                if server.darfVerwalten == true {
                    e.append(.init(id: "aktualisierung_pruefen", art: "knopf", text: "Jetzt nachsehen",
                                   aktiv: !l.aktualisierungArbeitet && a.zustand != .laeuft && a.kanal != nil))
                    if a.verfuegbar != nil, a.zustand != .laeuft {
                        e.append(.init(id: "aktualisierung_einspielen", art: "knopf",
                                       text: "Einspielen (nur mit Bestaetigung auf dem Bildschirm; ueber die Steuerung server_aktualisierung_einspielen)",
                                       aktiv: !l.aktualisierungArbeitet))
                        if l.aktualisierungStreamRueckfrage {
                            e.append(.init(id: "aktualisierung_trotz_stream", art: "knopf",
                                           text: "Trotz laufender Wiedergabe einspielen (nur mit Bestaetigung auf dem Bildschirm; ueber die Steuerung server_aktualisierung_einspielen mit trotz_stream)",
                                           aktiv: !l.aktualisierungArbeitet))
                        }
                    }
                }
            } else if let v = l.auskunft?.aktualisierungVerfuegbar {
                e.append(.init(id: "aktualisierung_zustand", art: "text", text: "Fassung \(v) verfuegbar", aktiv: false))
            }
            let u = oberflaeche.umwandler
            if server.darfVerwalten == false || u.einstellungenStand == .kein_zugriff {
                e.append(.init(id: "sicherung_kein_zugriff", art: "text", text: "Sicherung nur mit Recht verwalten", aktiv: false))
            } else if let x = u.einstellungen {
                e.append(.init(id: "sicherung_taeglich", art: "schalter", text: x.sicherungTaeglich.map { "an \($0)" } ?? "aus",
                               aktiv: server.darfVerwalten == true))
                if let z = x.sicherungTaeglich { e.append(.init(id: "sicherung_uhrzeit", art: "auswahl", text: z, aktiv: server.darfVerwalten == true)) }
                e.append(.init(id: "sicherung_letzte", art: "text", text: ServerSeiteLager.letzteSicherung(x.sicherungLetzte) ?? "keine", aktiv: false))
                if let n = ServerSeiteLager.naechsteSicherung(x.naechsteSicherung) {
                    e.append(.init(id: "sicherung_naechste", art: "text", text: n, aktiv: false, details: x.naechsteSicherung))
                }
                if let w = x.sicherungWiederhergestellt, let t = ServerSeiteLager.wiederhergestellt(w) {
                    e.append(.init(id: "sicherung_wiederhergestellt", art: "text", text: t, aktiv: false,
                                   details: ServerSeiteLager.wiederhergestelltDetail(w)))
                }
                if let m = l.sicherungMeldung { e.append(.init(id: "sicherung_meldung", art: "text", text: m, aktiv: false)) }
            }
            // TMDB (Server-Sitzung 59): nur, wenn der Server die Einstellung nennt. Den Schluessel gibt nur der Bildschirm ein.
            if let t = u.tmdb {
                e.append(.init(id: "tmdb_stand", art: "text", text: t.gesetzt ? "gesetzt" : "leer", aktiv: false,
                               details: t.herkunft.map { "herkunft \($0)" }))
                if server.darfVerwalten == true {
                    e.append(.init(id: "tmdb_speichern", art: "knopf", text: "Schlüssel speichern (nur auf dem Bildschirm)", aktiv: false))
                    if t.gesetzt { e.append(.init(id: "tmdb_entfernen", art: "knopf", text: "Schlüssel entfernen", aktiv: !u.speichert)) }
                }
                if let m = u.tmdbFehler { e.append(.init(id: "tmdb_meldung", art: "text", text: m, aktiv: false)) }
            }
            for q in l.quellen {
                let v = l.verwaist(q.id)
                e.append(.init(id: "quelle:\(q.id)", art: "text", text: q.name, aktiv: false,
                               details: ServerSeiteLager.quelleText(q) + (v.map { $0.isEmpty ? "" : " · " + String(localized: "\($0.count) verwaiste Sidecars") } ?? "")))
                if let n = ServerSeiteLager.nichtLesbar(l, q) {
                    e.append(.init(id: "nicht_lesbar:\(q.id)", art: "text", text: ServerSeiteLager.nichtLesbarText(n), aktiv: false,
                                   details: "nicht_lesbar \(n)"))
                }
                if let a = l.aufraeumen[q.id] {
                    e.append(.init(id: "aufraeumen_text:\(q.id)", art: "text", text: ServerSeiteLager.aufraeumenText(a), aktiv: false))
                }
                let ls = l.links(q.id)
                if !ls.isEmpty {
                    let offen = l.linksOffen.contains(q.id)
                    e.append(.init(id: "links:\(q.id)", art: "text", text: ServerSeiteLager.linksText(ls).text, aktiv: false))
                    e.append(.init(id: "quelle_links:\(q.id)", art: "knopf", text: offen ? "Links ausblenden" : "Links anzeigen"))
                    if offen {
                        for (n, k) in ls.enumerated() {
                            let z = ServerSeiteLager.linkText(k)
                            e.append(.init(id: "link:\(q.id):\(n + 1)", art: "text", text: z.pfad, aktiv: false, details: z.text))
                        }
                    }
                }
                if let v, !v.isEmpty, server.darfPflegen != false {
                    e.append(.init(id: "aufraeumen_vorschau:\(q.id)", art: "knopf", text: "Aufraeumen: Vorschau"))
                    if let a = l.aufraeumen[q.id], a.probe, !a.verschoben.isEmpty {
                        e.append(.init(id: "aufraeumen:\(q.id)", art: "knopf", text: "Aufraeumen (nur mit Bestaetigung auf dem Bildschirm)"))
                    }
                }
                if server.darfPflegen != false {
                    let a = l.scan[q.id]
                    e.append(.init(id: "quelle_pruefsummen:\(q.id)", art: "schalter", text: "Mit Pruefsummen",
                                   aktiv: !(a.map(ServerSeiteLager.scanOffen) ?? false), details: l.mitPruefsummen[q.id] == true ? "an" : "aus"))
                    e.append(.init(id: "quelle_scannen:\(q.id)", art: "knopf", text: "Jetzt einlesen (nur auf dem Bildschirm; ueber die Steuerung Vorschau)",
                                   aktiv: !(a.map(ServerSeiteLager.scanOffen) ?? false) && q.erreichbar))
                    if let a {
                        e.append(.init(id: "scan_stand:\(q.id)", art: "text", text: ServerSeiteLager.scanText(a), aktiv: false,
                                       details: "\(a.id) \(a.status.rawValue)" + (a.fortschritt.map { String(format: " %.0f %%", $0 * 100) } ?? "")))
                        if ServerSeiteLager.scanOffen(a) {
                            e.append(.init(id: "quelle_scan_abbrechen:\(q.id)", art: "knopf", text: "Einlesen abbrechen", aktiv: l.abbrechen[q.id] != true))
                        }
                    }
                    if let m = l.scanMeldung[q.id] { e.append(.init(id: "scan_meldung:\(q.id)", art: "text", text: m, aktiv: false)) }
                }
                if server.darfVerwalten != false {
                    let i = l.inhalt[q.id]
                    e.append(.init(id: "quelle_inhalt:\(q.id)", art: "knopf", text: i == nil ? "Dateien anzeigen" : "Dateien ausblenden"))
                    if let i {
                        e.append(.init(id: "quelle_filter:\(q.id)", art: "auswahl", text: i.filter.text, aktiv: !i.laedt, details: i.filter.rawValue))
                        if let m = i.meldung { e.append(.init(id: "inhalt_meldung:\(q.id)", art: "text", text: m, aktiv: false)) }
                        if i.geladen, i.eintraege.isEmpty { e.append(.init(id: "inhalt_leer:\(q.id)", art: "text", text: "Keine Dateien", aktiv: false)) }
                        for (n, x) in i.eintraege.enumerated() {
                            e.append(.init(id: "datei:\(q.id):\(n + 1)", art: "text", text: x.pfad, aktiv: false, details: ServerSeiteLager.inhaltText(x).text))
                        }
                        if i.weiter != nil { e.append(.init(id: "quelle_mehr:\(q.id)", art: "knopf", text: "Mehr", aktiv: !i.laedt)) }
                    }
                    // Befunde (nur lesen): wie die Ansicht, nur wenn der Server sie kann (Faehigkeiten)
                    let b = l.befunde[q.id]
                    if l.faehigkeiten.kann(.befunde) {
                        e.append(.init(id: "quelle_befunde:\(q.id)", art: "knopf", text: b == nil ? "Befunde anzeigen" : "Befunde ausblenden",
                                       aktiv: b?.laedt != true))
                    }
                    if let b {
                        if let m = b.meldung { e.append(.init(id: "befunde_meldung:\(q.id)", art: "text", text: m, aktiv: false)) }
                        if let d = b.daten {
                            e.append(.init(id: "befunde_zaehler:\(q.id)", art: "text", text: ServerSeiteLager.befundeText(d), aktiv: false,
                                           details: ServerSeiteLager.vorschlaegeText(d)))
                            for (n, x) in d.befunde.enumerated() {
                                e.append(.init(id: "befund:\(q.id):\(n + 1)", art: "text", text: x.pfad, aktiv: false,
                                               details: ServerSeiteLager.befundText(x) + " · " + ServerSeiteLager.vorschlagText(x)))
                            }
                        }
                    }
                }
            }
            if l.quellenStand == .da, server.darfVerwalten != false, l.faehigkeiten.kann(.quellenLaufzeit) {
                e.append(.init(id: "quelle_neu_ordner", art: "textfeld", text: l.neuerOrdner, aktiv: false,
                               details: "Ordner des Servers; nur auf dem Bildschirm"))
                e.append(.init(id: "quelle_anlegen", art: "knopf", text: "Als Quelle aufnehmen (nur auf dem Bildschirm)",
                               aktiv: !l.anlegenLaeuft && !l.neuerOrdner.isEmpty))
                if let m = l.anlegenMeldung { e.append(.init(id: "quelle_anlegen_meldung", art: "text", text: m, aktiv: false)) }
            }
        case "server_wahl":
            let l = oberflaeche.serverWahl
            titel = String(localized: "Server")
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            for g in server.gekoppelte {
                let aktiv = g.schluessel == server.schluessel
                let a = l.ampel(g, server: server, waechter: oberflaeche.verbindung)
                e.append(.init(id: "server_wahl:" + g.schluessel, art: "text", text: g.name, aktiv: false,
                               details: ([g.adresse, a.rawValue, ServerWahlLager.text(a)] + (aktiv ? ["aktiv"] : [])).joined(separator: " · ")))
                if !aktiv {
                    e.append(.init(id: "server_umschalten:" + g.schluessel, art: "knopf", text: String(localized: "Wechseln zu \(g.name)")))
                }
                e.append(.init(id: "server_entfernen:" + g.schluessel, art: "knopf",
                               text: "\(g.name) entfernen (nur mit Bestaetigung auf dem Bildschirm; Vorschau: server_entfernen)"))
            }
            e.append(.init(id: "server_hinzufuegen", art: "knopf", text: String(localized: "Weiteren Server koppeln …")))
            if let m = l.meldung { e.append(.init(id: "server_wahl_meldung", art: "text", text: m, aktiv: false)) }
            if let k = l.entfernenFrage {
                e.append(.init(id: "server_entfernen_bestaetigen", art: "knopf", text: "Entfernen (Dialog auf dem Bildschirm)", aktiv: false,
                               details: k))
            }
        case "einstellungen":
            e.append(.init(id: "schliessen", art: "knopf", text: "Fertig"))
            if server.gekoppelt {
                e.append(.init(id: "server_stand_oeffnen", art: "knopf", text: String(localized: "Server-Stand …")))
                e.append(.init(id: "auftraege", art: "knopf", text: String(localized: "Aufträge …")))
                let n = oberflaeche.nichtAbspielbar.anzahl
                e.append(.init(id: "nicht_abspielbar_oeffnen", art: "knopf", text: String(localized: "Nicht abspielbar …"), details: n.map(String.init)))
            }
            e.append(.init(id: "ueber_app_version", art: "text", text: "\(Produkt.name) \(Produkt.version)", aktiv: false))
            if let s = server.eingetragen {
                e.append(.init(id: "ueber_server_version", art: "text", text: s.name, aktiv: false,
                               details: ServerSeiteLager.ueberText(oberflaeche.serverSeite.auskunft)))
            }
            if server.istDemo {
                e.append(.init(id: "demo_beenden", art: "knopf", text: String(localized: "Demo beenden")))
            }
            if server.eingetragen != nil {
                e.append(.init(id: "server_wahl_oeffnen", art: "knopf", text: String(localized: "Server wählen …"),
                               details: "\(server.gekoppelte.count) gekoppelt"))
            }
            if oberflaeche.profile.mehrere, let a = oberflaeche.profile.aktivesProfil {
                e.append(.init(id: "profil_aktiv", art: "text", text: a.name, aktiv: false,
                               details: a.fsk.map { "Altersfreigabe des Profils: bis \(MetadatenZeilen.fskText($0))" }))
                e.append(.init(id: "profil_wechseln", art: "knopf", text: String(localized: "Profil wechseln …")))
            }
            for h in Einrichtungshinweis.alle {
                let z = oberflaeche.einrichtung.zustand(h.id)
                guard z == .offen || (z == .erledigt && h.id == "inhalt_anpassen") else { continue }
                e.append(.init(id: "einrichtung:\(h.id)", art: "text", text: h.kurz, aktiv: false,
                               details: z == .offen ? h.kurzOffen : h.kurzErledigt))
                if z == .offen {
                    e.append(.init(id: "einrichtung_zeigen:\(h.id)", art: "knopf", text: String(localized: "Anleitung zeigen")))
                    e.append(.init(id: "einrichtung_aus:\(h.id)", art: "schalter",
                                   text: "Nicht mehr fragen: \(oberflaeche.einrichtung.aus.contains(h.id) ? "an" : "aus")"))
                }
            }
            e.append(.init(id: "app.autoplay", art: "schalter", text: "Sofort abspielen: \(einstellung.autoplay ? "an" : "aus")"))
            e.append(.init(id: "app.naechste_folge", art: "schalter", text: "Naechste Folge automatisch: \(einstellung.naechsteFolge ? "an" : "aus")"))
            e.append(.init(id: "app.altersfreigabe", art: "text", text: "Hoechste Freigabe", aktiv: false, details: oberflaeche.freigabe.anzeige))
            e.append(.init(id: "altersfreigabe_aendern", art: "knopf", text: "Altersfreigabe aendern (PIN; per Steuerung altersfreigabe_setzen)", aktiv: false))
        case "wiedergabe":
            // Kopf der Bedienleiste: Titel vom Server (Folgentitel), sonst der Datei
            titel = sitzung.kopf?.titel ?? engine.title
            if let u = sitzung.kopf?.unterzeile { e.append(.init(id: "kopf_unterzeile", art: "text", text: u, aktiv: false)) }
            // Rueckfrage eines Deep Links auf einen anderen Server (liegt ueber der Wiedergabe)
            if let r = oberflaeche.linkRueckfrage {
                e.append(.init(id: "link_rueckfrage", art: "karte", text: "Zu \(r.server) wechseln? Die Wiedergabe endet.", aktiv: false,
                               details: "\(r.serverID) · \(r.link)"))
                e.append(.init(id: "link_wechseln", art: "knopf", text: "Wechseln"))
                e.append(.init(id: "link_abbrechen", art: "knopf", text: "Abbrechen"))
            }
            if oberflaeche.bedienungSichtbar || engine.state != .playing { sichtbar.append("bedienung") }
            if oberflaeche.spurenSichtbar { sichtbar.append("spuren") }
            if oberflaeche.kapitelSichtbar { sichtbar.append("kapitel") }
            // Bedienleiste: sichtbar ja/nein; details, wann sie ohne Eingabe ausblendet (oder warum sie stehen bleibt)
            let leiste = oberflaeche.bedienungSichtbar || engine.state != .playing
            let rest = oberflaeche.bedienungAusAb.map { max(0, $0.timeIntervalSinceNow) }
            e.append(.init(id: "bedienleiste_sichtbar", art: "text", text: leiste ? "ja" : "nein", aktiv: false,
                           details: !leiste ? "eingeben (Fernbedienung, Tippen, einblenden: bedienung) zeigt sie"
                                : rest.map { String(format: "blendet aus in %.1f s", $0) }
                                ?? (engine.state != .playing ? "bleibt: nicht am Spielen" : "bleibt: Liste offen")))
            e += [.init(id: "zurueck", art: "knopf", text: "Zurueck"), .init(id: "spuren", art: "knopf", text: "Spuren"),
                  .init(id: "spulen-60", art: "knopf", text: "-60 s"), .init(id: "spulen-\(einstellung.spulschritt)", art: "knopf", text: "-\(einstellung.spulschritt) s"),
                  .init(id: "abspielen_pause", art: "knopf", text: engine.state == .playing ? "Pause" : "Abspielen"),
                  .init(id: "spulen+\(einstellung.spulschritt)", art: "knopf", text: "+\(einstellung.spulschritt) s"),
                  .init(id: "spulen+60", art: "knopf", text: "+60 s")]
            if !engine.chapters.isEmpty { e.append(.init(id: "kapitelmenue", art: "knopf", text: "Kapitel")) }
            // Server weg: die Engine verbindet neu (bis 60 s), danach Fehler mit "Erneut versuchen"
            let netz = NetzWiederverbindung.geteilt.aktuell
            // Datei in Bewegung: die Engine wartet die Zeit des Servers ab (Hinweis "Datei wird verschoben")
            let bewegung = oberflaeche.bewegung
            if bewegung.wartet(datei: sitzung.dateiID) {
                e.append(.init(id: "datei_in_bewegung", art: "text", text: BewegungsAnzeige.text(rest: bewegung.rest()), aktiv: false,
                               details: "\(bewegung.stand.datei ?? "-"), Antworten \(bewegung.stand.antworten)"))
            } else if engine.isBuffering {
                e.append(.init(id: "puffert", art: "text", text: netz.verbindet ? "verbindet neu" : "puffert", aktiv: false,
                               details: netz.verbindet ? "Versuch \(netz.versuche), \(netz.letzterFehler ?? "-")" : nil))
            }
            if case .failed(let m) = engine.state {
                e.append(.init(id: "fehler", art: "text", text: m, aktiv: false, details: WiedergabeErneut.text(m)))
                if sitzung.titelID != nil, Verfuegbarkeit.wiedergabeFehler(m) == nil {
                    e.append(.init(id: "erneut_versuchen", art: "knopf", text: "Erneut versuchen"))
                }
            }
            #if os(tvOS)
            if oberflaeche.einrichtung.zustand("inhalt_anpassen") == .offen {
                e.append(.init(id: "anzeige_anpassung", art: "text", text: "Bildrate und HDR: Apple TV passt nicht an", aktiv: false))
                e.append(.init(id: "warum_60hz", art: "knopf", text: "Warum 60 Hz?"))
            }
            #endif
            #if os(tvOS)
            if engine.state == .ended, let t = sitzung.titelID {
                e.append(.init(id: "hintergrund", art: "bild", text: "Hintergrundbild am Ende", aktiv: false, details: oberflaeche.hintergrund.standText(t)))
            }
            #endif
            let ts = Touchspulen.geteilt
            if let d = ts.doppeltipp {
                e.append(.init(id: "doppeltipp", art: "text", text: "\(d.richtung > 0 ? "+" : "-")\(d.sekunden) s", aktiv: false,
                               details: "Sprung per \(d.geste)"))
            }
            #if os(tvOS)
            if let v = ts.vorschau {
                e.append(.init(id: "spul_vorschau", art: "text", text: Zeit.text(v), aktiv: false,
                               details: "\(ts.richtung > 0 ? "vor" : "zurueck"), \(Int(ts.tempo)) s je s"))
            }
            e.append(.init(id: "touchflaeche", art: "text", text: ts.aktiv ? "spult" : "aus", aktiv: false,
                           details: ts.letzte.map { "zuletzt \($0)" }))
            #else
            // iOS: Doppeltipp und Wischen, macOS/iPad: Pfeiltasten (letzte Geste)
            if let v = ts.vorschau {
                e.append(.init(id: "spul_vorschau", art: "text", text: Zeit.text(v), aktiv: false, details: ts.richtung > 0 ? "vor" : "zurueck"))
            }
            e.append(.init(id: "touchflaeche", art: "text", text: "gesten", aktiv: false, details: ts.letzte.map { "zuletzt \($0)" }))
            #endif
            if let k = oberflaeche.naechsteFolge.karte {
                e.append(.init(id: "naechste_folge", art: "karte", text: NaechsteFolge.name(k), aktiv: false,
                               details: "startet in \(oberflaeche.naechsteFolge.rest() ?? 0) s"))
                e.append(.init(id: "naechste_folge_jetzt", art: "knopf", text: "Jetzt abspielen"))
                e.append(.init(id: "naechste_folge_abbrechen", art: "knopf", text: "Abbrechen"))
            }
            if oberflaeche.merkliste.verfuegbar, let t = sitzung.titelID {
                let an = oberflaeche.merkliste.enthaelt(t)
                e.append(.init(id: "merken", art: "schalter", text: an ? "Auf der Merkliste" : "Merken", details: an ? "gemerkt" : "nicht gemerkt"))
            }
            e.append(.init(id: "geschwindigkeit", art: "knopf", text: "Geschwindigkeit \(Self.rateText(engine.playbackRate))"))
            e.append(.init(id: "schlummer", art: "knopf", text: sitzung.schlummer.rest(engine: engine).map { "Schlummer noch \(Zeit.text($0))" } ?? "Schlummer aus",
                           details: sitzung.schlummer.art?.rawValue))
            if let b = bib, BildImBild.unterstuetzt {
                e.append(.init(id: "bild_im_bild", art: "knopf", text: b.aktiv ? "Bild-in-Bild beenden" : "Bild-in-Bild",
                               details: b.aktiv ? "aktiv" : (b.moeglich ? "moeglich" : "nicht moeglich")))
            }
            if oberflaeche.kapitelSichtbar && !oberflaeche.spurenSichtbar {
                for (i, c) in engine.chapters.enumerated() {
                    e.append(.init(id: "kapitel:\(i + 1)", art: "eintrag", text: "\(c.title ?? "Kapitel") · \(Int(c.start.seconds))s"))
                }
            }
            // Anzeige des Versatzes in der Bedienung (nur wenn einer gesetzt ist), wie in der Oberflaeche
            let ton = VersatzLager.ms(engine.audioOffset), ut = VersatzLager.ms(engine.subtitleOffset)
            if ton != 0 || ut != 0 {
                e.append(.init(id: "versatz", art: "text", text: VersatzStand.anzeige(ton: ton, untertitel: ut), aktiv: false))
            }
            if oberflaeche.spurenSichtbar {
                for t in engine.tracks {
                    let waehlbar = ["audio", "subtitle"].contains(t.kind) && t.isPlayable
                    let gewaehlt = t.number == engine.selectedAudioTrack || t.number == engine.selectedSubtitleTrack
                    e.append(.init(id: "spur:\(t.number)", art: "eintrag", text: "\(t.codec) · \(t.language)\(gewaehlt ? " ✓" : "")", aktiv: waehlbar))
                }
                for (i, c) in engine.chapters.enumerated() {
                    e.append(.init(id: "kapitel:\(i + 1)", art: "eintrag", text: "\(c.title ?? "Kapitel") · \(Int(c.start.seconds))s"))
                }
                for (art, wert) in [("ton", ton), ("untertitel", ut)] {
                    e.append(.init(id: "versatz:\(art)", art: "text", text: "\(art == "ton" ? "Ton" : "Untertitel") \(VersatzStand.ms(wert))", aktiv: false))
                    for schritt in VersatzRegler.schritte {
                        e.append(.init(id: "versatz:\(art)\(schritt > 0 ? "+" : "")\(schritt)", art: "knopf", text: "\(schritt > 0 ? "+" : "")\(schritt) ms",
                                       aktiv: abs(wert + schritt) <= 5000))
                    }
                }
                e.append(.init(id: "versatz:null", art: "knopf", text: "Versatz zuruecksetzen", aktiv: ton != 0 || ut != 0))
                for r in Self.raten {
                    e.append(.init(id: "geschwindigkeit:\(r)", art: "eintrag", text: Self.rateText(Float(r)) + (Float(r) == engine.playbackRate ? " ✓" : "")))
                }
                for m in Schlummer.minutenAuswahl { e.append(.init(id: "schlummer:\(m)", art: "eintrag", text: "Schlummer \(m) min")) }
                e += [.init(id: "schlummer:kapitelende", art: "eintrag", text: "Schlummer bis Kapitelende", aktiv: !engine.chapters.isEmpty),
                      .init(id: "schlummer:titelende", art: "eintrag", text: "Schlummer bis Titelende"),
                      .init(id: "schlummer:aus", art: "eintrag", text: "Schlummer aus", aktiv: sitzung.schlummer.aktiv)]
                let st = untertitelDarstellung().wirksam
                e += [.init(id: "untertitel:groesse-", art: "knopf", text: "Untertitel kleiner", aktiv: (st.groesse ?? 1) > 0.5,
                            details: "\(Int(((st.groesse ?? 1) * 100).rounded())) %"),
                      .init(id: "untertitel:groesse+", art: "knopf", text: "Untertitel groesser", aktiv: (st.groesse ?? 1) < 2),
                      .init(id: "untertitel:position", art: "knopf", text: "Position: \(st.position ?? "unten")"),
                      .init(id: "untertitel:hintergrund", art: "knopf", text: "Hintergrund: \(st.hintergrund ?? "keiner")")]
                if sitzung.untertitelStil != UntertitelStilWerte() {
                    e.append(.init(id: "untertitel:standard", art: "knopf", text: "Wie in den Einstellungen"))
                }
            }
        case "server":
            titel = "Server"
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let s = server.eingetragen, !server.gekoppelt {
                e.append(.init(id: "eingetragen", art: "text", text: s.name, aktiv: false, details: s.adresse))
                if server.offeneKopplung == nil {
                    e.append(.init(id: "kopplung_anfragen", art: "knopf", text: "Kopplung anfragen"))
                } else {
                    e.append(.init(id: "code", art: "textfeld", text: "", aktiv: false, details: "Code mit server_koppeln senden"))
                    e.append(.init(id: "neuer_code", art: "knopf", text: String(localized: "Neuen Code anfordern")))
                    if let url = KoppelHilfe.serverSeite(s.adresse) {
                        e.append(.init(id: "server_seite_oeffnen", art: "link", text: String(localized: "Server-Seite öffnen"), aktiv: false,
                                       details: url.absoluteString))
                    }
                    e.append(.init(id: "befehl_kopplung", art: "text", text: KoppelHilfe.befehl, aktiv: false))
                    hinweis = "Code mit server_koppeln senden. Der Server zeigt ihn beim Geraet \"\(ServerFindenAnsicht.geraet.name)\" "
                        + "(Web #/kopplung, \(KoppelHilfe.befehl), MCP kopplungen_wartend)."
                }
            }
            for (i, g) in server.gefunden.enumerated() {
                e.append(.init(id: "gefunden:\(i)", art: "eintrag", text: g.name,
                               details: [g.adresse, ServerFindenAnsicht.bekannt(g, server)].compactMap { $0 }.joined(separator: " · ")))
            }
            if !server.gekoppelte.isEmpty {
                e.append(.init(id: "server_wahl_oeffnen", art: "knopf", text: String(localized: "Server wählen …"),
                               details: "\(server.gekoppelte.count) gekoppelt"))
            }
            if !server.gekoppelt {
                e.append(.init(id: "demo", art: "knopf", text: String(localized: "Demo ansehen"), details: "eingebauter Demo-Katalog ohne Server"))
            }
            if server.gefunden.isEmpty { hinweis = hinweis ?? "Suche im Netz …; Adresse mit server_verbinden eintragen." }
        case "mediathek":
            let l = oberflaeche.titelListe
            titel = server.eingetragen?.name ?? "Mediathek"
            suche = l.suche
            mehr = l.weiter != nil
            hinweis = l.laedt ? "laedt" : l.meldung ?? l.zaehlung
            let p = oberflaeche.poster
            if p.geholt + p.vonPlatte + p.bestaetigt + p.ohneBild + p.fehler > 0 {
                hinweis = (hinweis.map { $0 + " · " } ?? "") + "Poster \(p.geholt) geladen, \(p.vonPlatte) von der Platte, "
                    + "\(p.bestaetigt) bestaetigt, \(p.ohneBild) ohne Bild, \(p.fehler) Fehler, \(p.verdraengt) verdraengt, \(p.erneuertAnzahl) erneuert, "
                    + "\(p.belegt >> 10) KiB belegt, \(PosterLager.breite) px"
            }
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let m = l.messung ?? l.messungPlatte {
                let d = [l.messung == nil ? nil : l.messungPlatte?.text, l.folgenAnfragen > 0 ? "Folgen nachgeladen: \(l.folgenAnfragen) Anfragen" : nil]
                e.append(.init(id: "katalog", art: "text", text: m.text, details: d.compactMap { $0 }.joined(separator: " · ").nilWennLeer))
            }
            e.append(.init(id: "suche", art: "textfeld", text: l.suche))
            // Bereiche (Engine 51): Reiter auf tvOS, Pillen auf dem iPhone, Seitenleiste auf iPad/Mac
            let b = oberflaeche.bereich
            e.append(.init(id: "bereich", art: "auswahl", text: b.rawValue,
                           details: Oberflaeche.Bereich.allCases.map(\.rawValue).joined(separator: ", ")))
            for x in Oberflaeche.Bereich.allCases {
                e.append(.init(id: "bereich:\(x.rawValue)", art: "knopf", text: x.name + (x == b ? " ✓" : "")))
            }
            if b == .start && l.suche.isEmpty {
                if let k = oberflaeche.startKopf, let t = oberflaeche.titelStaende[k]?.titel ?? nil {
                    e.append(.init(id: "kopf_titel", art: "text", text: TitelAnsicht.kopf(t).titel, aktiv: false,
                                   details: t.bilder?.logo != nil ? "logo" : "text"))
                    e.append(.init(id: "start_abspielen", art: "knopf", text: "Abspielen", details: k))
                    e.append(.init(id: "start_details", art: "knopf", text: "Details", details: k))
                }
                for n in oberflaeche.neu.sichtbar.prefix(40) {
                    e.append(.init(id: n.id, art: "eintrag", text: n.kurz.titel, details: n.kurz.jahr.map(String.init)))
                }
            } else {
                let formate = oberflaeche.bekannteFormate()
                if !formate.isEmpty && b != .serien {
                    e.append(.init(id: "format:alle", art: "eintrag", text: "Alle" + (l.formatFilter == nil ? " ✓" : "")))
                    for f in formate.sorted().reversed() {
                        e.append(.init(id: "format:\(f.kennung)", art: "eintrag", text: f.name + (l.formatFilter == f ? " ✓" : "")))
                    }
                }
            }
            // Kacheln, deren Bild kein Plakat ist und darum ganz gezeigt wird (Herkunft kandidat, vorschaubild), mit
            // der gezeigten Flaeche; nur die gerade sichtbaren
            let eingepasst = oberflaeche.poster.einpassungen("kachel")
            if !eingepasst.isEmpty {
                e.append(.init(id: "poster_eingepasst", art: "text", text: "\(eingepasst.count) Poster eingepasst", aktiv: false,
                               details: eingepasst.prefix(40).joined(separator: "; ")))
            }
            if l.zeigtWeiterschauen {
                for w in oberflaeche.weiterschauen.sichtbar {
                    e.append(.init(id: "weiterschauen:\(w.titelID)", art: "eintrag", text: w.name, details: w.unterzeile))
                }
                let m = oberflaeche.merkliste
                if m.verfuegbar {
                    for id in m.sichtbar {
                        e.append(.init(id: "merkliste:\(id)", art: "eintrag", text: m.name(id), details: m.jahr(id).map(String.init)))
                    }
                }
            }
            e.append(.init(id: "filter", art: "auswahl", text: l.filter.rawValue, details: "alle, filme, serien"))
            // Server-Filter (nur mit Metadaten am Server, GET /genres): wie die Filterleiste
            if l.genresDa == true {
                let k = l.kriterien
                e.append(.init(id: "sortierung", art: "auswahl", text: k.sortierung ?? "name",
                               details: TitelListe.Kriterien.sortierungName(k.sortierung) + " · " + TitelListe.Kriterien.sortierungen.joined(separator: ", ")))
                e.append(.init(id: "jahre", art: "auswahl", text: [k.jahrVon, k.jahrBis].map { $0.map(String.init) ?? "" }.joined(separator: "-"),
                               details: k.jahreName))
                e.append(.init(id: "genre:alle", art: "eintrag", text: "Alle Genres\(k.genre == nil ? " ✓" : "")"))
                // Familien; "sonstiges" klappt seine Einzelgenres auf (aktivieren schaltet), die dann folgen
                for g in l.genreKnoepfe {
                    switch g.art {
                    case .klappe:
                        let offen = l.genreKnoepfe.contains { $0.art == .unter }
                        e.append(.init(id: "genre:\(g.id)", art: "klappe", text: g.name,
                                       details: "\(offen ? "aufgeklappt" : "zugeklappt"), \(g.anzahl) Titel"))
                    case .genre, .unter:
                        e.append(.init(id: "genre:\(g.id)", art: "eintrag", text: g.name + (k.genre == g.id ? " ✓" : ""),
                                       details: "\(g.anzahl) Titel" + (g.art == .unter ? " (Sonstiges)" : "")))
                    }
                }
            }
            // Bei 10.000 Titeln brauchte die Ansicht 60-70 ms Hauptthread je Abfrage (tvOS-Simulator), zwei je Schritt von
            // Lauf W: das Werkzeug mass seine eigenen Ruckler. Deshalb die ganze Liste merken, solange `gruppiert` und
            // Filter gleich sind (ohne Altersfreigabe; mit ihr haengt `sichtbar` an Mengen des Servers), sonst je Eintrag,
            // solange er gleich ist (Text und Details haengen nur am Eintrag).
            let schluessel = "\(l.gruppiertStand)/\(l.filter.rawValue)/\(l.formatFilter?.kennung ?? "-")/\(l.startSichtbar)"
            let ohneFreigabe = l.freigabe?.aktiv != true
            if ohneFreigabe, let m = mediathekListe, m.schluessel == schluessel {
                e.append(contentsOf: m.elemente)
                break
            }
            let sichtbareEintraege = l.sichtbar
            var liste: [Ansicht.Element] = []
            liste.reserveCapacity(sichtbareEintraege.count)
            var gemerkt: [String: (MediathekEintrag, Ansicht.Element)] = [:]
            gemerkt.reserveCapacity(sichtbareEintraege.count)
            for g in sichtbareEintraege {
                let el: Ansicht.Element
                if let (alt, a) = mediathekElemente[g.id], alt == g {
                    el = a
                } else {
                    switch g {
                    // Suchtreffer: worueber gefunden (wie an der Kachel) vor den Details
                    case .titel(let t):
                        el = .init(id: g.id, art: "eintrag", text: t.titel,
                                   details: [Trefferhinweis.text(t), t.details].compactMap { $0 }.joined(separator: " · ").nilWennLeer)
                    case .serie(let r):
                        el = .init(id: g.id, art: "eintrag", text: r.titel,
                                   details: [Trefferhinweis.text(r), r.unterzeile].compactMap { $0 }.joined(separator: " · "))
                    }
                }
                gemerkt[g.id] = (g, el)
                liste.append(el)
            }
            mediathekElemente = gemerkt
            mediathekListe = ohneFreigabe ? (schluessel, liste) : nil
            e.append(contentsOf: liste)
        case "serie":
            guard case .serie(let id)? = oberflaeche.pfad.last else { break }
            let r = oberflaeche.titelListe.serie(id)
            let st = oberflaeche.weiterschauen.staende
            titel = r?.titel ?? id
            hinweis = r == nil ? "Serie nicht in der Liste" : r!.unterzeile + (r!.folgenFehlen ? " · Folgen werden geladen" : "")
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let r, let n = r.naechste(st), oberflaeche.freigabe.sichtbar(n.folge.id) {
                e.append(.init(id: "naechste:\(n.folge.id)", art: "knopf", text: "Weiter mit \(Serie.kurz(n.folge.serie))",
                               details: FolgenZeile.name(n.folge)))
            }
            let texte = oberflaeche.folgenTexte.texte
            for f in (r?.folgen ?? []).filter({ oberflaeche.freigabe.sichtbar($0.id) }) {
                // details: SxxEyy, Stand, Erreichbarkeit; dahinter die Beschreibung der Folge, sobald geladen
                e.append(.init(id: "folge:\(f.id)", art: "eintrag", text: FolgenZeile.name(f, texte[f.id]),
                               details: [FolgenZeile.details(f, st[f.id]), texte[f.id]?.beschreibung].compactMap { $0 }.joined(separator: " · ")))
            }
            for staffel in r?.staffeln ?? [] {
                let offen = SerienAnsicht.umzuwandeln(staffel.folgen)
                if !offen.isEmpty, server.darfPflegen != false {
                    e.append(.init(id: "staffel_umwandeln:\(staffel.nummer)", art: "knopf",
                                   text: String(localized: "Staffel für dieses Gerät umwandeln (\(offen.count) DVDs)"),
                                   aktiv: oberflaeche.auftraege.stapelLaeuft == nil, details: "Staffel \(staffel.nummer)"))
                }
                if let r, let t = oberflaeche.auftraege.stapelText["\(r.id)/\(staffel.nummer)"] {
                    e.append(.init(id: "staffel_umwandeln_stand:\(staffel.nummer)", art: "text", text: t, aktiv: false))
                }
            }
        case "titel":
            guard case .titel(let id)? = oberflaeche.pfad.last else { break }
            let s = oberflaeche.titelStand(id)
            // Wie die Leiste: Folgentitel als Ueberschrift, "Serie · S01E02" als eigenes Element (TitelAnsicht.kopf)
            let k = s.kopf
            #if os(tvOS)
            titel = k.eineZeile
            #else
            titel = k.titel
            #endif
            hinweis = s.meldung ?? s.meldungBeimSpielen ?? (s.titel == nil ? "laedt" : nil)
            e.append(.init(id: "zurueck", art: "knopf", text: "Zurueck"))
            if let u = k.unterzeile { e.append(.init(id: "kopf_unterzeile", art: "text", text: u, aktiv: false)) }
            // Altersfreigabe: gesperrt zeigt nur Grund und Freigeben (wie die Seite)
            if let t = s.titel, case let u = oberflaeche.freigabe.urteil(t), !oberflaeche.freigabe.zeigt(u) {
                e.append(.init(id: "gesperrt", art: "text", text: "Gesperrt durch die Altersfreigabe", aktiv: false,
                               details: oberflaeche.freigabe.grund(u, fsk: t.metadaten?.fsk)))
                e.append(.init(id: "freigabe_entsperren", art: "knopf", text: "Mit PIN freigeben (altersfreigabe_setzen mit titel_id)", aktiv: false))
                break
            }
            // Metadaten wie im Kopf der Seite: Name in text, Wert in details (Sprache der App)
            for z in s.titel.map(MetadatenZeilen.zeilen) ?? [] {
                e.append(.init(id: "meta:\(z.id)", art: "text", text: z.name, aktiv: false, details: z.wert))
            }
            if s.titel != nil {
                // Poster: Stand im Lager; ist es kein Plakat (Herkunft kandidat, vorschaubild), dazu die gezeigte Flaeche
                // ("kandidat eingepasst 240×93 in 240×360 pt"), sonst die Herkunft des Servers, wenn er sie nennt
                let bilder = s.titel?.bilder
                let posterID = bilder?.poster.flatMap(PosterLager.serie(aus:)) ?? id
                let herkunft = oberflaeche.poster.einpassungText("detail", posterID) ?? bilder?.posterHerkunft.map { "herkunft \($0)" }
                // Ohne Poster: warum der Server keins zeigt (`poster_grund`, Server-Sitzung 64; nur fuer Pruefansichten,
                // auf dem Bildschirm steht der Platzhalter wie bei jedem Titel ohne Poster)
                let grund = bilder?.poster == nil ? bilder?.posterGrund.map { "grund \($0)" } : nil
                e.append(.init(id: "poster", art: "bild", text: "Poster", aktiv: false,
                               details: ([oberflaeche.poster.standText(posterID)] + [herkunft, grund].compactMap { $0 }).joined(separator: " · ")))
                if bilder?.poster != nil, let n = bilder?.posterNachweis {
                    e.append(.init(id: "bildnachweis", art: "text", text: Bildnachweis.text(n), aktiv: false,
                                   details: Bildnachweis.details(n, herkunft: bilder?.posterHerkunft)))
                }
                e.append(.init(id: "hintergrund", art: "bild", text: "Hintergrundbild", aktiv: false, details: oberflaeche.hintergrund.standText(id)))
                if bilder?.hintergrund != nil, let n = bilder?.hintergrundNachweis {
                    e.append(.init(id: "bildnachweis_hintergrund", art: "text", text: Bildnachweis.text(n, hintergrund: true), aktiv: false,
                                   details: Bildnachweis.details(n, herkunft: nil)))
                }
            }
            if oberflaeche.merkliste.verfuegbar, s.titel != nil {
                let an = oberflaeche.merkliste.enthaelt(id)
                e.append(.init(id: "merken", art: "schalter", text: an ? "Auf der Merkliste" : "Merken", details: an ? "gemerkt" : "nicht gemerkt"))
            }
            // Nicht abspielbar (verfuegbar_grund) wie auf dem Bildschirm (Verfuegbarkeit.swift)
            if let g = s.nichtVerfuegbar {
                e.append(.init(id: "nicht_verfuegbar", art: "text", text: Verfuegbarkeit.text(g.isEmpty ? nil : g), aktiv: false,
                               details: g.isEmpty ? "unbekannt" : g))
            }
            // Karte "DVD umwandeln" wie auf dem Bildschirm (Umwandeln.swift)
            if let dvd = s.umwandeln {
                let a = oberflaeche.auftraege.umwandlung(titel: id)
                let offen = a.map { $0.status == .wartet || $0.status == .laeuft } ?? false
                e.append(.init(id: "umwandeln", art: "karte", text: String(localized: "Diese DVD muss für dieses Gerät einmal umgewandelt werden"),
                               aktiv: false, details: "\(dvd.id)" + (a.map { " · \($0.id) \($0.status.rawValue)" } ?? " · kein Auftrag")))
                if let a, a.status != .abgebrochen {
                    var d: [String] = []
                    if let p = a.platz { d.append("platz \(p)") }
                    if let r = a.restzeit { d.append("restzeit \(r) s") }
                    if let f = a.fortschritt { d.append(String(format: "fortschritt %.3f", f)) }
                    if let c = a.meldungCode { d.append(c) }
                    e.append(.init(id: "umwandeln_stand", art: "text", text: AuftragText.stand(a), aktiv: false, details: d.joined(separator: ", ")))
                    if offen, oberflaeche.auftraege.spielenNachUmwandeln.contains(id) {
                        e.append(.init(id: "umwandeln_spielt_danach", art: "text", text: String(localized: "Spielt von selbst, sobald die Fassung fertig ist."), aktiv: false))
                    }
                }
                if a == nil, let alt = oberflaeche.auftraege.ohneErgebnis(titel: id) {
                    e.append(.init(id: "umwandeln_ergebnis_fehlt", art: "text", text: String(localized: "Die Umwandlung \(alt.id) ist fertig, aber ihre Fassung fehlt am Server. Bitte erneut umwandeln."),
                                   aktiv: false, details: alt.ergebnisDateiId.map { "ergebnis \($0) fehlt" }))
                }
                if !offen, a?.status != .fertig {
                    switch server.darfPflegen {
                    case true?: e.append(.init(id: "umwandeln_anlegen", art: "knopf", text: a?.status == .fehler ? "Erneut versuchen" : "Umwandeln lassen",
                                               details: "POST /auftraege art video_umwandeln datei_id \(dvd.id)"))
                    case false?: e.append(.init(id: "umwandeln_hinweis", art: "text", text: String(localized: "Umwandeln braucht das Recht pflegen. Bitte den Verwalter des Servers, die Umwandlung anzustoßen."), aktiv: false))
                    case nil: e.append(.init(id: "umwandeln_rechte", art: "text", text: "Rechte werden geprueft", aktiv: false))
                    }
                }
            }
            // Fassungswahl und Spalten des Kopfs (Engine 51): Ton, Untertitel und Zuordnung folgen der gewaehlten Fassung
            if let g = s.gewaehlteFassung, let t = s.titel {
                for f in s.fassungen {
                    e.append(.init(id: "fassung:\(f.id)", art: "auswahl", text: TechnikAbzeichen.fassungName(f) + (f.id == g.id ? " ✓" : ""),
                                   details: [TechnikAbzeichen.fassungTechnik(f), TechnikAbzeichen.fassungDatei(f)].filter { !$0.isEmpty }.joined(separator: " · ")))
                }
                e.append(.init(id: "abzeichen", art: "text", text: TechnikAbzeichen.fuerFassung(g).joined(separator: ", "), aktiv: false))
                e.append(.init(id: "spalte:ton", art: "text", text: "Ton", aktiv: false, details: TechnikAbzeichen.tonText(g.technik)))
                e.append(.init(id: "spalte:untertitel", art: "text", text: "Untertitel", aktiv: false, details: TechnikAbzeichen.untertitelText(g.technik)))
                e.append(.init(id: "spalte:zuordnung", art: "text", text: "Zuordnung", aktiv: false, details: DetailKopf.zuordnungText(t, g)))
                if !(s.kapitel[g.id] ?? []).isEmpty {
                    e.append(.init(id: "kapitel_zeigen", art: "knopf", text: "Kapitel", details: s.kapitelOffen ? "offen" : "zu"))
                }
                if DetailKopf.mitTMDB(t) { e.append(.init(id: "tmdb_hinweis", art: "text", text: TMDB.hinweis, aktiv: false)) }
            }
            for f in s.fassungen {
                let sp = Spielbarkeit(f.technik)
                let gruende = sp.gruende.isEmpty ? nil : sp.gruende.joined(separator: "; ")
                // Wie auf dem Bildschirm: nicht abspielbar heisst kein "Weiterschauen ab", sondern der Hinweis (aktiv: false)
                if let w = s.weiterAb(f.id), sp.fassung {
                    e.append(.init(id: "weiter:\(f.id)", art: "knopf", text: "Weiterschauen ab \(Zeit.text(w))", aktiv: sp.fassung, details: f.kopfText))
                }
                e.append(.init(id: "abspielen:\(f.id)", art: "knopf", text: !sp.fassung ? "Auf diesem Geraet nicht abspielbar"
                               : s.stand(fuer: f.id) == nil ? "Abspielen" : "Von vorn", aktiv: sp.fassung,
                               details: [f.kopfText, gruende].compactMap { $0 }.joined(separator: " · ")))
                for k in s.kapitel[f.id] ?? [] {
                    e.append(.init(id: "kapitelstart:\(f.id):\(k.nummer)", art: "knopf", text: k.titel ?? "Kapitel \(k.nummer)",
                                   aktiv: sp.fassung, details: Zeit.text(k.start)))
                }
                for z in Technikzeilen.zeilen(f.technik) {
                    e.append(.init(id: "technik:\(f.id):\(z.id)", art: "text", text: z.name, aktiv: false, details: z.wert))
                }
                for spur in [sp.video].compactMap({ $0 }) + sp.audio + sp.untertitel {
                    e.append(.init(id: "spur:\(f.id):\(spur.id)", art: "text", text: [spur.sprache, spur.text].compactMap { $0 }.joined(separator: " · "),
                                   aktiv: false, details: (spur.spielbar ? "spielbar" : "nicht spielbar") + (spur.hinweis.map { ", \($0)" } ?? "")))
                }
                // Untertitel erkennen je Bildspur einer Datei (nur mit pflegen, wie auf dem Bildschirm; Texterkennung.swift)
                if server.darfPflegen == true {
                    let erkannte = oberflaeche.erkannte.erkannte(f.id)
                    for b in Texterkennung.bildspuren(f) {
                        let a = Texterkennung.auftrag(oberflaeche.auftraege.liste, datei: f.id, spur: b.spur)
                        let erg = Texterkennung.ergebnis(fuer: b, in: erkannte)
                        let offen = a.map { $0.status == .wartet || $0.status == .laeuft } ?? false
                        let name = Texterkennung.name(b)
                        if !offen && erg == nil && a?.status != .fertig {
                            e.append(.init(id: "erkennen:\(f.id):\(b.spur)", art: "knopf",
                                           text: a?.status == .fehler ? String(localized: "Untertitel erneut erkennen: \(name)") : String(localized: "Untertitel erkennen: \(name)"),
                                           details: "POST /auftraege art untertitel_erkennen datei_id \(f.id) spur \(b.spur) sprache \(b.sprache ?? "und")"))
                        }
                        if let t = Texterkennung.stand(a, ergebnis: erg) {
                            var d = ["spur \(b.spur)", b.format.rawValue]
                            if let a {
                                d.append("\(a.id) \(a.status.rawValue)")
                                if let p = a.platz { d.append("platz \(p)") }
                                if let r = a.restzeit { d.append("restzeit \(r) s") }
                                if let fo = a.fortschritt { d.append(String(format: "fortschritt %.3f", fo)) }
                                if let c = a.meldungCode { d.append(c) }
                            }
                            if let erg { d.append("erkannt \(erg.spur) \(erg.datei ?? "")") }
                            e.append(.init(id: "erkennen_stand:\(f.id):\(b.spur)", art: "text", text: t, aktiv: false, details: d.joined(separator: ", ")))
                        }
                        if let a, a.status == .wartet, Texterkennung.fehltTesseract(oberflaeche.umwandler.uebersicht?.umwandler) {
                            e.append(.init(id: "erkennen_hinweis:\(f.id):\(b.spur)", art: "text", text: Texterkennung.tesseractHinweis, aktiv: false,
                                           details: "fehlt tesseract"))
                        }
                    }
                }
                for o in f.speicherorte {
                    e.append(.init(id: "ort:\(f.id):\(o.id)", art: "text", text: Speicherorte.name(o), aktiv: false,
                                   details: Speicherorte.zustand(o, datei: f, sitzung: sitzung)))
                }
                if sitzung.dateiID == f.id, let w = sitzung.ortWechsel {
                    e.append(.init(id: "ortwechsel:\(f.id)", art: "text", text: w, aktiv: false))
                }
            }
            if let t = s.titel {
                let ident = t.identitaet
                e.append(.init(id: "zuordnung", art: "text", text: ZuordnungTeil.status(ident), aktiv: false,
                               details: oberflaeche.pruefliste.eintrag(t.id)?.grundAnzeige))
                if let h = ident.herkunft {
                    e.append(.init(id: "zuordnung_herkunft", art: "text", text: ZuordnungTeil.herkunft(h), aktiv: false, details: h.rawValue))
                }
                for (n, b) in ident.belege.enumerated() {
                    e.append(.init(id: "beleg:\(n)", art: "text", text: b.feld.rawValue, aktiv: false,
                                   details: (b.passt == true ? "passt" : b.passt == false ? "passt nicht" : "ohne Vergleich")
                                       + (b.feld == .laufzeit ? " · wert \(BelegZeile.wert(b.wert, b.feld))"
                                          + (b.vergleichWert.map { " gegen \(BelegZeile.wert($0, b.feld))" } ?? "") : "")
                                       + (b.hinweisAnzeige.map { " · hinweis \(b.hinweisCode ?? "-") \($0)" } ?? "")))
                }
                let darf = server.darfPflegen == true
                let pl = oberflaeche.pruefliste
                e.append(.init(id: "rechte", art: "text",
                               text: server.darfPflegen.map { $0 ? "pflegen" : "ohne pflegen" } ?? "Rechte werden geprueft",
                               aktiv: false,
                               details: "Quelle \(server.rechteQuelle.rawValue) · Pruefliste \(pl.ohneFilter ? "ganz" : "je Titel"), \(pl.anfragen) Anfragen"))
                let kandidaten = oberflaeche.pruefliste.eintrag(t.id)?.kandidaten ?? []
                if !kandidaten.isEmpty, t.bilder?.posterHerkunft == "kandidat", let n = t.bilder?.posterNachweis {
                    e.append(.init(id: "bildnachweis_zuordnung", art: "text", text: Bildnachweis.text(n), aktiv: false,
                                   details: Bildnachweis.seite(n)))
                }
                if kandidaten.isEmpty, pl.geladen(t.id), ident.status != .bestaetigt {
                    e.append(.init(id: "kandidaten_keine", art: "text", text: "Keine Kandidaten", aktiv: false,
                                   details: "Aendern: Suchbegriff, Jahr oder Serie und Folge"))
                }
                for (n, k) in kandidaten.enumerated() {
                    let aktuell = ZuordnungTeil.aktuell(k, ident)
                    // Felder des Kandidaten (Server-Sitzung 54): Jahr, Originaltitel, Quelle, Bild (Stand im Lager), Gruende
                    // als Codes und in der Sprache der App, dazu der Text, den VoiceOver liest
                    let bild = k.bild.map { "bild \(oberflaeche.kandidatBilder.standText($0)) \($0)" } ?? "bild ohne"
                    let gruende = (k.gruende ?? []).map { $0.textCode ?? "-" }
                    let felder: [String?] = [
                        k.tmdbId.map { "TMDB \($0)" }, k.wikidataId.map { "Wikidata \($0)" }, k.punkte.map { "\(Int(($0 * 100).rounded())) %" },
                        k.jahr.map { "jahr \($0)" } ?? "jahr -", k.originaltitel.map { "originaltitel \($0)" },
                        "quelle \(k.quelle?.rawValue ?? "-")", bild,
                        "gruende \(gruende.isEmpty ? "-" : gruende.joined(separator: ","))",
                        ZuordnungTeil.gruende(k).isEmpty ? nil : "grund_text \(ZuordnungTeil.gruende(k).joined(separator: " | "))",
                        "vorgelesen \(ZuordnungTeil.kandidatText(k, aktuell: aktuell))",
                    ]
                    e.append(.init(id: "kandidat:\(n)", art: "knopf", text: "\(k.titel)\(k.jahr.map { " (\($0))" } ?? "")\(aktuell ? " ✓" : "")",
                                   aktiv: darf && !aktuell, details: felder.compactMap { $0 }.joined(separator: " · ")))
                }
                for g in pl.gleicheFilme(t.id) {
                    e.append(.init(id: "gleiche:\(g.schluessel)", art: "text",
                                   text: g.titel.map { "\($0.titel)\($0.jahr.map { " (\($0))" } ?? "")" }.joined(separator: " / "),
                                   aktiv: false, details: g.grundAnzeige))
                    if darf {
                        e.append(.init(id: "gleiche_zusammenlegen:\(g.schluessel)", art: "knopf", text: "Zusammenlegen",
                                       aktiv: !s.zuordnungArbeitet, details: "bleibt \(g.titel[0].id)"))
                        e.append(.init(id: "gleiche_getrennt:\(g.schluessel)", art: "knopf", text: "Getrennt halten", aktiv: !s.zuordnungArbeitet))
                    }
                }
                if ident.status != .bestaetigt, server.darfPflegen != nil {
                    e.append(.init(id: "zuordnung_bestaetigen", art: "knopf", text: "Zuordnung bestaetigen", aktiv: darf && !s.zuordnungArbeitet))
                }
                if darf {
                    e.append(.init(id: "zuordnung_aendern", art: "knopf", text: "Aendern …", aktiv: !s.zuordnungArbeitet,
                                   details: "Suchbegriff, Jahr, Film oder Folge (zuordnung_aendern)"))
                    if let r = s.zuordnungRueckgaengig {
                        e.append(.init(id: "zuordnung_rueckgaengig", art: "knopf", text: "Rueckgaengig", aktiv: !s.zuordnungArbeitet, details: r.text))
                    }
                }
                if let z = ZuordnungTeil.zweifel(ident) {
                    let bester = ZuordnungTeil.zweifelKandidat(oberflaeche.pruefliste.eintrag(t.id))
                    e.append(.init(id: "zuordnung_hinweis", art: "knopf", text: z + (bester.map { " · " + $0 } ?? ""), aktiv: true,
                                   details: "springt zu " + TitelAnsicht.zuordnungHinweisZiel(oberflaeche, t.id, darf: darf)))
                }
                if s.zuordnungArbeitet { e.append(.init(id: "zuordnung_arbeitet", art: "text", text: "Wird an den Server gesendet", aktiv: false)) }
                if s.zuordnungWartetAufAbgleich {
                    e.append(.init(id: "zuordnung_abgleich", art: "text", text: "Neue Kandidaten mit dem naechsten Abgleich", aktiv: false))
                }
                if s.zuordnungAendernOffen {
                    let z = s.zuordnungEingabe
                    e.append(.init(id: "zuordnung_feld_titel", art: "eingabe", text: z.titel, aktiv: true, details: "Titel (Suchbegriff)"))
                    e.append(.init(id: "zuordnung_feld_jahr", art: "eingabe", text: z.jahr, aktiv: true, details: "Jahr"))
                    e.append(.init(id: "zuordnung_feld_art", art: "auswahl", text: z.folge ? "folge" : "film", aktiv: true, details: "film oder folge"))
                    if z.folge {
                        e.append(.init(id: "zuordnung_feld_serie", art: "eingabe", text: z.serie, aktiv: true, details: "Serie"))
                        e.append(.init(id: "zuordnung_feld_staffel", art: "eingabe", text: z.staffel, aktiv: true, details: "Staffel"))
                        e.append(.init(id: "zuordnung_feld_folge", art: "eingabe", text: z.nummer, aktiv: true, details: "Folge"))
                    }
                    if let f = s.zuordnungEingabeFehler { e.append(.init(id: "zuordnung_fehler", art: "text", text: f, aktiv: false)) }
                    e.append(.init(id: "zuordnung_senden", art: "knopf", text: "Uebernehmen", aktiv: !s.zuordnungArbeitet))
                    e.append(.init(id: "zuordnung_abbrechen", art: "knopf", text: "Abbrechen", aktiv: true))
                }
                if let m = s.zuordnungMeldung { hinweis = m }
                if let lp = t.letztePruefung {
                    e.append(.init(id: "letzte_pruefung", art: "text", text: lp.ergebnis.rawValue, aktiv: false, details: "\(lp.modell), \(lp.geprueftAm)"))
                }
            }
        default:
            #if os(tvOS)
            // Werkzeugleiste oben: vorn wie auf dem Bildschirm. tvOS meldet dort weder Kennung noch Rahmen, fokus_bewegen
            // raet dann nach der Reihenfolge; hinten stand der Knopf "unter" der Adresse (Lauf AQ, offen.md 2a (4))
            e.append(.init(id: "einstellungen", art: "knopf", text: "Einstellungen"))
            #endif
            e.append(.init(id: "mediathek", art: "eintrag", text: MediathekEinstieg.text(server)))
            if !server.gekoppelt && server.eingetragen == nil {
                e.append(.init(id: "demo", art: "knopf", text: String(localized: "Demo ansehen"), details: "eingebauter Demo-Katalog ohne Server"))
            }
            e.append(.init(id: "adresse", art: "textfeld", text: oberflaeche.adresse))
            e.append(.init(id: "abspielen", art: "knopf", text: "Abspielen", aktiv: URL(string: oberflaeche.adresse)?.scheme != nil))
            for (i, u) in sitzung.lokaleDateien.enumerated() { e.append(.init(id: "datei:\(i)", art: "eintrag", text: u.lastPathComponent)) }
            for (i, u) in sitzung.zuletzt.enumerated() {
                e.append(.init(id: "zuletzt:\(i)", art: "eintrag", text: u.isFileURL ? u.lastPathComponent : u.absoluteString))
            }
            #if !os(tvOS)
            e.append(.init(id: "einstellungen", art: "knopf", text: "Einstellungen"))
            #endif
        }
        if case .failed(let m) = engine.state, bildschirm == "auswahl" { e.append(.init(id: "fehler", art: "text", text: m, aktiv: false)) }
        // Stille Leiste "Server nicht erreichbar, versuche es wieder" (Verbindung.swift), ueber der Mediathek
        if oberflaeche.verbindung.getrennt, !sitzung.spielt, server.gekoppelt, !oberflaeche.neustart.aktiv {
            let w = oberflaeche.verbindung
            e.insert(.init(id: "verbindung-leiste", art: "text", text: w.leistenText, aktiv: false,
                           details: w.naechsterVersuch.map { String(format: "naechster Versuch in %.0f s", max(0, $0.timeIntervalSinceNow)) }
                               ?? "Probe laeuft"), at: 0)
        }
        // Angekuendigter Neustart des Servers: Hinweis ueber Wiedergabe und Mediathek (Neustart.swift)
        if let t = oberflaeche.neustart.text(), server.gekoppelt {
            let n = oberflaeche.neustart
            e.insert(.init(id: "neustart_angekuendigt", art: "text", text: t, aktiv: false,
                           details: [n.zustand.rawValue, n.version.map { "Fassung \($0)" }, n.grund].compactMap { $0 }.joined(separator: ", ")), at: 0)
        }
        // Kurze Meldung ueber der Mediathek (etwa "Die Datei ist am Server nicht mehr da.")
        if let m = oberflaeche.meldung, !sitzung.spielt {
            e.insert(.init(id: m.kennung, art: "text", text: m.text, aktiv: false), at: 0)
        }
        if kopplungOffen() { sichtbar.append("kopplung") }
        let pfad = sitzung.spielt || oberflaeche.einstellungen ? [bildschirm] : ["auswahl"] + oberflaeche.pfad.map(\.name)
        return mitRahmen(Ansicht(bildschirm: bildschirm, eingeblendet: sichtbar, fokus: oberflaeche.fokus, elemente: e,
                                 breite: oberflaeche.groesse.width, hoehe: oberflaeche.groesse.height, titel: titel, pfad: pfad,
                                 auswahl: oberflaeche.auswahl, suche: suche, mehr: mehr, hinweis: hinweis))
    }

    func navigiere(_ n: Navigation) async throws -> Ansicht {
        if let b = n.bildschirm {
            switch b {
            case "auswahl":
                oberflaeche.einstellungen = false
                if sitzung.spielt { sitzung.schliessen(engine: engine) }
                oberflaeche.pfad = []
            case "server":
                oberflaeche.einstellungen = false
                if sitzung.spielt { sitzung.schliessen(engine: engine) }
                oberflaeche.pfad = [.server]
                server.starteSuche()
            case "mediathek":
                guard server.gekoppelt else {
                    throw SteuerFehler("kein_server", "Kein gekoppelter Server; bildschirm server oder server_verbinden/server_koppeln.", status: 409)
                }
                oberflaeche.einstellungen = false
                if sitzung.spielt { sitzung.schliessen(engine: engine) }
                oberflaeche.pfad = [.mediathek]
                await oberflaeche.titelListe.ladeWennNoetig(server)
                await oberflaeche.weiterschauen.ladeWennAlt(server, liste: oberflaeche.titelListe)
            case "wiedergabe":
                guard sitzung.spielt else { throw SteuerFehler("nichts_offen", "Es laeuft nichts; erst wiedergabe_starten.", status: 409) }
                oberflaeche.einstellungen = false
            case "einstellungen", "steuerung":
                oberflaeche.einstellungen = true
                oberflaeche.auftraegeOffen = false
                oberflaeche.nichtAbspielbar.offen = false
                oberflaeche.serverSeite.offen = false
                oberflaeche.serverWahl.offen = false
                // Ueber zeigt die Serverversion: die Ansicht laedt sie beim Erscheinen; hier abwarten, damit ansicht_lesen sie hat
                if server.gekoppelt, oberflaeche.serverSeite.auskunft == nil { await oberflaeche.serverSeite.ladeServer(server) }
            case "server_stand":
                guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
                oberflaeche.einstellungen = true
                oberflaeche.auftraegeOffen = false
                oberflaeche.nichtAbspielbar.offen = false
                oberflaeche.serverWahl.offen = false
                oberflaeche.serverSeite.offen = true
                await oberflaeche.serverSeite.lade(server, umwandler: oberflaeche.umwandler)
            case "server_wahl":
                guard !server.gekoppelte.isEmpty else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
                oberflaeche.einstellungen = true
                oberflaeche.auftraegeOffen = false
                oberflaeche.nichtAbspielbar.offen = false
                oberflaeche.serverSeite.offen = false
                oberflaeche.serverWahl.offen = true
                await oberflaeche.serverWahl.pruefe(server)
            case "nicht_abspielbar":
                guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
                oberflaeche.einstellungen = true
                oberflaeche.auftraegeOffen = false
                oberflaeche.serverSeite.offen = false
                oberflaeche.serverWahl.offen = false
                oberflaeche.nichtAbspielbar.offen = true
                await oberflaeche.nichtAbspielbar.lade(server)
            case "auftraege":
                guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
                oberflaeche.einstellungen = true
                oberflaeche.auftraegeOffen = true
                oberflaeche.nichtAbspielbar.offen = false
                oberflaeche.serverSeite.offen = false
                oberflaeche.serverWahl.offen = false
                await oberflaeche.auftraege.lade(server)
            case "zurueck":
                zurueck()
            default:
                throw SteuerFehler("ungueltige_anfrage", "Bildschirm \(b) gibt es nicht.", status: 400)
            }
            oberflaeche.auswahl = nil
        }
        if let id = n.titelId { try await oeffneTitel(id) }
        if let a = n.adresse { oberflaeche.adresse = a }
        if let s = n.suche {
            guard bildschirm == "mediathek" else { throw SteuerFehler("ungueltige_anfrage", "suche gibt es nur in der Mediathek (bildschirm mediathek).", status: 409) }
            oberflaeche.titelListe.suche = s
            await oberflaeche.titelListe.ladeWennNoetig(server)
        }
        for t in n.einblenden ?? [] { try teil(t, true) }
        for t in n.ausblenden ?? [] { try teil(t, false) }
        if n.nachladen == true {
            guard bildschirm == "mediathek" else { throw SteuerFehler("ungueltige_anfrage", "nachladen gibt es nur in der Mediathek.", status: 409) }
            await oberflaeche.titelListe.lade(server, neu: false)
        }
        if let v = n.rollen {
            #if os(tvOS)
            throw SteuerFehler("nicht_unterstuetzt", "rollen gibt es auf tvOS nicht (dort rollt der Fokus; FluessigkeitTests mit der Fernbedienung).")
            #else
            guard bildschirm == "mediathek" else { throw SteuerFehler("ungueltige_anfrage", "rollen gibt es nur in der Mediathek.", status: 409) }
            let nr = KatalogLast.rollstand.nr + 1
            KatalogLast.rollstand = .init(nr: nr, laeuft: v != 0)
            oberflaeche.rollauftrag = v == 0 ? nil : .init(punkteJeS: v, sekunden: min(max(n.rollenSekunden ?? 10, 0.5), 120), nr: nr)
            #endif
        }
        if let id = n.auswahl {
            try pruefeElement(id, "auswahl")
            oberflaeche.auswahl = id
            #if os(tvOS)
            oberflaeche.fokusZiel = id
            #endif
        }
        if let id = n.fokus {
            try pruefeElement(id, "fokus")
            oberflaeche.fokusZiel = id
            #if !os(tvOS)
            oberflaeche.fokus = id
            #endif
        }
        if let id = n.aktivieren { try await aktiviere(id) }
        // Der Oberflaeche einen Takt geben, damit ansicht() den neuen Stand zeigt (und der Fokus ankommt).
        try? await Task.sleep(for: .milliseconds(n.fokus != nil || n.auswahl != nil ? 900 : 150))
        #if os(tvOS)
        // Kam der Fokus in 900 ms nicht an (Raster rollt erst hin, FokusAbgleich setzt bei 830 ms zuletzt), bis 1,5 s
        // nachsehen, statt zu frueh "verfehlt" zu melden (Befund 12). Der Rhythmus von Lauf W bleibt 0,9 s je Schritt.
        if let id = n.fokus ?? n.auswahl {
            for _ in 0..<12 where oberflaeche.fokus != id { try? await Task.sleep(for: .milliseconds(50)) }
        }
        #endif
        var v = ansicht()
        #if os(tvOS)
        if let id = n.fokus ?? n.auswahl, oberflaeche.fokus != id {
            v.hinweis = "Fokus auf \(id) nicht gesetzt (nicht fokussierbar); Fokus ist \(oberflaeche.fokus ?? "-")."
        }
        #endif
        return v
    }

    private func pruefeElement(_ id: String, _ feld: String) throws {
        guard ansicht().elemente.contains(where: { $0.id == id }) else {
            throw SteuerFehler("ungueltige_anfrage", "\(feld): Element \(id) gibt es auf \(bildschirm) nicht; siehe ansicht_lesen.", status: 400)
        }
    }

    /// Ein Schritt zurueck, wie der Zurueck-Knopf bzw. Menu auf der Fernbedienung.
    private func zurueck() {
        if oberflaeche.einstellungen, oberflaeche.auftraegeOffen { oberflaeche.auftraegeOffen = false }
        else if oberflaeche.einstellungen, oberflaeche.nichtAbspielbar.offen { oberflaeche.nichtAbspielbar.offen = false }
        else if oberflaeche.einstellungen, oberflaeche.serverSeite.offen { oberflaeche.serverSeite.offen = false }
        else if oberflaeche.einstellungen, oberflaeche.serverWahl.offen { oberflaeche.serverWahl.offen = false }
        else if oberflaeche.einstellungen { oberflaeche.einstellungen = false }
        else if oberflaeche.spurenSichtbar { oberflaeche.spurenSichtbar = false }
        else if oberflaeche.kapitelSichtbar { oberflaeche.kapitelSichtbar = false }
        else if sitzung.spielt { sitzung.schliessen(engine: engine) }
        else if !oberflaeche.pfad.isEmpty { oberflaeche.pfad.removeLast() }
        oberflaeche.auswahl = nil
    }

    /// Titel des Servers oeffnen, wie ein Klick in der Mediathek; wartet, bis die Fassungen geladen sind.
    private func oeffneTitel(_ id: String) async throws {
        guard server.gekoppelt else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        oberflaeche.einstellungen = false
        oberflaeche.nichtAbspielbar.offen = false
        oberflaeche.serverSeite.offen = false
        oberflaeche.serverWahl.offen = false
        if sitzung.spielt { sitzung.schliessen(engine: engine) }
        oberflaeche.zeigeTitel(id)
        oberflaeche.auswahl = nil
        let s = oberflaeche.titelStand(id)
        await s.ladeWennNoetig(server)
        if let m = s.meldung { throw SteuerFehler("nicht_gefunden", "Titel \(id): \(m)", status: 404) }
        await s.ladeKapitel(server)
        await oberflaeche.pruefliste.ladeWennNoetig(server, titel: id)
        await haltePfad(auf: id)
    }

    /// Zaehlt, wie oft `haltePfad` die Detailseite neu setzen musste (diagnose_lesen `steuerung.pfad_nachgesetzt`)
    private(set) var pfadNachgesetzt = 0

    /// Der Pfad muss nach `oeffneTitel` auf dem Titel stehen bleiben. Kommt `titel_id` gleich nach einem Wechsel des
    /// Bildschirms (etwa `bildschirm: mediathek`), laeuft dessen Uebergang im NavigationStack noch; an seinem Ende
    /// schreibt der Stapel seinen eigenen Stand zurueck, und die eben angehaengte Detailseite ist wieder weg (tvOS unter
    /// Last, docs/offen.md 1q (7)). Darum kurz zusehen und neu setzen, bis der Pfad haelt.
    private func haltePfad(auf id: String) async {
        var ruhig = 0
        for _ in 0..<20 where ruhig < 3 {
            if oberflaeche.pfad.last == .titel(id) {
                ruhig += 1
            } else {
                ruhig = 0
                pfadNachgesetzt += 1
                oberflaeche.zeigeTitel(id)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func teil(_ t: String, _ an: Bool) throws {
        switch t {
        case "bedienung": if an { oberflaeche.eingabe() } else { oberflaeche.bedienungSichtbar = false }
        case "spuren": oberflaeche.spurenSichtbar = an
        case "kapitel": oberflaeche.kapitelSichtbar = an
        default: throw SteuerFehler("ungueltige_anfrage", "Teil \(t) gibt es nicht (bedienung, spuren, kapitel).", status: 400)
        }
    }

    /// Wie ein Klick auf das Element. Dieselben Aufrufe wie die Knoepfe in den Ansichten.
    private func aktiviere(_ id: String) async throws {
        guard let el = ansicht().elemente.first(where: { $0.id == id }) else {
            throw SteuerFehler("ungueltige_anfrage", "Element \(id) gibt es auf \(bildschirm) nicht; siehe ansicht_lesen.", status: 400)
        }
        guard el.aktiv else { throw SteuerFehler("ungueltige_anfrage", "Element \(id) ist nicht aktiv.", status: 409) }
        // tvOS: Aktivieren ueber die Steuerung bewegt die Fokus-Engine nicht; `fokus` bleibt, was der FocusState meldet
        // (docs/offen.md 1t (3), 1u (7): sonst nannte ansicht_lesen das zuletzt aktivierte Element, und ein folgender
        // Fokuswunsch auf dasselbe Element meldete Erfolg, ohne dass der Fokus ankam). Mac und iOS wie bisher.
        #if !os(tvOS)
        oberflaeche.fokus = id
        #endif
        let teile = id.split(separator: ":", maxSplits: 1).map(String.init)
        switch (teile[0], teile.count > 1 ? teile[1] : nil) {
        case ("adresse", _), ("suche", _): break
        case ("hinweis_spaeter", _): oberflaeche.einrichtung.spaeterGedrueckt()
        case ("hinweis_einstellungen", _): oberflaeche.einrichtung.oeffneEinstellungen()
        case ("warum_60hz", _): oberflaeche.einrichtung.zeige("inhalt_anpassen")
        case ("einrichtung_zeigen", let h?): oberflaeche.einrichtung.zeige(h)
        case ("einrichtung_aus", let h?): oberflaeche.einrichtung.setzeAus(h, !oberflaeche.einrichtung.aus.contains(h))
        case ("bereich", nil):
            let alle = Oberflaeche.Bereich.allCases
            oberflaeche.bereich = alle[(alle.firstIndex(of: oberflaeche.bereich)! + 1) % alle.count]
        case ("bereich", let b?):
            guard let x = Oberflaeche.Bereich(rawValue: b) else { break }
            oberflaeche.bereich = x
        case ("format", let f?):
            oberflaeche.titelListe.formatFilter = TechnikAbzeichen.Format.allCases.first { $0.kennung == f }
        case ("start_details", nil):
            if let k = oberflaeche.startKopf { oberflaeche.pfad.append(.titel(k)) }
        case ("start_abspielen", nil):
            if let k = oberflaeche.startKopf { oberflaeche.startAbspielen?(k) }
        case ("neu", let rest?):
            if rest.hasPrefix("serie:") { oberflaeche.pfad.append(.serie(String(rest.dropFirst(6)))) }
            else { oberflaeche.pfad.append(.titel(rest)) }
        case ("filter", _):
            let alle = TitelListe.Filter.allCases
            let l = oberflaeche.titelListe
            l.filter = alle[(alle.firstIndex(of: l.filter)! + 1) % alle.count]
            oberflaeche.bereich = .zu(l.filter)
        case ("genre", TitelListe.sonstiges?) where oberflaeche.titelListe.genreKnoepfe.contains(where: { $0.art == .klappe }):
            let l = oberflaeche.titelListe
            l.sonstigesOffen = !l.genreKnoepfe.contains { $0.art == .unter }
        case ("genre", let g?):
            // Wie ein Klick auf den Knopf: waehlt das Genre, ein zweiter Klick hebt die Wahl auf
            let l = oberflaeche.titelListe
            l.kriterien.genre = g == "alle" || l.kriterien.genre == g ? nil : g
            await l.ladeWennNoetig(server)
        case ("sortierung", _):
            // Schaltet weiter wie filter: Katalog, dann die Sortierungen der Reihe nach
            let l = oberflaeche.titelListe
            let alle: [String?] = [nil] + TitelListe.Kriterien.sortierungen.filter { $0 != "name" }
            l.kriterien.sortierung = alle[((alle.firstIndex(of: l.kriterien.sortierung) ?? 0) + 1) % alle.count]
            await l.ladeWennNoetig(server)
        case ("jahre", _):
            // Alle Jahre, dann die Jahrzehnte der Auswahl
            let l = oberflaeche.titelListe
            let alle: [Int?] = [nil] + TitelListe.Kriterien.jahrzehnte
            let i = alle.firstIndex(of: l.kriterien.jahrVon) ?? 0
            let neu = alle[(i + 1) % alle.count]
            l.kriterien.jahrVon = neu
            l.kriterien.jahrBis = neu.map { $0 + 9 }
            await l.ladeWennNoetig(server)
        case ("abspielen", nil):
            sitzung.oeffnen(try Self.url(oberflaeche.adresse), engine: engine, autoplay: einstellung.autoplay, audiosprache: einstellung.audiosprache, untertitelsprache: einstellung.untertitelsprache)
        case ("abspielen", let datei?), ("weiter", let datei?):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let ab = teile[0] == "weiter" ? oberflaeche.titelStand(t).weiterAb(datei) : nil
            try await MediathekAbspielen.spiele(titel: t, datei: datei, ab: ab, server: server, sitzung: sitzung, engine: engine, einstellungen: einstellung)
        case ("mediathek", _):
            if server.gekoppelt {
                oberflaeche.pfad = [.mediathek]
                await oberflaeche.titelListe.ladeWennNoetig(server)
            } else {
                oberflaeche.pfad = [.server]
                server.starteSuche()
            }
        case ("titel", let t?), ("weiterschauen", let t?), ("merkliste", let t?), ("folge", let t?), ("naechste", let t?),
             ("umzuwandeln", let t?), ("nicht_abspielbar", let t?): try await oeffneTitel(t)
        case ("server_umschalten", let a?):
            _ = try await serverUmschalten(adresse: a)
        case ("server_wahl_oeffnen", nil):
            oberflaeche.einstellungen = true
            oberflaeche.serverWahl.offen = true
            await oberflaeche.serverWahl.pruefe(server)
        case ("server_hinzufuegen", nil):
            oberflaeche.serverHinzufuegen(server)
        case ("server_entfernen", let k?):
            // Entfernen nur auf dem Bildschirm nach Bestaetigung (loescht Token und Zwischenspeicher dieses Servers)
            let v = try await serverEntfernenVorschau(k)
            throw SteuerFehler("bestaetigung_noetig", "Entfernen fuehrt nur die Oberflaeche nach Bestaetigung aus; Vorschau: \(v["text"]?.text ?? "") (server_entfernen).", status: 409)
        case ("server_entfernen_bestaetigen", _):
            throw SteuerFehler("bestaetigung_noetig", "Bestaetigen geht nur auf dem Bildschirm.", status: 409)
        case ("server_stand_oeffnen", nil):
            oberflaeche.serverSeite.offen = true
            await oberflaeche.serverSeite.lade(server, umwandler: oberflaeche.umwandler)
        case ("aufraeumen_vorschau", let q?):
            _ = try await oberflaeche.serverSeite.vorschau(q, server)
        case ("quelle_inhalt", let q?):
            let l = oberflaeche.serverSeite
            if l.inhalt[q] == nil { await l.ladeInhalt(q, server) } else { l.inhaltSchliessen(q) }
        case ("quelle_links", let q?):
            let l = oberflaeche.serverSeite
            guard !l.links(q).isEmpty else { throw SteuerFehler("nicht_gefunden", "Quelle \(q) nennt keine Links (quellen_lesen).", status: 404) }
            l.linksUmschalten(q)
        case ("quelle_filter", let q?):
            let l = oberflaeche.serverSeite
            await l.ladeInhalt(q, filter: (l.inhalt[q]?.filter ?? .alle).naechster, server)
        case ("quelle_mehr", let q?):
            await oberflaeche.serverSeite.ladeInhalt(q, mehr: true, server)
        case ("quelle_befunde", let q?):
            let l = oberflaeche.serverSeite
            guard l.faehigkeiten.kann(.befunde) else { throw Self.nichtUnterstuetzt("Befunde") }
            if l.befunde[q] == nil { await l.ladeBefunde(q, server) } else { l.befundeSchliessen(q) }
        case ("tmdb_speichern", _):
            throw SteuerFehler("bestaetigung_noetig", "Den TMDB-Schluessel traegt nur die Oberflaeche ein (Feld auf der Server-Seite); ein Schluessel geht nie ueber die Steuerung.", status: 409)
        case ("tmdb_entfernen", nil):
            let u = oberflaeche.umwandler
            guard u.tmdb?.gesetzt == true else { throw SteuerFehler("nicht_moeglich", "Kein TMDB-Schluessel eingetragen.", status: 409) }
            if !(await u.setzeTMDB(nil, server: server)) {
                throw SteuerFehler("server_fehler", u.tmdbFehler ?? "TMDB-Schluessel nicht entfernt.", status: 502)
            }
        case ("quelle_anlegen", _):
            // Wie am Server (MCP ohne POST /quellen): den Ordner waehlt der Betreiber, nicht ein Sprachmodell
            throw SteuerFehler("bestaetigung_noetig", "Eine Quelle legt nur die Oberflaeche an (Ordner eingeben, Als Quelle aufnehmen); lesen geht mit quelle_befunde_lesen und quellen_lesen.", status: 409)
        case ("quelle_pruefsummen", let q?):
            let l = oberflaeche.serverSeite
            l.mitPruefsummen[q] = !(l.mitPruefsummen[q] ?? false)
        case ("quelle_scan_abbrechen", let q?):
            // Abbrechen haelt nur Arbeit des Servers an (schon gerechnete Summen bleiben): auch ueber die Steuerung
            await oberflaeche.serverSeite.scanAbbrechen(q, server)
        case ("quelle_scannen", let q?):
            // Einlesen startet nur auf dem Bildschirm (liest die Quelle neu, nimmt Titel fehlender Dateien aus dem Katalog);
            // ueber die Steuerung die Vorschau: was eingelesen wuerde und ob schon ein Scan laeuft
            throw SteuerFehler("bestaetigung_noetig", "Einlesen startet nur die Oberflaeche (Jetzt einlesen); Vorschau: \(scanVorschau(q)).", status: 409)
        case ("aufraeumen", _):
            // Ausfuehren nur auf dem Bildschirm mit Bestaetigung (verschiebt Sidecars am Server)
            throw SteuerFehler("bestaetigung_noetig", "Aufraeumen fuehrt nur die Oberflaeche nach Bestaetigung aus; ueber die Steuerung gibt es die Vorschau (aufraeumen_vorschau:<quelle>, quellen_lesen vorschau).", status: 409)
        case ("aktualisierung_pruefen", nil):
            await oberflaeche.serverSeite.aktualisierungPruefen(server)
        case ("aktualisierung_trotz_stream", nil):
            throw SteuerFehler("bestaetigung_noetig", "Trotz laufender Wiedergabe einspielen fragt auf dem Bildschirm nach; ueber die Steuerung server_aktualisierung_einspielen mit version und trotz_stream.", status: 409)
        case ("aktualisierung_einspielen", nil):
            // Wie Aufraeumen: der Knopf auf dem Bildschirm fragt nach; ueber die Steuerung mit Fassung als Bestaetigung
            throw SteuerFehler("bestaetigung_noetig", "Einspielen fragt auf dem Bildschirm nach; ueber die Steuerung server_aktualisierung_einspielen mit version.", status: 409)
        case ("sicherung_taeglich", _):
            let u = oberflaeche.umwandler
            _ = try await oberflaeche.serverSeite.setzeSicherung(u.einstellungen?.sicherungTaeglich == nil ? "03:30" : nil, server: server, umwandler: u)
        case ("nicht_abspielbar_oeffnen", nil):
            oberflaeche.nichtAbspielbar.offen = true
            await oberflaeche.nichtAbspielbar.lade(server)
        case ("nicht_abspielbar_mehr", nil):
            await oberflaeche.nichtAbspielbar.lade(server, neu: false)
        case ("staffel_umwandeln", let n?):
            guard case .serie(let r)? = oberflaeche.pfad.last, let serie = oberflaeche.titelListe.serie(r), let nr = Int(n) else { break }
            guard try await SerienAnsicht.umwandeln(serie, staffel: nr, oberflaeche: oberflaeche, server: server) != nil else {
                throw SteuerFehler("nicht_gefunden", "Staffel \(n) hat keine DVD, die umgewandelt werden muss.", status: 404)
            }
        case ("fassung", let datei?):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            oberflaeche.titelStand(t).gewaehlt = datei
        case ("kapitel_zeigen", nil):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            oberflaeche.titelStand(t).kapitelOffen.toggle()
        case ("merken", nil):
            // Detailseite bzw. Wiedergabe: den gezeigten Titel merken oder vergessen
            let t: String? = { if case .titel(let x)? = oberflaeche.pfad.last, !sitzung.spielt { return x }; return sitzung.titelID }()
            guard let t else { throw SteuerFehler("ungueltige_anfrage", "Kein Titel.", status: 409) }
            try await oberflaeche.merkliste.setze(t, !oberflaeche.merkliste.enthaelt(t), server: server, liste: oberflaeche.titelListe)
        case ("serie", let r?):
            oberflaeche.pfad = [.mediathek, .serie(r)]
            await oberflaeche.titelListe.folgen(r, server)
            await oberflaeche.weiterschauen.ladeWennAlt(server, liste: oberflaeche.titelListe)
        case ("kapitelstart", let rest?):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let x = rest.split(separator: ":")
            guard x.count == 2, let n = Int(x[1]), let k = oberflaeche.titelStand(t).kapitel[String(x[0])]?.first(where: { $0.nummer == n }) else { break }
            try await MediathekAbspielen.spiele(titel: t, datei: String(x[0]), ab: k.start, server: server, sitzung: sitzung, engine: engine,
                                                einstellungen: einstellung)
        case ("auftraege", nil):
            oberflaeche.auftraegeOffen = true
            await oberflaeche.auftraege.lade(server)
            await oberflaeche.auftraege.ladeUmzuwandeln(server)
        case ("dvds_einreihen", nil):
            oberflaeche.umwandler.vorschauOffen = true
            try await oberflaeche.umwandler.ladeVorschau(server)
        case ("einreihen_bestaetigen", nil):
            guard oberflaeche.umwandler.vorschau != nil else {
                throw SteuerFehler("nichts_offen", "Keine Vorschau offen; erst dvds_einreihen aktivieren.", status: 409)
            }
            _ = try await dvdsEinreihen(probe: false)
        case ("einreihen_abbrechen", nil):
            oberflaeche.umwandler.vorschauSchliessen()
        case ("auftrag_abbrechen", let a?):
            try await oberflaeche.auftraege.abbrechen(a, server: server)
        case ("auftrag_wiederholen", let a?):
            try await oberflaeche.auftraege.wiederholen(a, server: server)
        case ("erkennen", let k?):
            // erkennen:<datei>:<spur> auf der Detailseite (Texterkennung.swift)
            let t = k.split(separator: ":")
            guard t.count == 2, let n = Int(t[1]) else { throw SteuerFehler("ungueltige_anfrage", "erkennen:<datei>:<spur>.", status: 400) }
            let d = String(t[0])
            guard case .titel(let titel)? = oberflaeche.pfad.last,
                  let f = oberflaeche.titelStand(titel).fassungen.first(where: { $0.id == d }),
                  let b = Texterkennung.bildspuren(f).first(where: { $0.spur == n }) else {
                throw SteuerFehler("nicht_gefunden", "Keine Bildspur \(n) der Datei \(d) auf dieser Seite.", status: 404)
            }
            try await oberflaeche.auftraege.erkennen(datei: d, titel: titel, spur: n, sprache: b.sprache, server: server)
        case ("umwandeln_anlegen", _):
            guard case .titel(let t)? = oberflaeche.pfad.last, let dvd = oberflaeche.titelStand(t).umwandeln else { break }
            try await Umwandeln.anlegen(titel: t, datei: dvd.id, lager: oberflaeche.auftraege, server: server)
        case ("zuordnung_bestaetigen", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let st = oberflaeche.titelStand(t)
            if await !st.bestaetigen(server, oberflaeche: oberflaeche) {
                throw SteuerFehler("zuordnung", st.zuordnungMeldung ?? "fehlgeschlagen", status: 409)
            }
        case ("zuordnung_rueckgaengig", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let st = oberflaeche.titelStand(t)
            guard st.zuordnungRueckgaengig != nil else { throw SteuerFehler("nichts_offen", "Nichts zurueckzunehmen.", status: 409) }
            await st.rueckgaengig(server, oberflaeche: oberflaeche)
            if st.zuordnungRueckgaengig != nil { throw SteuerFehler("zuordnung", st.zuordnungMeldung ?? "fehlgeschlagen", status: 409) }
        case ("zuordnung_aendern", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            guard server.darfPflegen == true else { throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen.", status: 403) }
            oberflaeche.titelStand(t).aendernOeffnen()
        case ("zuordnung_abbrechen", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            oberflaeche.titelStand(t).zuordnungAendernOffen = false
        case ("zuordnung_senden", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let st = oberflaeche.titelStand(t)
            guard st.zuordnungAendernOffen else { throw SteuerFehler("nichts_offen", "Formular Zuordnung aendern ist nicht offen.", status: 409) }
            if let f = await st.aendern(server, oberflaeche: oberflaeche) { throw SteuerFehler("zuordnung", f, status: 400) }
        case ("zuordnung_hinweis", _):
            guard case .titel(let t)? = oberflaeche.pfad.last else { break }
            let ziel = TitelAnsicht.zuordnungHinweisZiel(oberflaeche, t, darf: server.darfPflegen == true)
            oberflaeche.auswahl = ziel
            oberflaeche.fokusZiel = ziel
            // Wie der Knopf: die Seite rollt zur Zuordnung (iOS, macOS; auf tvOS rollt der Fokus ohnehin)
            oberflaeche.zuordnungSprung = .init(titel: t, nummer: (oberflaeche.zuordnungSprung?.nummer ?? 0) + 1)
        case ("gleiche_zusammenlegen", let k?), ("gleiche_getrennt", let k?):
            guard case .titel(let t)? = oberflaeche.pfad.last,
                  let g = oberflaeche.pruefliste.gleicheFilme(t).first(where: { $0.schluessel == k }) else {
                throw SteuerFehler("nicht_gefunden", "Keine Gruppe \(k) auf dieser Seite.", status: 404)
            }
            guard server.darfPflegen == true else { throw SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen.", status: 403) }
            let st = oberflaeche.titelStand(t)
            let wahl: GleicheFilmeEntscheidung.Wahl = id.hasPrefix("gleiche_zusammenlegen") ? .zusammenlegen : .getrennt
            await oberflaeche.gleicheEntscheiden(g, wahl, server: server, stand: st)
            let m = oberflaeche.titelStand(g.titel[0].id).zuordnungMeldung ?? st.zuordnungMeldung ?? ""
            if !(m.hasPrefix("Zusammengelegt") || m.hasPrefix("Getrennt")) { throw SteuerFehler("gleiche_filme", m, status: 409) }
        case ("kandidat", let n?):
            guard case .titel(let t)? = oberflaeche.pfad.last, let i = Int(n),
                  let k = oberflaeche.pruefliste.eintrag(t)?.kandidaten?[safe: i] else { break }
            let st = oberflaeche.titelStand(t)
            if await !st.waehle(k, server, oberflaeche: oberflaeche) { throw SteuerFehler("zuordnung", st.zuordnungMeldung ?? "fehlgeschlagen", status: 409) }
        case ("gefunden", let i?):
            guard let n = Int(i), n < server.gefunden.count else { break }
            let g = server.gefunden[n]
            _ = try await serverVerbinden(adresse: g.adresse, fingerabdruck: g.fingerabdruck)
        case ("kopplung_anfragen", _): try await ServerFindenAnsicht.kopplungAnfragen(server)
        case ("neuer_code", nil): try await ServerFindenAnsicht.kopplungAnfragen(server)
        case ("demo_beenden", nil):
            guard server.istDemo else { throw SteuerFehler("ungueltige_anfrage", "Keine Demo aktiv.", status: 409) }
            if sitzung.spielt { sitzung.schliessen(engine: engine) }
            server.trennen()
            oberflaeche.mediathekLeeren()
            oberflaeche.einstellungen = false
            oberflaeche.pfad = [.server]
            server.starteSuche()
        case ("demo", nil):
            guard !server.gekoppelt else { throw SteuerFehler("ungueltige_anfrage", "Schon mit einem Server verbunden.", status: 409) }
            try await DemoModus.starten(server)
            oberflaeche.mediathekLeeren()
            oberflaeche.pfad = [.mediathek]
            await oberflaeche.titelListe.ladeWennNoetig(server)
        case ("datei", let i?): sitzung.oeffnen(sitzung.lokaleDateien[Int(i)!], engine: engine, autoplay: einstellung.autoplay, audiosprache: einstellung.audiosprache, untertitelsprache: einstellung.untertitelsprache)
        case ("zuletzt", let i?): sitzung.oeffnen(sitzung.zuletzt[Int(i)!], engine: engine, autoplay: einstellung.autoplay, audiosprache: einstellung.audiosprache, untertitelsprache: einstellung.untertitelsprache)
        case ("einstellungen", _): oberflaeche.einstellungen = true
        case ("schliessen", _): oberflaeche.einstellungen = false
        case ("app.autoplay", _): einstellung.autoplay.toggle()
        case ("app.naechste_folge", _): einstellung.naechsteFolge.toggle()
        case ("naechste_folge_jetzt", _): await oberflaeche.naechsteFolge.jetzt()
        case ("naechste_folge_abbrechen", _): oberflaeche.naechsteFolge.abbrechen()
        case ("wiederherstellen_fortsetzen", _):
            await oberflaeche.wiederherstellung.fortsetzen()
            for _ in 0..<200 where sitzung.startLaeuft { try await Task.sleep(for: .milliseconds(50)) }
        case ("profil_wechseln", _):
            oberflaeche.einstellungen = false
            oberflaeche.profile.karteOffen = true
        case ("profil", let id?):
            // Profil mit PIN: die Karte fragt sie ab; ueber die Steuerung geht das mit profil_waehlen und pin
            if oberflaeche.profile.liste.first(where: { $0.id == id })?.pinGesetzt == true, id != oberflaeche.profile.aktiv {
                throw SteuerFehler("pin_noetig", "Profil mit PIN: profil_waehlen mit pin.", status: 409)
            }
            try await oberflaeche.profile.waehle(id, pin: nil, server: server)
        case ("wiederherstellen_mediathek", _): oberflaeche.wiederherstellung.zurMediathek(oberflaeche)
        case ("link_wechseln", _):
            try await linkRueckfrageBeantworten(wechseln: true)
            for _ in 0..<200 where sitzung.startLaeuft { try await Task.sleep(for: .milliseconds(50)) }
        case ("link_abbrechen", _): try await linkRueckfrageBeantworten(wechseln: false)
        case ("zurueck", _): zurueck()
        case ("spuren", _): oberflaeche.spurenSichtbar.toggle()
        case ("abspielen_pause", _): engine.togglePlayPause()
        case ("erneut_versuchen", _):
            WiedergabeErneut.versuchen(server: server, sitzung: sitzung, engine: engine, einstellungen: einstellung,
                                       verbindung: oberflaeche.verbindung)
        case ("untertitel", let was?): UntertitelRegler.aendere(sitzung, einstellung, was)
        case ("kapitelmenue", _): oberflaeche.kapitelSichtbar.toggle()
        case ("bild_im_bild", _): _ = try await setzeBildImBild(an: !(bib?.aktiv ?? false), automatisch: nil)
        case ("geschwindigkeit", let r?): if let x = Float(r) { engine.setPlaybackRate(x) }
        case ("schlummer", let w?): _ = try setzeSchlummer(minuten: Int(w), bis: Int(w) == nil && w != "aus" ? w : nil, aus: w == "aus")
        case ("versatz", "null"?): sitzung.setzeVersatz(tonMs: 0, untertitelMs: 0, engine: engine)
        case ("versatz", let r?):
            // versatz:ton+10, versatz:untertitel-100
            guard let i = r.firstIndex(where: { $0 == "+" || $0 == "-" }), let d = Int(r[i...]) else { break }
            if r.hasPrefix("ton") { sitzung.setzeVersatz(tonMs: VersatzLager.ms(engine.audioOffset) + d, engine: engine) }
            else { sitzung.setzeVersatz(untertitelMs: VersatzLager.ms(engine.subtitleOffset) + d, engine: engine) }
        case ("spur", let n?):
            guard let t = engine.tracks.first(where: { $0.number == UInt64(n) }) else { break }
            if t.kind == "audio" { engine.selectAudioTrack(t.number) }
            if t.kind == "subtitle" { engine.selectSubtitleTrack(engine.selectedSubtitleTrack == t.number ? nil : t.number) }
        case ("kapitel", let n?):
            if let k = Int(n), k >= 1, k <= engine.chapters.count { engine.seek(to: engine.chapters[k - 1].start.seconds) }
        default:
            if id.hasPrefix("spulen"), let s = Double(id.dropFirst("spulen".count)) { engine.skip(by: s) }
        }
    }

    // MARK: Bildschirmfoto

    func bildschirmfoto(maxBreite: Int?) async throws -> Bildschirmfoto {
        try await ansichtBild(BildWahl(maxBreite: maxBreite))
    }

    /// Bild des Fensters: in Punkten (Vorgabe) oder Pixeln, dann auf `wahl` verkleinert; dazu der Deep Link der Ansicht.
    /// Auf dem Hauptthread laufen nur das Zeichnen der Oberflaeche und das Greifen des Videopuffers; Wandeln, Mischen,
    /// Verkleinern und Kodieren (PNG oder JPEG) rechnet eine abgeloeste Aufgabe (Auftrag Engine 47, Build 12).
    func ansichtBild(_ wahl: BildWahl) async throws -> Bildschirmfoto {
        let beginn = ContinuousClock.now
        #if DEBUG || TESTBETRIEB
        FernsteuerungAnzeige.geteilt.bildGeholt()
        #endif
        // Die PIN steht auf dem Bildschirm; ein Bild davon wuerde sie an jeden mit Leserecht geben.
        if kopplungOffen() {
            throw SteuerFehler("kopplung_offen", "Waehrend einer offenen Kopplung gibt es kein Bildschirmfoto (die PIN waere zu sehen).", status: 409)
        }
        let cg: CGImage
        let punkte: CGSize
        let ziel: (Int, Int)
        #if os(macOS)
        guard let fenster = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let v = fenster.contentView else {
            throw SteuerFehler("kein_fenster", "Kein sichtbares Fenster.", status: 409)
        }
        punkte = v.bounds.size
        // Erst auf Punkte (ohne pixel), dann auf die gewuenschte Hoechstgroesse
        let voll = wahl.pixel ? max(1, fenster.backingScaleFactor) : 1
        ziel = wahl.zielgroesse(breite: Int((punkte.width * voll).rounded()), hoehe: Int((punkte.height * voll).rounded()))
        // Gleich in der Zielgroesse zeichnen (weniger Pixel auf dem Hauptthread als das Retina-Bild von
        // bitmapImageRepForCachingDisplay); die Groesse in Punkten sagt AppKit, wie es skaliert
        guard ziel.0 > 0, ziel.1 > 0,
              let roh = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ziel.0, pixelsHigh: ziel.1, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw SteuerFehler("intern", "Bild nicht erzeugbar.", status: 500) }
        let rep = roh.retagging(with: fenster.colorSpace ?? .sRGB) ?? roh
        rep.size = punkte
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let b = rep.cgImage else { throw SteuerFehler("intern", "Bild nicht erzeugbar.", status: 500) }
        cg = b
        #else
        guard let szene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let fenster = szene.windows.first(where: \.isKeyWindow) ?? szene.windows.first else {
            throw SteuerFehler("kein_fenster", "Kein Fenster (App im Hintergrund?).", status: 409)
        }
        punkte = fenster.bounds.size
        let voll = wahl.pixel ? szene.screen.scale : 1
        ziel = wahl.zielgroesse(breite: Int((punkte.width * voll).rounded()), hoehe: Int((punkte.height * voll).rounded()))
        let format = UIGraphicsImageRendererFormat()
        // Immer in der Aufloesung des Bildschirms zeichnen: so muss drawHierarchy auf dem Hauptthread nicht skalieren
        // (im tvOS-Simulator 70 statt 85 bis 95 ms); das Verkleinern auf die Zielgroesse macht die Rechnung daneben
        format.scale = szene.screen.scale
        format.opaque = true
        // Vorgabe des Bildschirms lassen (am 4K-Fernseher und im Simulator 16 Bit ExtendedSRGB): `.standard` sparte daneben
        // das Wandeln, kostete aber auf dem Hauptthread rund 15 ms mehr; im Simulator war waehrend der Wiedergabe dann fast
        // jedes Bild ein Haenger (5 bis 6 von 6 statt 1; Auftrag Engine 50, build/pruefung-53/messen-sim-*.log)
        let bild = UIGraphicsImageRenderer(bounds: fenster.bounds, format: format).image { ctx in
            #if os(tvOS)
            // tvOS zeichnet den dunklen Hintergrund nicht mit (durchsichtig, weisse Schrift waere unsichtbar)
            UIColor.black.setFill()
            ctx.fill(fenster.bounds)
            #endif
            fenster.drawHierarchy(in: fenster.bounds, afterScreenUpdates: false)
        }
        guard let b = bild.cgImage else { throw SteuerFehler("intern", "Bild nicht erzeugbar.", status: 500) }
        cg = b
        #endif
        let gezeichnet = ContinuousClock.now
        // Befund Apple TV 13: das zuletzt gezeigte Videobild an die Stelle setzen, an die die Ebene es legt
        var video: (puffer: GezeigterBildpuffer, rechteck: CGRect, hinweis: String)?
        let puffer = engine.gezeigterBildpuffer()
        let gegriffen = ContinuousClock.now
        if let p = puffer, let (m, _) = VideoLage.geteilt.messung() {
            let geo = p.geometrie
            let lage = VideoLage.lage(m, anzeige: CGSize(width: geo.anzeigeBreite, height: geo.anzeigeHoehe))
            video = (p, lage.video, "Videobild eingesetzt: zuletzt gezeigtes Bild (\(geo.kurz)) im berechneten Rechteck "
                + "\(Int(lage.video.width))x\(Int(lage.video.height)) @ \(Int(lage.video.minX)),\(Int(lage.video.minY)) Punkte; "
                + "Raender l\(lage.links) r\(lage.rechts) o\(lage.oben) u\(lage.unten). Zahlen in diagnose_lesen.geometrie.")
        }
        let link = ansichtLink(), schirm = bildschirm, schirmPixel = BildraenderPruefung.bildschirm()
        let ende = ContinuousClock.now
        let hauptthreadMs = Self.ms(ende - beginn)
        let teile = [("zeichnen", gezeichnet - beginn), ("videopuffer", gegriffen - gezeichnet), ("rest", ende - gegriffen)]
        let auftrag = BildAuftrag(oberflaeche: cg, video: video?.puffer, rechteck: video?.rechteck, punkte: punkte, breite: ziel.0, hoehe: ziel.1,
                                  jpeg: wahl.jpeg, qualitaet: wahl.jpegQualitaet)
        let e = try await Task.detached(priority: .userInitiated) { try auftrag.rechne() }.value
        var f = Bildschirmfoto(png: e.daten, breite: e.breite, hoehe: e.hoehe,
                               hinweis: e.mitVideo ? video?.hinweis : "Videobild fehlt (kein gezeigtes Bild oder keine Videoebene); Zahlen in diagnose_lesen.")
        f.mime = wahl.jpeg ? "image/jpeg" : "image/png"
        f.link = link
        f.bildschirm = schirm
        f.bildschirmPixel = schirmPixel
        f.skala = punkte.width > 0 ? (Double(f.breite) / Double(punkte.width) * 1000).rounded() / 1000 : nil
        f.hauptthreadMs = hauptthreadMs
        f.teile = Self.teileText(teile) + "; " + Self.teileText(e.teile)
            + "; quelle \(cg.width)x\(cg.height) \(cg.bitsPerComponent) bit \(cg.colorSpace?.name.map { $0 as String } ?? "-")"
        f.dauerMs = Self.ms(seit: beginn)
        return f
    }

    nonisolated static func ms(seit beginn: ContinuousClock.Instant) -> Double { ms(ContinuousClock.now - beginn) }

    nonisolated static func teileText(_ t: [(String, Duration)]) -> String {
        t.map { "\($0.0) \(String(format: "%.1f", ms($0.1)))" }.joined(separator: ", ")
    }

    nonisolated static func ms(_ dauer: Duration) -> Double {
        let d = dauer.components
        return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    }

    /// Die Rechnung fuer ein Bild ausserhalb des Hauptthreads: Videobild wandeln, unter die Oberflaeche mischen, auf die
    /// Zielgroesse bringen (ein Durchgang) und kodieren. CGImage und Pixelpuffer werden nur gelesen.
    struct BildAuftrag: @unchecked Sendable {
        var oberflaeche: CGImage
        var video: GezeigterBildpuffer?
        /// Videorechteck in Punkten, Ursprung oben links
        var rechteck: CGRect?
        var punkte: CGSize
        var breite: Int
        var hoehe: Int
        var jpeg: Bool
        var qualitaet: Double

        func rechne() throws -> (daten: Data, breite: Int, hoehe: Int, mitVideo: Bool, teile: [(String, Duration)]) {
            var cg = oberflaeche
            var mitVideo = false
            let uhr = ContinuousClock(), t0 = uhr.now
            let videobild = video.flatMap { PlaybackEngine.videobild(aus: $0) }
            let t1 = uhr.now
            let r = rechteck ?? .zero
            let mischen = videobild != nil && punkte.width > 0 && punkte.height > 0 && r.width > 0 && r.height > 0
            // 16 Bit (Bildschirm mit grossem Farbraum): erst im eigenen Format auf die Zielgroesse, dann wandelt der
            // naechste Schritt nur noch die kleinen Pixel (sonst rund 60 ms fuer 3840x2160 im Simulator)
            var verkleinert = false
            if cg.bitsPerComponent == 16, breite < cg.width, let raum = cg.colorSpace,
               let klein = CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 16, bytesPerRow: 0, space: raum,
                                     bitmapInfo: cg.bitmapInfo.rawValue) {
                klein.interpolationQuality = .medium
                klein.draw(cg, in: CGRect(x: 0, y: 0, width: breite, height: hoehe))
                if let k = klein.makeImage() { cg = k; verkleinert = true }
            }
            let t1a = uhr.now
            if mischen || breite != cg.width || hoehe != cg.height || verkleinert {
                guard let ctx = CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw SteuerFehler("intern", "Bild nicht erzeugbar.", status: 500) }
                let ganz = CGRect(x: 0, y: 0, width: breite, height: hoehe)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                ctx.fill(ganz)
                // JPEG ist das haeufige Bild (Cockpit): mittlere Guete reicht und rechnet schneller
                ctx.interpolationQuality = breite < cg.width && !jpeg ? .high : .medium
                ctx.draw(cg, in: ganz)
                if mischen, let videobild {
                    // Aufhellend gemischt (je Kanal das Hellere): die Oberflaeche bleibt ueber dem Video lesbar und Schwarz
                    // ausserhalb des Rechtecks schwarz. CGContext zaehlt von unten
                    let sx = CGFloat(breite) / punkte.width, sy = CGFloat(hoehe) / punkte.height
                    ctx.setBlendMode(.lighten)
                    ctx.interpolationQuality = .medium
                    ctx.draw(videobild, in: CGRect(x: r.minX * sx, y: CGFloat(hoehe) - r.maxY * sy, width: r.width * sx, height: r.height * sy))
                    mitVideo = true
                }
                guard let k = ctx.makeImage() else { throw SteuerFehler("intern", "Bild nicht erzeugbar.", status: 500) }
                cg = k
            }
            let t2 = uhr.now
            let daten = NSMutableData()
            guard let ziel = CGImageDestinationCreateWithData(daten, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil) else {
                throw SteuerFehler("intern", "Bild nicht kodierbar.", status: 500)
            }
            let optionen = jpeg ? [kCGImageDestinationLossyCompressionQuality: qualitaet] as CFDictionary : nil
            CGImageDestinationAddImage(ziel, cg, optionen)
            guard CGImageDestinationFinalize(ziel) else { throw SteuerFehler("intern", "Bild nicht kodierbar.", status: 500) }
            return (daten as Data, cg.width, cg.height, mitVideo, [("wandeln", t1 - t0), ("verkleinern16", t1a - t1), ("skalieren", t2 - t1a), ("kodieren", uhr.now - t2)])
        }
    }

    // MARK: Suche und Server

    func suche(_ text: String, grenze: Int) async throws -> [Treffer] {
        sitzung.ladeLokaleDateien()
        let passt: (String) -> Bool = { text.isEmpty || $0.localizedCaseInsensitiveContains(text) }
        var t: [Treffer] = sitzung.lokaleDateien.filter { passt($0.lastPathComponent) }
            .map { Treffer(art: "datei", name: $0.lastPathComponent, adresse: $0.path) }
        t += sitzung.zuletzt.filter { passt($0.absoluteString) }
            .map { Treffer(art: "zuletzt", name: $0.isFileURL ? $0.lastPathComponent : $0.absoluteString, adresse: $0.isFileURL ? $0.path : $0.absoluteString) }
        if t.count < grenze {
            let f = oberflaeche.freigabe
            t += ((try? await server.suche(text, grenze: grenze - t.count)) ?? []).filter { $0.titelId.map(f.sichtbar) ?? true }
        }
        return Array(t.prefix(grenze))
    }

    func serverListe() async -> [ServerEintrag] {
        server.starteSuche()
        // Geparkte Server einmal proben (Ampel), parallel zum Warten auf Bonjour
        async let probe: Void = oberflaeche.serverWahl.pruefe(server)
        if server.gefunden.isEmpty { try? await Task.sleep(for: .seconds(2)) }
        await probe
        return server.liste.map { e in
            var x = e
            if let g = server.gekoppelter(e.adresse), e.gekoppelt {
                x.ampel = oberflaeche.serverWahl.ampel(g, server: server, waechter: oberflaeche.verbindung).rawValue
            }
            return x
        }
    }

    func serverVerbinden(adresse: String, fingerabdruck: String?) async throws -> ServerEintrag {
        // Schon gekoppelt (geparkt): `verbinden` schaltet um; dann wie server_umschalten die Mediathek neu laden
        let vorher = server.schluessel, warGekoppelt = server.gekoppelt
        let e = try await server.verbinden(adresse: adresse, fingerabdruck: fingerabdruck)
        if server.gekoppelt, warGekoppelt, server.schluessel != vorher {
            if sitzung.spielt { sitzung.schliessen(engine: engine) }
            await oberflaeche.serverGewechselt(server)
        }
        return e
    }

    func serverKoppeln(code: String?) async throws -> JSONWert {
        try await server.koppeln(code: code, geraet: geraet())
    }

    func serverTrennen() async throws { server.trennen() }

    func serverUmschalten(adresse: String) async throws -> ServerEintrag {
        // Eine laufende Wiedergabe endet (ihr Stand geht noch an den alten Server); erst pruefen, ob es das Ziel gibt
        guard server.gekoppelter(adresse) != nil else {
            throw SteuerFehler("nicht_gefunden", "Kein weiterer gekoppelter Server mit dieser Adresse oder Kennung.", status: 404)
        }
        if server.gekoppelter(adresse)?.schluessel != server.schluessel, sitzung.spielt { sitzung.schliessen(engine: engine) }
        let war = server.schluessel
        let e = try server.umschalten(adresse: adresse)
        if e.schluessel != war { await oberflaeche.serverGewechselt(server) }
        return server.liste.first { $0.adresse == e.adresse }
            ?? ServerEintrag(name: e.name, adresse: e.adresse, herkunft: "eingetragen", verbunden: true, gekoppelt: true,
                             serverId: e.serverID, schluessel: e.schluessel)
    }

    func serverEntfernenVorschau(_ kennung: String) async throws -> JSONWert {
        let kennung = kennung.isEmpty ? server.schluessel ?? "" : kennung
        let k = server.gekoppelter(kennung)?.schluessel ?? kennung
        let v = try server.entfernenVorschau(kennung, ausstehend: melder?.ausstehend(k) ?? 0)
        return ServerFassadeText.vorschau(v)
    }

    // MARK: Einstellungen

    func einstellungen() -> [Einstellung] {
        [Einstellung(name: "app.autoplay", wert: .bool(einstellung.autoplay), typ: "boolean", beschreibung: "Nach dem Oeffnen sofort abspielen"),
         Einstellung(name: "app.naechste_folge", wert: .bool(einstellung.naechsteFolge), typ: "boolean",
                     beschreibung: "Am Ende einer Folge nach 10 s die naechste derselben Staffel starten (Karte mit Abbrechen)"),
         Einstellung(name: "app.feedback_diagnose", wert: .bool(einstellung.feedbackDiagnose), typ: "boolean",
                     beschreibung: "Feedback & Support: Diagnose (letzte Minute der Wiedergabe, Versionen, Geraetemodell) als zweite Nachricht ans Ticket"),
         Einstellung(name: "app.spulschritt", wert: .ganz(einstellung.spulschritt), typ: "integer", beschreibung: "Sekunden fuer kleine Spulschritte (1 bis 120)"),
         Einstellung(name: "app.audiosprache", wert: .text(einstellung.audiosprache), typ: "string",
                     beschreibung: "Bevorzugte Tonsprache als ISO 639-2/B (ger, eng …; de, deu, en-US werden umgesetzt), leer = Systemsprache (jetzt \(AppEinstellungen.systemsprache().nilWennLeer ?? "keine"))"),
         Einstellung(name: "app.untertitelsprache", wert: .text(einstellung.untertitelsprache), typ: "string",
                     beschreibung: "Untertitel als ISO 639-2/B, leer = aus (nur erzwungene), system = Systemsprache, wenn der Ton anders ist"),
         Einstellung(name: "app.startseite", wert: .text(einstellung.startseite), typ: "string",
                     beschreibung: "Mediathek beim Start: weiterschauen (alles mit der Reihe Weiterschauen), filme, serien"),
         Einstellung(name: "app.diagnose", wert: .bool(einstellung.diagnose), typ: "boolean",
                     beschreibung: "Technische Angaben in der Wiedergabe einblenden und ins Log schreiben (wie -diagnose)"),
         ] + tonPCMEinstellung(nurSichtbar: true) + tonAusEinstellung() + [
         Einstellung(name: "app.bildrate_anpassen", wert: .bool(einstellung.bildrateAnpassen), typ: "boolean",
                     beschreibung: "Bildrate anpassen: Anzeige waehrend der Wiedergabe auf ein Vielfaches der Inhaltsrate (tvOS Anzeigekriterien, Mac/iPad ProMotion); Stand in diagnose_lesen unter bildrate_anpassen"),
         ] + anzeigeUmschaltenEinstellung() + [
         Einstellung(name: "app.glaettung", wert: .text(einstellung.glaettung), typ: "string",
                     beschreibung: "Bewegungsglaettung: automatisch (Standard), aus, niedrigeLatenz, hoheQualitaet; aendern mit glaettung_setzen",
                     aenderbar: false),
         Einstellung(name: "app.altersfreigabe", wert: oberflaeche.freigabe.stufe.map { .ganz($0) } ?? .null, typ: "integer",
                     beschreibung: "Hoechste FSK-Stufe (0, 6, 12, 16, 18), null = aus; aendern nur mit PIN ueber altersfreigabe_setzen", aenderbar: false),
         Einstellung(name: "app.altersfreigabe_ohne_fsk", wert: .bool(oberflaeche.freigabe.ohneFSKZeigen), typ: "boolean",
                     beschreibung: "Titel ohne bekannte FSK bei aktiver Altersfreigabe zeigen; aendern mit altersfreigabe_setzen", aenderbar: false),
         ] + UntertitelStilWerte.felder.map { f in
            Einstellung(name: "app.untertitel_\(f)", wert: einstellung.untertitelStil.json(f), typ: ["groesse", "bildgroesse"].contains(f) ? "number" : "string",
                        beschreibung: Self.untertitelBeschreibung[f]! + "; system = Apple-Einstellung fuer Untertitel (jetzt \(SystemUntertitel.geteilt.werte.json(f).jsonText()))")
         } + [
         Einstellung(name: "app.url_schema", wert: .text(Produkt.urlSchema), typ: "string",
                     beschreibung: "Schema der Deep Links (link_oeffnen, Link in ansicht_bild, Top Shelf): <schema>://titel/<titel_id> …", aenderbar: false)]
            + diensteEinstellungen()
    }

    /// Dolby Digital selbst dekodieren: wie in der App nur mit Diagnose oder wenn eingeschaltet sichtbar (setzen geht immer)
    private func tonPCMEinstellung(nurSichtbar: Bool) -> [Einstellung] {
        guard !nurSichtbar || einstellung.diagnose || einstellung.tonSelbstDekodieren else { return [] }
        return [Einstellung(name: "app.ton_pcm", wert: .bool(einstellung.tonSelbstDekodieren), typ: "boolean",
                            beschreibung: "Dolby Digital (AC-3, E-AC-3) in der Engine dekodieren und fertigen Ton (LPCM) ausgeben statt der Dolby-Rahmen; zum Hoervergleich, gilt ab dem naechsten Oeffnen (wie -ton-pcm). Sichtbar mit app.diagnose oder wenn an")]
    }

    /// Testbetrieb ohne Ton (Auftrag Engine 23, Punkt 2): nur Debug und Release-Test; nicht gespeichert, gilt bis zum
    /// Ende der App (ein Release-Test, der fuer den Alltag bleibt, startet wieder mit Ton)
    private func tonAusEinstellung() -> [Einstellung] {
        #if DEBUG || TESTBETRIEB
        return [Einstellung(name: "app.ton_aus", wert: .bool(engine.tonAusTestbetrieb), typ: "boolean",
                            beschreibung: "Testbetrieb ohne Ton: kein Audio-Renderer, keine AudioQueue, kein Zugriff aufs Tonsystem; das Bild laeuft an der Uhr des Synchronizers (fuer Messlaeufe auf einem Geraet mit kaputtem Tonsystem). Gilt sofort (setzt an der Stelle neu auf) und bis zum Ende der App, wie -ton aus; nur Debug und Release-Test")]
        #else
        return []
        #endif
    }

    /// Block `ton_aus` fuer diagnose_lesen: Testbetrieb ohne Ton und woher er kommt
    func tonAusStand() -> JSONWert {
        let quelle: String
        if !engine.tonAusTestbetrieb { quelle = "aus" }
        else if let q = tonAusQuelle { quelle = q }
        else if Startargumente.tonAus { quelle = "startargument" }
        else { quelle = "umgebung" }
        var o: [String: JSONWert] = ["testbetrieb": .bool(engine.tonAusTestbetrieb), "quelle": .text(quelle)]
        if engine.tonAusTestbetrieb { o["text"] = .text(PlaybackEngine.tonAusTestbetriebText) }
        return .objekt(o)
    }

    /// Nur lesbar: Kanal und optionale Dienste (Schluessel stabil, Werte seit Cinevia 1.0 fest; docs/steuerung.md)
    private func diensteEinstellungen() -> [Einstellung] {
        [
            Einstellung(name: "dienste.kanal", wert: .text(GemeinsameBestandteile.kanalName), typ: "string",
                        beschreibung: "Vertriebskanal dieses Builds: appstore (iOS, tvOS, Mac App Store)", aenderbar: false),
            Einstellung(name: "dienste.feedback", wert: .bool(Dienste.feedbackVerfuegbar), typ: "boolean",
                        beschreibung: "Feedback & Support eingebaut (optionales Paket; in den App-Store-Zielen nicht)", aenderbar: false),
            Einstellung(name: "dienste.update", wert: .bool(false), typ: "boolean",
                        beschreibung: "Eigene Update-Pruefung: nie (Updates kommen ueber den App Store)", aenderbar: false),
            Einstellung(name: "dienste.update_ergebnis", wert: .text(""), typ: "string",
                        beschreibung: "Immer leer (keine eigene Update-Pruefung)", aenderbar: false),
            Einstellung(name: "dienste.feedback_anhang", wert: .text(dienste?.anhangErgebnis ?? ""), typ: "string",
                        beschreibung: "Diagnose-Anhang des letzten Feedbacks: gesendet, fehlgeschlagen, kein_ticket; leer = keiner", aenderbar: false),
            Einstellung(name: "dienste.lizenz", wert: .text("kauf_vorab"), typ: "string",
                        beschreibung: "Lizenz: Kauf vorab im App Store, kein In-App-Kauf, keine Lizenzpruefung", aenderbar: false),
        ]
    }

    func setzeEinstellung(_ name: String, wert: JSONWert) throws -> Einstellung {
        switch name {
        case "app.autoplay":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.autoplay = b
        case "app.naechste_folge":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.naechsteFolge = b
        case "app.feedback_diagnose":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.feedbackDiagnose = b
        case "app.spulschritt":
            guard let i = wert.ganz, (1...120).contains(i) else { throw SteuerFehler("ungueltige_anfrage", "\(name): 1 bis 120.", status: 400) }
            einstellung.spulschritt = i
        case "app.audiosprache":
            guard let s = wert.text, s.isEmpty || Sprache.kurz(s).count == 2, let b = s.isEmpty ? "" : Sprachcode.normalisiere(s) else {
                throw SteuerFehler("ungueltige_anfrage", "\(name): Sprachcode (de, deu, ger, en-US …) oder leer.", status: 400)
            }
            einstellung.audiosprache = b
        case "app.untertitelsprache":
            guard let s = wert.text else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist string.", status: 400) }
            if s.isEmpty || s == AppEinstellungen.systemUntertitel {
                einstellung.untertitelsprache = s
            } else if Sprache.kurz(s).count == 2, let b = Sprachcode.normalisiere(s) {
                einstellung.untertitelsprache = b
            } else {
                throw SteuerFehler("ungueltige_anfrage", "\(name): Sprachcode (ger, eng, de …), system oder leer.", status: 400)
            }
        case "app.startseite":
            guard let s = wert.text, AppEinstellungen.startseiten.contains(s) else {
                throw SteuerFehler("ungueltige_anfrage", "\(name): \(AppEinstellungen.startseiten.joined(separator: ", ")).", status: 400)
            }
            einstellung.startseite = s
        case "app.diagnose":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.diagnose = b
        case "app.ton_pcm":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.tonSelbstDekodieren = b
            return tonPCMEinstellung(nurSichtbar: false)[0]
        #if DEBUG || TESTBETRIEB
        case "app.ton_aus":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            engine.tonAusTestbetriebSetzen(b)
            tonAusQuelle = b ? "einstellung" : nil
            return tonAusEinstellung()[0]
        #endif
        case "app.bildrate_anpassen":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.bildrateAnpassen = b
        #if os(macOS)
        case "app.anzeige_umschalten":
            guard let b = wert.bool else { throw SteuerFehler("ungueltige_anfrage", "\(name) ist boolean.", status: 400) }
            einstellung.anzeigeUmschalten = b
        #endif
        case "app.glaettung":
            throw SteuerFehler("nur_per_werkzeug", "\(name) mit glaettung_setzen aendern.", status: 409)
        case "app.altersfreigabe", "app.altersfreigabe_ohne_fsk":
            throw SteuerFehler("nur_per_werkzeug", "\(name) mit altersfreigabe_setzen aendern (mit PIN).", status: 409)
        case _ where name.hasPrefix("app.untertitel_"):
            var w = einstellung.untertitelStil
            try w.setze(String(name.dropFirst("app.untertitel_".count)), wert)
            einstellung.untertitelStil = w
        case "app.url_schema":
            throw SteuerFehler("nur_lesen", "\(name) ist nur lesbar (Build-Einstellung PRODUKT_URL_SCHEMA).", status: 409)
        case _ where name.hasPrefix("dienste."):
            throw SteuerFehler("nur_lesen", "\(name) ist nur lesbar (Stand der eingebauten Dienste).", status: 409)
        default:
            throw SteuerFehler("nicht_gefunden", "Einstellung \(name) gibt es nicht; siehe einstellungen_lesen.", status: 404)
        }
        return einstellungen().first { $0.name == name }!
    }

    func zuletztLeeren() { sitzung.zuletzt = [] }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension String {
    var nilWennLeer: String? { isEmpty ? nil : self }
}
