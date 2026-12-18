import Foundation

// Wire-compat for app build 18 and older (German names), remove after app build 18 is retired.
// The only place in CineviaControl where German names stay; scripts/language-check/allow.txt lists this file.

/// Names that app build 18 and older wrote or published, mapped to the current English names.
public enum LegacyBuild18 {
    /// Deep link hosts (`<schema>://titel/…`) -> current host.
    public static let viewLinkHosts = ["auswahl": "selection", "mediathek": "library", "einstellungen": "settings",
                                       "wiedergabe": "playback", "serie": "series", "titel": "title", "abspielen": "play"]
    /// Current query name of a deep link -> old query name.
    public static let viewLinkQuery = ["search": "suche", "file": "datei"]

    /// Roles of access grants stored in the keychain -> current role.
    static let roles = ["lesen": "read", "steuern": "control", "verwalten": "manage"]

    /// Keychain service suffixes and accounts of app build 18: age rating PIN, control access grants, TLS identity.
    static let keychainServiceSuffixes = [".age_rating": ".altersfreigabe", ".control": ".steuerung"]
    static let keychainAccounts = ["access_grants": "zugaenge"]

    /// Access grant list (account `access_grants`): keys of `AccessGrant`, German roles and origins.
    public static let accessGrants = LegacyJSON(
        keys: ["rolle": "role", "erstellt": "created", "ablauf": "expiry", "herkunft": "origin", "salz": "salt",
               "pruefsumme": "checksum"],
        values: ["role": roles, "origin": ["kopplung": "pairing", "eingetragen": "registered", "weiterer": "another",
                                           "kandidat": "candidate", "vorschaubild": "thumbnail"]])
    /// TLS identity of the control service (account `tls`): keys of `TLSIdentity.Material`.
    public static let tlsMaterial = LegacyJSON(
        keys: ["privat": "privateValue", "zertifikat": "certificate", "gueltigBis": "validUntil", "dnsNamen": "dnsNames",
               "ipAdressen": "ipAddresses"])

    /// Content of a keychain entry moved from its build 18 names, in the current format.
    public static func keychainContent(account: String, _ data: Data) -> Data {
        switch account {
        case "access_grants": accessGrants.migrate(data)
        case "tls": tlsMaterial.migrate(data)
        default: data
        }
    }

    /// Old names of a keychain entry, nil when they did not change.
    public static func keychain(service: String, account: String) -> (service: String, account: String)? {
        let s = keychainServiceSuffixes.first { service.hasSuffix($0.key) }
        let oldService = s.map { String(service.dropLast($0.key.count)) + $0.value } ?? service
        let oldAccount = keychainAccounts[account] ?? account
        return (oldService, oldAccount) == (service, account) ? nil : (oldService, oldAccount)
    }
}

/// Stored JSON of app build 18 (keychain, UserDefaults, files) with German keys and enum values: rewritten to the
/// current names before decoding. Lossless: a key that already exists under its new name wins, unknown keys and all
/// other values stay as they are, so an already migrated document comes back unchanged.
public struct LegacyJSON: Sendable {
    /// Old key -> new key, for every key of the stored types that changed.
    public var keys: [String: String]
    /// Old enum value -> new value, only for keys whose values are enum cases (new key -> (old value -> new value)).
    public var values: [String: [String: String]]
    /// Old prefix -> new prefix of text values, only under their key (new key -> (old prefix -> new prefix)), for values
    /// like `datei:<server>/<id>` or `titel:<id>`.
    public var prefixes: [String: [String: String]]

    public init(keys: [String: String], values: [String: [String: String]] = [:], prefixes: [String: [String: String]] = [:]) {
        self.keys = keys
        self.values = values
        self.prefixes = prefixes
    }

    /// Rewritten JSON, or the input unchanged when it is not JSON or nothing changed.
    public func migrate(_ data: Data) -> Data {
        guard let o = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return data }
        var changed = false
        let n = rewrite(o, key: nil, changed: &changed)
        guard changed, let d = try? JSONSerialization.data(withJSONObject: n, options: [.fragmentsAllowed]) else { return data }
        return d
    }

    /// Decodes the current format; the stored data is first rewritten from the build 18 names.
    public func decode<T: Decodable>(_ type: T.Type, from data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        try decoder.decode(type, from: migrate(data))
    }

    private func rewrite(_ o: Any, key: String?, changed: inout Bool) -> Any {
        if let d = o as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in d {
                guard let n = keys[k] else { out[k] = rewrite(v, key: k, changed: &changed); continue }
                changed = true
                if d[n] == nil { out[n] = rewrite(v, key: n, changed: &changed) }
            }
            return out
        }
        if let a = o as? [Any] { return a.map { rewrite($0, key: key, changed: &changed) } }
        if let s = o as? String, let key, let n = values[key]?[s] {
            changed = true
            return n
        }
        if let s = o as? String, let key, let p = prefixes[key]?.first(where: { s.hasPrefix($0.key) }) {
            changed = true
            return p.value + s.dropFirst(p.key.count)
        }
        return o
    }
}

