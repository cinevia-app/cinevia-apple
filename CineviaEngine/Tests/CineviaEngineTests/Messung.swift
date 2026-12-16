import Foundation
import Testing

/// Speicher-Messwerte (Fussabdruck, wann der Kernel freigegebene oder fluechtige IOSurfaces abgibt) gelten fuer den ganzen
/// Prozess. Swift Testing laesst andere Suiten parallel im selben Prozess laufen (`.serialized` gilt nur innerhalb einer
/// Suite); im Gesamtlauf belegen und geben sie gleichzeitig Speicher frei, die Deltas stimmen dann nicht mehr (Sitzung 37:
/// `freieFluechtigBelegteFest` einzeln -29,7 MB, zusammen mit "Speicher je Bereich" +43,6 MB; auf dem Runner seit fc17289
/// rot). Einzeln gestartet sind es Pruefungen; auf dem CI-Runner (Gesamtlauf) nur Messungen: die Abweichung steht im Log
/// als "MESSUNG ABWEICHUNG" und als bekanntes Problem, der Lauf bleibt gruen (Auftrag Engine 37, Punkt 1).
///
/// Umgebung: `FILMHORT_MESSTESTS=pruefen` prueft immer, `=protokollieren` nie; ohne die Variable wird auf dem
/// GitLab-Runner (`GITLAB_CI` gesetzt) nur protokolliert, sonst geprueft. Das CI-Skript bleibt unveraendert.
enum Messung {
    static let nurProtokollieren: Bool = {
        let env = ProcessInfo.processInfo.environment
        switch env["FILMHORT_MESSTESTS"] {
        case "pruefen": return false
        case "protokollieren": return true
        default: return env["GITLAB_CI"] != nil
        }
    }()

    /// macOS, Rechner, Speicher und Speicherdruck: damit eine Abweichung im Log zuzuordnen ist.
    static var umgebung: String {
        let p = ProcessInfo.processInfo
        var modell = [CChar](repeating: 0, count: 64), laenge = 64
        sysctlbyname("hw.model", &modell, &laenge, nil, 0)
        var druck: Int32 = 0, l2 = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &druck, &l2, nil, 0)
        return String(format: "%@, %@, %.0f GB, Speicherdruck %d", p.operatingSystemVersionString,
                      String(decoding: modell.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), Double(p.physicalMemory) / 1_073_741_824, druck)
    }

    /// Wie `#expect(bedingung, text)`; im Protokollmodus wird eine Abweichung nur gemeldet.
    static func pruefen(_ bedingung: Bool, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard nurProtokollieren else {
            #expect(bedingung, Comment(rawValue: text), sourceLocation: sourceLocation)
            return
        }
        print("MESSUNG \(bedingung ? "ok" : "ABWEICHUNG (nur protokolliert)"): \(text) [\(umgebung)]")
        withKnownIssue("Speicher-Messung auf dem Runner, nur protokolliert", isIntermittent: true) {
            #expect(bedingung, Comment(rawValue: text), sourceLocation: sourceLocation)
        }
    }
}
