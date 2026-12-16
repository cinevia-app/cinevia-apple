import FilmhortSteuerung
import CineviaEngine
import FilmhortProtokoll
import Foundation
import SwiftUI

// Diagnose-Anhang fuer Feedback & Support (optionales Feedback-Paket, Schalter JKS_FEEDBACK): die letzte Minute der Wiedergabe (60 DIAGNOSE-Zeilen, eine je
// Sekunde), Anzeigemodus, Server-Version und -Stand, Geraetemodell, App-Version. Ohne Zugangsdaten, ohne Namen von
// Geraet, Server oder Nutzer, Pfade nur mit dem letzten Teil.
//
// Das Kit (0.31.0) kennt keinen Anhang: Der Text geht nach dem Senden als zweite Nachricht an dasselbe Ticket
// (`FeedbackStore.reply`), sichtbar im Verlauf des Formulars. Haekchen "Diagnose anhaengen" (Standard an,
// Einstellung app.feedback_diagnose) und Vorschau stehen unter dem Formular.

/// Ringpuffer der letzten DIAGNOSE-Zeilen (waehrend einer Wiedergabe eine je Sekunde, auch ohne -diagnose). Kurzform
/// (Zeit, Zustand, Rate, Vorsprung, Bilder/Ton gesendet und verworfen, Warteschlangen, Puffern, Aussetzer, Fehler), damit
/// 60 Zeilen in eine Nachricht passen (10 000 Zeichen); der letzte volle Stand (JSON wie -diagnose) kommt einmal dazu.
@MainActor
final class DiagnoseProtokoll {
    static let geteilt = DiagnoseProtokoll()
    static let anzahl = 60

    private(set) var zeilen: [String] = []
    /// Letzter voller Stand, bereinigt erst beim Lesen (vorher jede Sekunde auf dem Hauptthread, Lauf AL)
    var letzterVoll: String? { letzterVollRoh.map { Datenschutz.bereinige(String(decoding: $0, as: UTF8.self)) } }
    private var letzterVollRoh: Data?

    func aufnehmen(_ zeile: String) {
        zeilen.append(Datenschutz.bereinige(zeile))
        if zeilen.count > Self.anzahl { zeilen.removeFirst(zeilen.count - Self.anzahl) }
    }

    func aufnehmen(_ d: PlaybackDiagnostics) {
        Ruckelprotokoll.geteilt.arbeit("diagnose_protokoll") {
            aufnehmen(Self.kurz(d))
            letzterVollRoh = try? JSONEncoder().encode(d)
        }
    }

    /// "DIAGNOSE 12.3 playing r1 vor 4.0 bild 53/0 ton 140/0 warte 3/5 aussetzer 1 feeder: …"
    nonisolated static func kurz(_ d: PlaybackDiagnostics) -> String {
        var t = "DIAGNOSE \(String(format: "%.1f", d.time)) \(d.state) r\(String(format: "%g", d.rate))"
        if let a = d.ahead { t += " vor \(String(format: "%.1f", a))" }
        t += " bild \(d.videoEnqueued)/\(d.videoHidden) ton \(d.audioEnqueued)/\(d.audioDropped) warte \(d.videoQueued)/\(d.audioQueued)"
        if d.buffering { t += " puffert" }
        if d.stalls > 0 { t += " aussetzer \(d.stalls)" }
        if !d.readyForDisplay { t += " kein_bild" }
        if d.audioBroken + d.audioDuplicate > 0 { t += " ton_verworfen \(d.audioBroken)/\(d.audioDuplicate)" }
        if d.haenger > 0 { t += " haenger \(d.haenger)" }
        for (k, v) in [("bildfehler", d.videoRendererError), ("tonfehler", d.audioRendererError), ("feeder", d.feederFailure),
                       ("problem", d.videoProblem)] {
            if let v, !v.isEmpty { t += " \(k): \(v.prefix(160))" }
        }
        return t
    }

