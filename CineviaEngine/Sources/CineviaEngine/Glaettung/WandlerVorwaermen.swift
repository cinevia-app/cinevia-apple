import CoreMedia
import Foundation
import VideoToolbox

/// Konfiguration des Frame-Prozessors, wie `BildratenWandler` sie fuer eine Quelle einrichtet: Modus, Groesse, in der der
/// Prozessor rechnet (Arbeitsgroesse oder Quellgroesse), und Zahl der Zwischenbilder je Intervall.
///
/// Auftrag Engine 28, Punkt 2: die erste Einrichtung einer Groesse dauert, weil das System das Modell fuer sie uebersetzt
/// (Spike 7: Mac 0,85 s bei 1080p, Apple TV 1,44 s bei 720x576), danach Millisekunden, auch ueber Prozessstarts hinweg.
/// Die Probe waermt nur ihre Klassen (1280x720 und 1920x1080 mit 2 Zwischenbildern); eine SD-Quelle oder ein anderes
/// Seitenverhaeltnis ist beim ersten Start kalt. `vorwaermen` richtet die Sitzung einmal ein und beendet sie gleich,
/// sobald die Detailseite die Fassung kennt, damit der Start danach warm ist.
public struct WandlerKonfiguration: Hashable, Sendable, CustomStringConvertible {
    public var modus: Glaettung
    public var breite: Int
    public var hoehe: Int
    public var zwischenbilder: Int

    public var description: String { "\(modus.rawValue) \(breite)x\(hoehe) n=\(zwischenbilder)" }
}

extension BildratenWandler {
    /// Konfiguration fuer eine Quelle (wie im `init`); nil, wenn es keinen Wandler gaebe (Modus aus, ab 48 Bildern/s)
    public static func konfiguration(_ q: GlaettungsQuelle, modus: Glaettung, arbeitsgroesse: Bildklasse?,
                                     raster: Ausgaberaster = .geraet) -> WandlerKonfiguration? {
        guard modus != .aus, q.breite > 0, q.hoehe > 0, let dauer = try? ausgabeDauer(fuerQuellrate: q.fps, raster: raster) else { return nil }
        let mass = arbeitsgroesse.flatMap { arbeitsmass(breite: q.breite, hoehe: q.hoehe, klasse: $0) }
        let (w, h) = mass ?? (q.breite, q.hoehe)
        let n = modus == .niedrigeLatenz ? zwischenbilderJeIntervall(quellrate: q.fps ?? 24, ausgabeDauer: dauer.seconds) : 0
        return WandlerKonfiguration(modus: modus, breite: w, hoehe: h, zwischenbilder: n)
    }

    /// Prozessor-Sitzung fuer die Konfiguration einrichten und gleich beenden (ohne Aufruf, ohne Decoder). Dauer in s.
    /// Blockiert; nur abseits des Hauptthreads aufrufen.
    public static func vorwaermen(_ k: WandlerKonfiguration) throws -> Double {
        let t0 = ProcessInfo.processInfo.systemUptime
        #if !targetEnvironment(simulator)
        // Ohne Aufruf darf die Sitzung gleich enden (wie in der Faehigkeitsprobe); der Absturz in VideoToolbox kam nur
        // unmittelbar nach dem Completion-Handler eines Aufrufs (Spike 7)
        switch k.modus {
        case .aus:
            throw GlaettungFehler.konfiguration("Modus aus")
        case .niedrigeLatenz:
            guard #available(macOS 26, iOS 26, tvOS 26, *) else { throw GlaettungFehler.nichtVerfuegbar("braucht macOS/iOS/tvOS 26") }
            guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { throw GlaettungFehler.nichtVerfuegbar("isSupported=false") }
            guard k.breite * k.hoehe <= 2_073_600,
                  let c = VTLowLatencyFrameInterpolationConfiguration(frameWidth: k.breite, frameHeight: k.hoehe,
                                                                      numberOfInterpolatedFrames: k.zwischenbilder) else {
                throw GlaettungFehler.konfiguration("VTLowLatencyFrameInterpolationConfiguration \(k)")
            }
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw GlaettungFehler.prozessor("startSession: \(error)") }
            p.endSession()
        case .hoheQualitaet:
            #if os(macOS) || os(iOS)
            guard #available(macOS 15.4, iOS 26, *) else { throw GlaettungFehler.nichtVerfuegbar("braucht macOS 15.4 / iOS 26") }
            guard VTFrameRateConversionConfiguration.isSupported,
                  let c = VTFrameRateConversionConfiguration(frameWidth: k.breite, frameHeight: k.hoehe, usePrecomputedFlow: false,
                                                             qualityPrioritization: .normal, revision: .revision1) else {
                throw GlaettungFehler.konfiguration("VTFrameRateConversionConfiguration \(k)")
            }
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: c) } catch { throw GlaettungFehler.prozessor("startSession: \(error)") }
            p.endSession()
            #else
            throw GlaettungFehler.nichtVerfuegbar("hoheQualitaet gibt es nicht auf tvOS")
            #endif
        }
        #else
        throw GlaettungFehler.nichtVerfuegbar("Frame-Prozessor gibt es nicht im Simulator")
        #endif
        return ProcessInfo.processInfo.systemUptime - t0
    }
}
