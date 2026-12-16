import FilmhortProtokoll
import Foundation

/// Setzt Meldungen des Servers (Code und Werte, protokoll/meldungen.md) in eine Vorlage ein. Die Vorlagen liefert der
/// Aufrufer (die App: String Catalog Meldungen.xcstrings in ihrer Sprache). Teilmeldungen (`name_code`, `name_werte`)
/// werden zuerst uebersetzt; ohne Vorlage fuer einen Code bleibt der Text des Servers.
public struct MeldungsText: Sendable {
    public let vorlage: @Sendable (String) -> String?

    public init(vorlage: @escaping @Sendable (String) -> String?) {
        self.vorlage = vorlage
    }

    /// `vertrauen`: Pruefliste und gleiche Filme; der Server haengt das Vertrauen (Prozent aus den Werten) an den Text,
    /// die App mit der Vorlage `zusatz.vertrauen`.
    public func text(_ code: String?, _ werte: [String: JSONWert]?, sonst: String, vertrauen: Bool = false) -> String {
        guard let code, let v = vorlage(code) else { return sonst }
        var t = einsetzen(v, werte ?? [:])
        if vertrauen, let p = werte?["vertrauen"], let z = vorlage("zusatz.vertrauen") {
            t += einsetzen(z, ["vertrauen": p])
        }
        return t
    }

    public func text(_ m: Meldung) -> String { text(m.code, m.werte, sonst: m.text) }

    public func einsetzen(_ vorlage: String, _ werte: [String: JSONWert]) -> String {
        var r = "", name = "", inName = false
        for z in vorlage {
            if z == "{" { inName = true; name = ""; continue }
            if z == "}", inName {
                inName = false
                if case .text(let c)? = werte[name + "_code"] {
                    var w: [String: JSONWert] = [:]
                    if case .objekt(let o)? = werte[name + "_werte"] { w = o }
                    r += text(c, w, sonst: werte[name].map(Self.schreibe) ?? c)
                } else {
                    r += werte[name].map(Self.schreibe) ?? "{\(name)}"
                }
                continue
            }
            if inName { name.append(z) } else { r.append(z) }
        }
        if inName { r += "{" + name }
        return r
    }

    /// Werte wie der Server: Listen mit ", ", Zahlen ohne unnoetige Nachkommastellen (hoechstens drei)
    public static func schreibe(_ w: JSONWert) -> String {
        switch w {
        case .null, .objekt: ""
        case .bool(let b): b ? "true" : "false"
        case .ganz(let i): String(i)
        case .zahl(let d):
            if d == d.rounded(), abs(d) < 1e15 { String(Int(d)) }
            else { String(format: "%.3f", d).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) }
        case .text(let s): s
        case .liste(let l): l.map(schreibe).joined(separator: ", ")
        }
    }
}
