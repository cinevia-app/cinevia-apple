import Foundation

/// Anfragegrenze des Servers (Server-Sitzung 17, docs/server.md "Anfragegrenze"): mehr als 20 Katalogabfragen je Sekunde
/// und Token (Spitze 60) beantwortet er mit `429 zu_viele_anfragen` und `Retry-After`. Die App wartet diese Zeit ab und
/// wiederholt hoechstens zweimal; danach gibt sie die Anfrage auf (Fehler wie sonst). Waehrend der Wartezeit warten
/// alle anderen Anfragen an denselben Server mit, statt die Grenze weiter zu treffen. Nie in einer Schleife: jede Anfrage
/// hat hoechstens drei Versuche, und eine Wartezeit ueber 30 s (PIN-Sperre 15 min, Kopplung) wird nicht abgewartet.
public actor Anfragegrenze {
    public static let geteilt = Anfragegrenze()
    /// Wiederholungen nach einem 429 (insgesamt also hoechstens drei Versuche)
    public static let hoechstensWiederholungen = 2
    /// Laengere Wartezeiten nicht abwarten (Sperren nach Fehlversuchen dauern Minuten)
    public static let laengstesWarten: Double = 30
    /// Ohne lesbares `Retry-After`
    public static let standardWarten: Double = 1
    /// Nach einem 429 so lange (Sekunden) im Takt: Anfragen an diesen Server mit `taktAbstand` Abstand statt im
    /// Buendel (Start der App, Nachschlagen mehrerer Titel; Auftrag Engine 11, Punkt 3)
    public static let taktDauer: Double = 10
    public static let taktAbstand: Double = 0.4
    private var taktBis: [String: Date] = [:]
    private var naechsterSlot: [String: Date] = [:]

    private var gesperrtBis: [String: Date] = [:]
    private var abweisungen = 0, aufgegeben = 0, gewartet = 0.0
    /// Anfragen je Muster ("GET /serien/{id}/folgen") seit dem Start und ihre Zeitpunkte der letzten Minute
    private var anfragen: [String: Int] = [:]
    private var juengste: [(zeit: Date, muster: String)] = []

    public struct Stand: Sendable, Codable, Equatable {
        /// 429 seit dem Start, davon ohne weiteren Versuch aufgegeben, und wie lange insgesamt gewartet wurde
        public var abweisungen: Int
        public var aufgegeben: Int
        public var gewartetSekunden: Double
        /// So lange warten Anfragen an diesen Server noch (Sekunden), 0 = frei
        public var gesperrtNochSekunden: Double
        /// Anfragen an den Server je Muster seit dem Start und in den letzten 60 s (Engine 10, Schritt 4)
        public var anfragen: [String: Int] = [:]
        public var anfragenMinute: [String: Int] = [:]
        /// Die letzten 40 Anfragen ("12:03:04.512 GET /listen/merkliste")
        public var verlauf: [String] = []
    }

    /// Vor jeder Anfrage an den Server (MediathekClient): zaehlen
    public func zaehle(_ methode: String, _ pfad: String) {
        let m = "\(methode) \(Self.muster(pfad))"
        anfragen[m, default: 0] += 1
        let jetzt = Date()
        juengste.append((jetzt, m))
        if juengste.count > 2000 || (juengste.first.map { jetzt.timeIntervalSince($0.zeit) > 60 } ?? false) {
            juengste.removeAll { jetzt.timeIntervalSince($0.zeit) > 60 }
        }
    }

    /// Pfad ohne Kennungen: Abschnitte wie tit-30, ser-n-akte-x, dat-29, auf-2 werden "{id}"
    public nonisolated static func muster(_ pfad: String) -> String {
        pfad.split(separator: "/", omittingEmptySubsequences: false).map { t in
            let s = String(t)
            guard let i = s.firstIndex(of: "-") else { return s }
            let laenge = s.distance(from: s.startIndex, to: i)
            guard (2...4).contains(laenge), s[s.startIndex..<i].allSatisfy({ $0.isLowercase }) else { return s }
            return "{id}"
        }.joined(separator: "/")
    }

    public func stand(server: String? = nil) -> Stand {
        let rest = server.flatMap { gesperrtBis[$0] }.map { max(0, $0.timeIntervalSinceNow) }
            ?? gesperrtBis.values.map { max(0, $0.timeIntervalSinceNow) }.max() ?? 0
        let jetzt = Date()
        var minute: [String: Int] = [:]
        for j in juengste where jetzt.timeIntervalSince(j.zeit) <= 60 { minute[j.muster, default: 0] += 1 }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let verlauf = juengste.suffix(40).map { "\(f.string(from: $0.zeit)) \($0.muster)" }
        return Stand(abweisungen: abweisungen, aufgegeben: aufgegeben, gewartetSekunden: (gewartet * 10).rounded() / 10,
                     gesperrtNochSekunden: (rest * 10).rounded() / 10, anfragen: anfragen, anfragenMinute: minute,
                     verlauf: Array(verlauf))
    }

    public func zuruecksetzen() {
        gesperrtBis = [:]
        taktBis = [:]; naechsterSlot = [:]
        abweisungen = 0; aufgegeben = 0; gewartet = 0
        anfragen = [:]; juengste = []
    }

    /// `Retry-After` als Sekunden (auch mit Nachkommastellen) oder HTTP-Datum; fehlt oder unlesbar: 1 s; nie negativ.
    public nonisolated static func warteSekunden(_ wert: String?, jetzt: Date = Date()) -> Double {
        guard let w = wert?.trimmingCharacters(in: .whitespaces), !w.isEmpty else { return standardWarten }
        if let s = Double(w.replacingOccurrences(of: ",", with: ".")), s.isFinite { return max(0, s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = f.date(from: w) { return max(0, d.timeIntervalSince(jetzt)) }
        return standardWarten
    }

    /// Vor jeder Anfrage: laeuft fuer diesen Server eine Wartezeit, bis zu ihrem Ende schlafen.
    public func warteFrei(_ server: String) async {
        if let bis = gesperrtBis[server] {
            let rest = bis.timeIntervalSinceNow
            if rest > 0 {
                gewartet += rest
                try? await Task.sleep(for: .milliseconds(Int(rest * 1000)))
            } else {
                gesperrtBis[server] = nil
            }
        }
        // Im Takt nach einem 429: jede Anfrage bekommt ihren Platz (der Actor vergibt ihn vor dem Schlafen)
        guard let t = taktBis[server], t > Date() else { taktBis[server] = nil; return }
        let jetzt = Date()
        let slot = max(jetzt, naechsterSlot[server] ?? jetzt)
        naechsterSlot[server] = slot.addingTimeInterval(Self.taktAbstand)
        let warten = slot.timeIntervalSince(jetzt)
        if warten > 0 {
            gewartet += warten
            try? await Task.sleep(for: .milliseconds(Int(warten * 1000)))
        }
    }

    /// Nach einem 429: ob ein weiterer Versuch lohnt (`versuch` zaehlt ab 0). Setzt die Wartezeit fuer alle Anfragen.
    public func abgewiesen(_ server: String, retryAfter: String?, versuch: Int) -> Bool {
        abweisungen += 1
        let s = Self.warteSekunden(retryAfter)
        guard versuch < Self.hoechstensWiederholungen, s <= Self.laengstesWarten else {
            aufgegeben += 1
            return false
        }
        // Mindestens eine Viertelsekunde, sonst traefe der naechste Versuch dieselbe volle Marke
        let bis = Date().addingTimeInterval(max(s, 0.25))
        if bis > gesperrtBis[server] ?? .distantPast { gesperrtBis[server] = bis }
        taktBis[server] = bis.addingTimeInterval(Self.taktDauer)
        if (naechsterSlot[server] ?? .distantPast) < bis { naechsterSlot[server] = bis }
        return true
    }

    /// Fuehrt `anfrage` aus und wiederholt sie nach einem 429 wie oben beschrieben. `anfrage` liefert Daten und Antwort;
    /// die letzte Antwort (auch ein 429) kommt zurueck, Fehler des Netzes gehen unveraendert durch.
    public static func ausfuehren(server: String, _ anfrage: @Sendable () async throws -> (Data, HTTPURLResponse?))
        async throws -> (Data, HTTPURLResponse?) {
        var versuch = 0
        while true {
            await geteilt.warteFrei(server)
            let (d, a) = try await anfrage()
            guard a?.statusCode == 429 else { return (d, a) }
            guard await geteilt.abgewiesen(server, retryAfter: a?.value(forHTTPHeaderField: "Retry-After"), versuch: versuch) else {
                return (d, a)
            }
            versuch += 1
        }
    }
}