    /// Waehrend der Wiedergabe jede Sekunde den Zustand der Engine aufnehmen
    func mitschreiben(_ engine: PlaybackEngine) async {
        while !Task.isCancelled, engine.state == .playing || engine.isBuffering, !Ruckelprotokoll.aus("protokoll") {
            aufnehmen(await engine.diagnostics())
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// Entfernt, was nicht in ein Ticket gehoert: Tokens, Schluessel, Nutzer- und Geraetenamen in Pfaden
enum Datenschutz {
    /// Werte, die nie im Text stehen duerfen (Tokens der laufenden Sitzung), setzt die App beim Start
    nonisolated(unsafe) static var geheim: [String] = []

    static func bereinige(_ s: String) -> String {
        var t = s
        for g in geheim where g.count >= 4 { t = t.replacingOccurrences(of: g, with: "…") }
        let regeln: [(String, String)] = [
            // Authorization-Kopf und Token in Adressen
            (#"(?i)bearer\s+[^\s"',]+"#, "Bearer …"),
            (#"(?i)(token|access_token|schluessel|key|passwort|password|pin)(["']?\s*[=:]\s*["']?)[^\s"'&,}]+"#, "$1$2…"),
            // Absolute Pfade (auch mit Leerzeichen, bis zum Ende der Zeichenkette): nur der letzte Teil, Nutzer- und
            // Ordnernamen bleiben draussen
            (#"file://[^"'\n]*/([^/"'\n]+)"#, "file://…/$1"),
            (#"(?<![A-Za-z0-9:/.])/(?:Users|home|private|var|Volumes|mnt|media|srv|data|tmp)/[^"'\n]*/([^/"'\n]+)"#, "…/$1"),
            // Lange Zufallsfolgen (Tokens ohne Bezeichnung)
            (#"\b[A-Za-z0-9_\-]{32,}\b"#, "…"),
        ]
        for (muster, ersatz) in regeln {
            t = t.replacingOccurrences(of: muster, with: ersatz, options: .regularExpression)
        }
        return t
    }
}

/// Text des Anhangs
@MainActor
enum DiagnoseAnhang {
    /// Hoechstlaenge (das Ticket nimmt 10 000 Zeichen je Nachricht); zu lang: die aeltesten DIAGNOSE-Zeilen fallen weg
    static let hoechstens = 9_800

    static func erstellen(engine: PlaybackEngine, server: ServerVerbindung) async -> String {
        Datenschutz.geheim = [server.token, Startargumente.wert("-server-token"), Startargumente.wert("-steuerung-token")].compactMap { $0 }
        var kopf: [String] = ["Diagnose (automatisch angehängt)", ""]
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        kopf.append("App: \(version) (\(build)), Kanal \(GemeinsameBestandteile.kanalName)")
        kopf.append("Gerät: \(Geraetemodell.modell), \(Geraetemodell.system)")
        kopf.append("Server: \(await serverStand(server))")
        // Deprecation-Kopf des Servers (alte Namen): sollte 0 sein, die App schickt die neuen
        let veraltet = VeraltetZaehler.geteilt.stand
        if !veraltet.isEmpty {
            kopf.append("Deprecation: " + veraltet.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.anzahl)×" }.joined(separator: ", "))
        }
        if let a = try? JSONEncoder().encode(Anzeigemodus.geteilt.stand()) {
            kopf.append("Anzeigemodus: " + String(decoding: a, as: UTF8.self))
        }
        kopf.append("Wiedergabe: \(engine.state), \(Int(engine.currentTime)) von \(Int(engine.duration)) s")
        var zeilen = DiagnoseProtokoll.geteilt.zeilen
        if let v = DiagnoseProtokoll.geteilt.letzterVoll { kopf.append("Letzter voller Stand: " + v) }
        kopf.append("")
        kopf.append(zeilen.isEmpty ? "Keine DIAGNOSE-Zeilen (seit dem Start keine Wiedergabe)." : "Letzte \(zeilen.count) DIAGNOSE-Zeilen (eine je Sekunde):")
        var text = (kopf + zeilen).joined(separator: "\n")
        while text.count > hoechstens, !zeilen.isEmpty {
            zeilen.removeFirst()
            text = (kopf + ["(gekürzt)"] + zeilen).joined(separator: "\n")
        }
        return Datenschutz.bereinige(String(text.prefix(hoechstens)))
    }

    /// "filmhort-server 0.9.1, Protokoll 1.0.0, Erweiterungen hls_remux, …; gekoppelt, Rechte lesen, abspielen"
    static func serverStand(_ server: ServerVerbindung) async -> String {
        guard let client = server.client else { return "keiner eingetragen" }
        guard let antwort = try? await client.sende("GET", "/server"),
              let a = try? JSONDecoder().decode(ServerAuskunft.self, from: antwort.daten) else {
            return "nicht erreichbar" + (server.gekoppelt ? ", gekoppelt" : "")
        }
        var teile = ["\(a.software?.name ?? "Server") \(a.software?.version ?? "?")", "Protokoll \(a.protokollVersion)"]
        if !a.erweiterungen.isEmpty { teile.append("Erweiterungen \(a.erweiterungen.map(\.rawValue).joined(separator: ", "))") }
        teile.append(server.gekoppelt ? "gekoppelt" : "nicht gekoppelt")
        return teile.joined(separator: ", ")
    }
}

/// Modell und System ohne den Namen des Geraets ("Mac15,3, macOS 27.0")
enum Geraetemodell {
    static var modell: String {
        #if os(macOS)
        let schluessel = "hw.model"
        #else
        let schluessel = "hw.machine"
        #endif
        var groesse = 0
        sysctlbyname(schluessel, nil, &groesse, nil, 0)
        guard groesse > 0 else { return "?" }
        var puffer = [CChar](repeating: 0, count: groesse)
        sysctlbyname(schluessel, &puffer, &groesse, nil, 0)
        let roh = String(cString: puffer)
        #if targetEnvironment(simulator)
        return "Simulator (\(ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? roh))"
        #else
        return roh
        #endif
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        let name = "macOS"
        #elseif os(tvOS)
        let name = "tvOS"
        #else
        let name = "iOS"
        #endif
        return "\(name) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}