/// Files and folders of app build 18 under German names: moved to the new names, in the given order. A path that
/// already exists under its new name wins (the old one stays untouched), a missing old path is skipped.
public enum LegacyPaths {
    @discardableResult
    public static func move(in base: URL, _ paths: [(String, String)]) -> [String] {
        let fm = FileManager.default
        var moved: [String] = []
        for (old, new) in paths {
            let a = base.appending(path: old), n = base.appending(path: new)
            guard fm.fileExists(atPath: a.path), !fm.fileExists(atPath: n.path) else { continue }
            if (try? fm.moveItem(at: a, to: n)) != nil { moved.append(new) }
        }
        return moved
    }
}

/// JSON documents that build 18 stored with German keys and values (UserDefaults data and the restore file),
/// rewritten in place to the current Codable names. Lossless: unknown keys and values stay, a key already present under
/// its new name wins.
extension LegacyBuild18 {
    public static let smoothing = ["automatisch": "automatic", "aus": "off", "niedrigeLatenz": "lowLatency",
                                   "hoheQualitaet": "highQuality"]
    public static let permissions = ["lesen": "read", "abspielen": "play", "steuern": "control", "pflegen": "maintain",
                              "verwalten": "manage"]
    /// `ServerConnection.Registered` (server.registered, server.more)
    public static let registered = LegacyJSON(
        keys: ["adresse": "address", "fingerabdruck": "fingerprint", "geraetID": "deviceID", "rechte": "permissions"],
        values: ["permissions": permissions])
    /// `Lifecycle.Event` (app.lifecycle)
    public static let lifecycle = LegacyJSON(
        keys: ["zeit": "time", "ereignis": "event", "wiedergabe": "playback", "schonerGesperrt": "screensaverBlocked",
               "fokusVorS": "focusAgoS", "vermutung": "presumedCause", "speicherMB": "memoryMB"])
    /// `Offset.Entry` (app.offset): the variant `datei:<server>/<id>` is `file:<server>/<id>`
    public static let offset = LegacyJSON(
        keys: ["fassung": "variant", "wert": "value", "tonMs": "audioMs", "untertitelMs": "subtitleMs"],
        prefixes: ["variant": ["datei:": "file:"]])
    /// `PowerConsumption` (app.smoothing.consumption)
    public static let consumption = LegacyJSON(
        keys: ["prozentJeMinute": "percentPerMinute", "minuten": "minutes", "vom": "asOf", "mit": "with",
               "ohne": "without"])
    /// `SmoothingProbeResult` (app.smoothing.probe)
    public static let smoothingProbe = LegacyJSON(
        keys: ["eintraege": "items", "modus": "mode", "klasse": "resolutionClass", "lauffaehig": "isRunnable",
               "echtzeit24": "realtime24", "msMittel": "msMean", "aufrufe": "calls", "fehler": "failure",
               "einrichtungMs": "setupDurationMs", "pixelformat": "pixelFormat", "zehnBit": "tenBit",
               "msBloecke": "msBlocks", "aufwaermAufrufe": "warmupCalls", "msSkalierung": "msScaling", "grund": "reason",
               "msLaufend": "msRunning", "msLaufendDatum": "msRunningDate", "msLaufendBoot": "msRunningBoot",
               "msLaufendGeprueft": "msRunningChecked", "msLaufendVerworfen": "msRunningDiscarded", "geraet": "device",
               "datum": "date", "dauerS": "durationS", "vollstaendig": "complete", "plattform": "platform"],
        values: ["mode": smoothing])
    /// `ProgressMessage` of the protocol (progress.pending), as build 18 sent it (v1 names)
    public static let progress = LegacyJSON(
        keys: ["dauer": "duration", "datei_id": "file_id", "gesehen": "watched", "geaendert_am": "changed_at"])
    /// `Restoration.Status` (Caches/Catalog/state.json)
    public static let restoration = LegacyJSON(
        keys: ["pfad": "path", "wiedergabe": "playback", "gespeichert": "saved", "mediathek": "library", "suche": "search",
               "jahrVon": "yearFrom", "jahrBis": "yearTo", "sortierung": "sort", "oben": "up", "bereich": "range",
               "titelID": "titleID", "dateiID": "fileID", "dauer": "duration"],
        values: ["path": ["mediathek": "library"], "filter": ["alle": "all", "filme": "movies", "serien": "series"],
                 "range": ["filme": "movies", "serien": "series", "bibliothek": "library", "suche": "search"],
                 "sort": ["jahr": "year", "-jahr": "-year", "hinzugefuegt": "added", "-hinzugefuegt": "-added",
                          "laufzeit": "runtime", "-laufzeit": "-runtime"]],
        prefixes: ["path": ["titel:": "title:", "serie:": "series:"]])

    public static let documents: [String: LegacyJSON] = [
        "server.registered": registered, "server.more": registered, "app.lifecycle": lifecycle, "app.offset": offset,
        "app.smoothing.consumption": consumption, "app.smoothing.probe": smoothingProbe, "progress.pending": progress,
    ]
}
