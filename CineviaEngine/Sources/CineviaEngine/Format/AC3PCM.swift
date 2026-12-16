import AudioToolbox
import CoreMedia
import Foundation

/// AC-3/E-AC-3 in der Engine dekodieren (AudioToolbox, AudioConverter) und dem Renderer LPCM geben, statt ihm die
/// komprimierten Rahmen zu ueberlassen (Spike AC-3, Knacken am Apple TV). Vergleichsweg fuer das Geraet: knackt es mit
/// LPCM nicht mehr, liegt die Ursache im komprimierten Weg des Renderers (Dekodieren je Puffer, Weitergabe an den
/// Receiver), nicht in den Zeitstempeln oder der Regelung der Engine.
///
/// Ein- und ausschalten: `AC3PCM.aktiv` (App-Startargument `-ton-pcm`) oder `ENGINE_TONWEG=pcm`; gilt beim naechsten
/// Oeffnen einer Datei.
public enum AC3PCM {
    nonisolated(unsafe) public static var aktiv = ProcessInfo.processInfo.environment["ENGINE_TONWEG"] == "pcm"

    /// Ein- und Ausgabeformat des Konverters und die Kanalbelegung, die AudioToolbox liefert
    static func formate(rate: Double, kanaele: Int, eac3: Bool, rahmen: Int)
        -> (ein: AudioStreamBasicDescription, aus: AudioStreamBasicDescription, layout: AudioChannelLayout?)? {
        let ein = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: eac3 ? kAudioFormatEnhancedAC3 : kAudioFormatAC3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(rahmen), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(kanaele), mBitsPerChannel: 0, mReserved: 0)
        let aus = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * kanaele), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * kanaele),
            mChannelsPerFrame: UInt32(kanaele), mBitsPerChannel: 32, mReserved: 0)
        var e = ein, a = aus
        var conv: AudioConverterRef?
        guard AudioConverterNew(&e, &a, &conv) == noErr, let conv else { return nil }
        defer { AudioConverterDispose(conv) }
        var groesse: UInt32 = 0
        var layout: AudioChannelLayout?
        if AudioConverterGetPropertyInfo(conv, kAudioConverterOutputChannelLayout, &groesse, nil) == noErr,
           groesse >= UInt32(MemoryLayout<AudioChannelLayout>.size) {
            let roh = UnsafeMutableRawPointer.allocate(byteCount: Int(groesse), alignment: 8)
            defer { roh.deallocate() }
            if AudioConverterGetProperty(conv, kAudioConverterOutputChannelLayout, &groesse, roh) == noErr {
                let l = roh.assumingMemoryBound(to: AudioChannelLayout.self).pointee
                // Nur Tags ohne Kanalbeschreibungen lassen sich so kopieren
                if l.mNumberChannelDescriptions == 0 { layout = l }
            }
        }
        return (ein, aus, layout)
    }
}

/// Paket fuer Paket durch einen AudioConverter; der Konverter bleibt ueber alle Pakete bestehen (Ueberlappung der
/// MDCT-Fenster an den Rahmengrenzen), ein neuer Feeder (Spulen) baut einen neuen.
final class AC3PacketDecoder: AudioPacketDecoder {
    private var conv: AudioConverterRef?
    private let kanaele: Int
    private let rahmen: Int
    private var rahmenGesamt = 0, fehler = 0, letzterFehler: OSStatus = 0
    /// Eingabe fuer den Rueckruf: eigener Speicher, damit der Zeiger bis zum Ende des Konvertierens gilt
    private var eingabe = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
    private var eingabeKapazitaet = 4096
    private var eingabeLaenge = 0
    private var beschreibung = AudioStreamPacketDescription()
    private var eingabeGeliefert = false

    init?(ein: AudioStreamBasicDescription, aus: AudioStreamBasicDescription) {
        var e = ein, a = aus
        guard AudioConverterNew(&e, &a, &conv) == noErr else { return nil }
        kanaele = Int(aus.mChannelsPerFrame)
        rahmen = Int(ein.mFramesPerPacket)
    }

    deinit {
        if let conv { AudioConverterDispose(conv) }
        eingabe.deallocate()
    }

    var status: String { "AC-3 (AudioToolbox) \(rahmenGesamt) Rahmen" + (fehler > 0 ? ", \(fehler) Fehler (\(letzterFehler))" : "") }

    func decode(_ frames: [Data]) -> Data {
        guard let conv else { return Data() }
        var aus = Data()
        for f in frames {
            if f.count > eingabeKapazitaet {
                eingabe.deallocate()
                eingabeKapazitaet = f.count
                eingabe = UnsafeMutableRawPointer.allocate(byteCount: f.count, alignment: 16)
            }
            f.copyBytes(to: eingabe.assumingMemoryBound(to: UInt8.self), count: f.count)
            eingabeLaenge = f.count
            eingabeGeliefert = false
            beschreibung = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(f.count))
            // E-AC-3 kann kuerzere Rahmen haben: Platz fuer 1536, tatsaechliche Zahl aus dem Konverter
            var anzahl = UInt32(max(rahmen, 1536))
            var puffer = Data(count: Int(anzahl) * kanaele * 4)
            let st: OSStatus = puffer.withUnsafeMutableBytes { roh in
                var liste = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(kanaele), mDataByteSize: UInt32(roh.count), mData: roh.baseAddress))
                return AudioConverterFillComplexBuffer(conv, { _, ioAnzahl, ioDaten, ioBeschreibung, kontext in
                    let d = Unmanaged<AC3PacketDecoder>.fromOpaque(kontext!).takeUnretainedValue()
                    guard !d.eingabeGeliefert else { ioAnzahl.pointee = 0; return 1 } // "keine Daten mehr" fuer diesen Aufruf
                    d.eingabeGeliefert = true
                    ioAnzahl.pointee = 1
                    ioDaten.pointee.mBuffers.mData = d.eingabe
                    ioDaten.pointee.mBuffers.mDataByteSize = UInt32(d.eingabeLaenge)
                    ioDaten.pointee.mBuffers.mNumberChannels = 0
                    if let ioBeschreibung {
                        withUnsafeMutablePointer(to: &d.beschreibung) { ioBeschreibung.pointee = $0 }
                    }
                    return noErr
                }, Unmanaged.passUnretained(self).toOpaque(), &anzahl, &liste, nil)
            }
            if st != noErr && st != 1 || anzahl == 0 {
                fehler += 1; letzterFehler = st
                continue
            }
            rahmenGesamt += 1
            aus.append(puffer.prefix(Int(anzahl) * kanaele * 4))
        }
        return aus
    }
}
