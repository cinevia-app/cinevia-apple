// Wire-compat for app build 18 and older (German names of stored data), remove after app build 18 is retired.
// The only place in the app where German names stay; scripts/language-check/allow.txt lists this file.
import CineviaControl
import Foundation

/// Settings (UserDefaults) that app build 18 and older stored under German names: moved once, at launch, to the
/// current English keys and values. Nothing is lost: a value under the new key wins, the old key is removed afterwards.
enum LegacyBuild18 {
    /// Marker: the move ran (version of this table).
    static let doneKey = "app.legacy_build18_migrated"
    /// 1: keys; 2: values of keys moved by 1 (smoothing, subtitle style, hints) and the stored JSON documents.
    static let version = 2

    /// Old key -> new key.
    static let keys: [String: String] = [
        "app.altersfreigabe": "app.age_rating",
        "app.altersfreigabe_ohne_fsk": "app.age_rating_without_fsk",
        "app.anzeige_umschalten": "app.display_toggle",
        "app.audiosprache": "app.audio_language",
        "app.bild_ausgleich": "app.frame_compensation",
        "app.bild_ausgleich_zuruecksetzen": "app.frame_compensation_reset",
        "app.bildraender": "app.frame_edges",
        "app.bildrate_anpassen": "app.frame_rate_adjust",
        "app.bildrate_anpassen.stand": "app.frame_rate_adjust.state",
        "app.eigene_auftraege": "app.own_jobs",
        "app.feedback_diagnose": "app.feedback_diagnostics",
        "app.fenster_rahmen": "app.window_frame",
        "app.glaettung": "app.smoothing",
        "app.glaettung.gewaehlt": "app.smoothing.selected",
        "app.glaettung.probe": "app.smoothing.probe",
        "app.glaettung.verbrauch": "app.smoothing.consumption",
        "app.glaettung.version": "app.smoothing.version",
        "app.hinweise_aus": "app.hints_off",
        "app.hls_abbild": "app.hls_disc_image",
        "app.kanal_fingerabdruck": "app.channel_fingerprint",
        "app.lebenslauf": "app.lifecycle",
        "app.messwerte": "app.metrics",
        "app.naechste_folge": "app.next_episode",
        "app.ruckelwaechter": "app.stutter_watchdog",
        "app.spulschritt": "app.seek_step",
        "app.startseite": "app.home",
        "app.ton_aus": "app.audio_off",
        "app.ton_pcm": "app.audio_pcm",
        "app.untertitel_bildgroesse": "app.subtitle_frame_size",
        "app.untertitel_farbe": "app.subtitle_color",
        "app.untertitel_groesse": "app.subtitle_size",
        "app.untertitel_hintergrund": "app.subtitle_background",
        "app.untertitel_position": "app.subtitle_position",
        "app.untertitelsprache": "app.subtitle_language",
        "app.url_schema": "app.url_scheme",
        "app.versatz": "app.offset",
        "app.wiederherstellung": "app.restore",
        "engine.hls.vermittler": "engine.hls.proxy",
        "engine.zeilensprung": "engine.interlacing",
        "fortschritt.ausstehend": "progress.pending",
        "server.altbestand_zugeordnet": "server.legacy_matched",
        "server.eingetragen": "server.registered",
        "server.neustart_abgesagt": "server.restart_canceled",
        "server.neustart_angekuendigt": "server.restart_announced",
        "server.weitere": "server.more",
        "steuerung.aktiv": "control.active",
        "steuerung.dienst": "control.service",
        "steuerung.geraet_id": "control.device_id",
        "steuerung.lan": "control.lan",
        "steuerung.port": "control.port"
    ]
    /// Old key prefix -> new key prefix (keys with an id at the end, e.g. the profile per server).
    static let prefixes: [(String, String)] = [("app.profil.", "app.profile."), ("steuerung.", "control.")]
    /// Values that changed with the key (new key -> old value -> new value).
    static let values: [String: [String: String]] = [
        "app.home": ["weiterschauen": "continue_watching", "filme": "movies", "serien": "series", "bibliothek": "library"],
        "app.smoothing": smoothing,
        "app.subtitle_background": ["keiner": "none", "halb": "half", "voll": "full"],
        "app.subtitle_position": ["unten": "bottom", "oben": "top"],
    ]
    /// Comma-separated lists whose elements changed (new key -> old element -> new element).
    static let listValues: [String: [String: String]] = [
        "app.hints_off": ["inhalt_anpassen": "content_adjust", "hdr_ausgabe": "hdr_output"],
    ]
    static let smoothing = CineviaControl.LegacyBuild18.smoothing

    static func migrateDefaults(_ d: UserDefaults = .standard) {
        guard d.integer(forKey: doneKey) < version else { return }
        for (old, value) in d.dictionaryRepresentation() {
            guard let new = keys[old] ?? prefixes.first(where: { old.hasPrefix($0.0) }).map({ $0.1 + old.dropFirst($0.0.count) }) else { continue }
            if d.object(forKey: new) == nil {
                if let s = value as? String, let n = values[new]?[s] { d.set(n, forKey: new) } else { d.set(value, forKey: new) }
            }
            d.removeObject(forKey: old)
        }
        // Values under the current keys (also where version 1 already moved the key but kept the old value)
        for (key, m) in values {
            if let s = d.string(forKey: key), let n = m[s] { d.set(n, forKey: key) }
        }
        for (key, m) in listValues {
            guard let s = d.string(forKey: key) else { continue }
            d.set(s.split(separator: ",").map { m[String($0)] ?? String($0) }.joined(separator: ","), forKey: key)
        }
        for (key, j) in CineviaControl.LegacyBuild18.documents {
            guard let data = d.data(forKey: key) else { continue }
            let n = j.migrate(data)
            if n != data { d.set(n, forKey: key) }
        }
        d.set(version, forKey: doneKey)
    }
}

extension LegacyBuild18 {
    /// The restore file (after `migrateCaches` moved it to Catalog/state.json): German keys and values of build 18.
    static func migrateRestoration(_ caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        let f = caches.appending(path: "Catalog").appending(path: "state.json")
        guard let d = try? Data(contentsOf: f) else { return }
        let n = CineviaControl.LegacyBuild18.restoration.migrate(d)
        if n != d { try? n.write(to: f, options: .atomic) }
    }
}

/// Cache folders and files that app build 18 and older wrote under German names (Library/Caches): moved once to the
/// current names, so the library, the restored playback and the posters are there right away after the update.
/// A folder or file that already exists under the new name wins; the old one is then left for the system to purge.
extension LegacyBuild18 {
    /// Old -> new, relative to Caches; in order (the catalog folder first, then the files inside it).
    static let cachePaths: [(String, String)] = [
        ("Katalog", "Catalog"), ("Catalog/zustand.json", "Catalog/state.json"), ("Catalog/antworten", "Catalog/responses"),
        ("Hintergrund", "Backdrop"), ("Kandidaten", "Candidates"), ("Karte", "Card"),
    ]

    static func migrateCaches(_ caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        LegacyPaths.move(in: caches, cachePaths)
        migrateRestoration(caches)
    }
}
