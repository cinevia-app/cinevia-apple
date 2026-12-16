# Nebenlaeufigkeit der Engine: Wartebeziehungen und Deadlock-Freiheit

Auftrag Engine 27, Punkt 2 (11.11.2026). Anlass: die Haenger-Schleifen der Befunde f657137-2 (Hauptthread wartete unter
dem Lock des Wandlers auf die GPU-Wandlung hinter einem haengenden Prozessor-Aufruf) und c730204-3 (Hauptthread in
`setRate` -> AudioQueue `dispatch_sync`, Ton-Geraet ohne IO-Zyklen). Hier steht jede Stelle, an der ein Teil der Engine
auf einen anderen wartet, mit Zeitgrenze und Test; danach die Begruendung, warum kein Deadlock entstehen kann, und die
Verstoesse, die diese Durchsicht gefunden und behoben hat.

Stand: nach 73716ea. Tests: `NebenlaeufigkeitTests` (neu), `HaengerTests`, `TaktSteuerungTests`, `TonGeraetPruefungTests`.

## Regeln

- **R1 Lock-Ordnung ohne Zyklus.** Jeder Lock gehoert zu genau einer Ebene (unten); unter einem Lock wird nur ein Lock
  einer tieferen Ebene genommen. Ein Lock wird nie ueber ein `await` gehalten (`NSLock.withLock` nimmt keinen
  asynchronen Block; offene `lock()`/`unlock()`-Paare gibt es nur im Wandler und in `DecoderProbe` (mit `defer`), alle ohne `await`
  dazwischen).
- **R2 Kein synchrones Warten auf den Hauptthread aus einem Rueckruf.** Rueckrufe (Decoder, Prozessor, Renderer,
  Benachrichtigungen, Zeitbeobachter, Weiche) erreichen den Hauptthread nur asynchron (`DispatchQueue.main.async`,
  `Task { @MainActor }`, Beobachter mit `queue: .main`). Im Quelltext von Engine, App und Steuerung gibt es kein
  `DispatchQueue.main.sync` und keine Semaphore, auf die der Hauptthread wartet (`grep` unten).
- **R3 Kein Lock ueber einen wartenden Systemaufruf.** Unter einem Lock stehen nur Aufrufe, die nicht auf einen anderen
  Thread, eine Queue, ein Geraet oder die GPU warten: Zuweisungen, Zaehler, Attachments, `CMSampleBufferCreate…`,
  Entnahme aus einem `CVPixelBufferPool`, `IOSurfaceSetPurgeable`. Wartende Aufrufe (`VTPixelTransferSessionTransferImage`,
  `VTDecompressionSessionWaitForAsynchronousFrames`, alles an AudioQueue, Synchronizer und Uhr, `Task.cancel` mit
  seinen synchron laufenden Abbruch-Handlern) stehen ausserhalb.
- **R4 Jedes Warten des Hauptthreads hat eine Grenze**, oder das Gegenueber ist eigener Code ohne Wartestellen, dessen
  Dauer begrenzt ist. Wo ein Systemteil haengen kann (AudioQueue, Ton-Geraet, Frame-Prozessor, GPU, Netz), steht eine
  eigene Queue mit Zeitgrenze oder ein `await` dazwischen.

## Wer arbeitet wo

| Ausfuehrender | Was dort laeuft |
|---|---|
| Hauptthread / MainActor | `PlaybackEngine` (ganz), Zeitbeobachter (4/s, 20/s), Puffer-Waechter, Fassade der Steuerung |
| Operationen-Kette | Tasks auf dem MainActor, nacheinander (`enqueue`): Oeffnen, Spulen/Aufsetzen, Winkel, Schliessen |
| Takt-Queue `filmhort.takt` | alles, was die AudioQueue erreicht: Rate, `setRate`, Leeren, Renderer tauschen, Lautstaerke, Ausgabegeraet |
| Feeder-Queue + Lese-Task | `drain` (Renderer und Wandler fuettern, `requestMediaDataWhenReady`), `demuxLoop` (detached Task) |
| Demuxer (Actors) | Matroska, TS, PS, Blu-ray-Playlist; lesen ueber `BufferedReader` (unstrukturierte Lese-Tasks) und `ByteSource` |
| Decoder-Callbacks | Threads von VideoToolbox (Wandler, Telecine, Zeilensprung) |
| `filmhort.glaettung.signatur` | Signatur der Schnitterkennung und Fassung fuer die Ausgabe je dekodiertem Bild, seriell |
| `filmhort.glaettung.arbeit` | `verarbeitenJetzt` (Paare planen, Quellbilder ausgeben, Aufrufe anstossen), Watchdog, Leerlauf |
| `filmhort.glaettung.prozessor` + VT-Callback | Prozessor-Aufrufe (`VTFrameProcessor.process`), Abschluss mit GPU-Wandlung der Ziele |
| Wandlungsstufen | `KompaktEingang`/`KompaktAusgabe`: `VTPixelTransferSession` unter eigenem `wandelLock` |
| Globale Queues | Abbau nach `invalidate`, verzoegertes `endSession`, Zeitgrenzen von `TaktSteuerung` |
| `TonGeraetPruefer`-Queue | CoreAudio-Abfragen (nur Mac) |
| Probe-Threads | `GlaettungsEchtzeitProbe` (eigener Thread je Konfiguration, App startet sie detached) |
| Steuerung | `NWListener`/`HTTPVerbindung` auf `steuerung.dienst`, Anfragen als Tasks, Werkzeuge auf dem MainActor |
| System | AudioQueue/AQServer, Synchronizer-Uhr, Renderer, GPU, Frame-Prozessor, Netz (URLSession) |

## Lock-Ordnung (R1)

Ebene 1 darf Ebene 2 nehmen, nie umgekehrt; Locks derselben Ebene werden nie zusammen gehalten.

| Ebene | Locks |
|---|---|
| 1 | `BildratenWandler.lock`; `GlaettungsWeiche.lock` (ruft unter ihm nichts auf, die Wandler erst danach); `Feeder.lock`; `UmkehrTelecine.lock`, `Zeilensprung.lock`; Untertitel (`SubtitleStore`, `ServerTextUntertitel`, `ServerBildUntertitel`); `TaktSteuerung.lock`; `NetzWiederverbindung`/`DateiBewegung` (`sperre`, Beobachter laufen ausserhalb) |
| 2 | Zustandslocks von `KompaktEingang`/`KompaktAusgabe` (`leeren`, `zustand`), `FluechtigePools.lock`, `PoolZaehler.lock` |
| eigen | `wandelLock` der beiden Wandlungsstufen: nie zusammen mit irgendeinem anderen Lock (unter ihm nur die Wandlung) |
| Blatt | `AufrufZaehler.lock` (Rueckrufe ausserhalb), `TaktSteuerung.Einmal`, `IOMeter`, Statistik-Locks |

Geprueft: Ebene-2-Objekte rufen nie in den Wandler zurueck (keine Referenz auf ihn); `wandelLock` wird nur in
`fuerProzessor`, `wandle` und `poolLeeren` genommen, in allen drei ohne anderen Lock.

## Wartebeziehungen

"Grenze" ist die laengste Zeit, die der Wartende stehen kann; "Test" laesst das Gegenueber kuenstlich haengen.

| Nr | Wer wartet | worauf | wie | Grenze | Test |
|---|---|---|---|---|---|
| W1 | Hauptthread | Takt-Queue (`setRate`, Leeren, Renderer tauschen) | `einreihen` ohne Warten; `ausfuehren` mit `await` | 1 s (`ENGINE_TAKT_GRENZE_MS`), danach "haengt", Waechter in Stufen | `TaktSteuerungTests.haengenderAufrufBlockiertDenHauptthreadNicht`, `.aufrufDerAufDenHauptthreadWartet` |
| W2 | Hauptthread (Schliessen, Oeffnen, Wechsel, Weiche) | Wandler-Abbau: laufender Prozessor-Aufruf, Decoder | **jetzt nicht mehr** (V2); Abbau abseits, `endSession` nach dem letzten Aufruf | 0 (vorher bis 3 s + Decoder) | `NebenlaeufigkeitTests.invalidateWartetNichtAufDenAufruf` (0,3 ms bei haengendem Aufruf), `.freigabeWartetNichtAufDenAufruf` |
| W3 | Hauptthread (`reset`, Spulen) | Decoder-Callbacks des Wandlers (`VTDecompressionSessionWaitForAsynchronousFrames`) | synchron | Decoder; Callbacks nehmen nur kurz den Lock oder reichen an `signatur` weiter (seit cbcd892 auch ohne Schnitterkennung, wenn die Ausgabe gewandelt wird) | `HaengerTests.ruheUndResetWartenNichtAufDenAufruf` (Reset 0,1 ms, Aufruf haengt noch) |
| W4 | Halter des Wandler-Locks | GPU-Wandlung der Ausgabe (`wandelLock`, GPU) | **jetzt nicht mehr** (V1); Fassung fuer die Ausgabe vor dem Lock (`Bild.ausgabe`, `fuerAusgabe`) | 0 | `.haengendeAusgabewandlungHaeltDenWandlerNichtAn` (2 s Haenger, langsamster Zugriff 5 ms) |
| W5 | Halter des Wandler-Locks | Uhr des Synchronizers (`CMTimebaseGetTime/Rate`) | **jetzt nicht mehr** (V6); Takt vor dem Lock gelesen (`taktLesen`, `taktZuletzt`); `statistik` liest die Uhr gar nicht | 0 | `.haengenderTaktHaeltDenWandlerNichtAn` |
| W6 | Hauptthread, Feeder | Wandler-Lock (`statistik`, `ruhe`, `dequeue`, `isReadyForMoreMediaData`, `naechstePTS`) | synchron | kurze Abschnitte ohne Wartestellen (R3) | `HaengerTests.haengenderAufrufHaeltDieAusgabeNichtAn` (langsamster Zugriff 0,6 ms), die drei Tests oben |
| W7 | `glaettung.arbeit` | Prozessor-Aufruf | nie synchron; hoechstens `maxInArbeit` (1) laufend | Watchdog 500 ms (`GLAETTUNG_AUFRUF_GRENZE_MS`), dann Notlauf mit Quellbildern | `HaengerTests.haengenderAufrufHaeltDieAusgabeNichtAn` (3 s Haenger, 85 Paare Notlauf) |
| W8 | Prozessor-Abschluss (VT-Thread) | GPU-Wandlung der Ziele, dann Wandler-Lock | synchron, Wandlung ausserhalb des Locks | GPU | (wie W7) |
| W9 | `signatur`-Queue | Ausgabewandlung (GPU), dann Wandler-Lock | synchron | GPU; haelt nur den Nachschub dieses Wandlers an (Gegendruck `decodesInArbeit`) | `.haengendeAusgabewandlung…` |
| W10 | Feeder-Queue (`finish` am Ende) | Decoder, dann `signatur`-Queue (`sync {}`) | synchron | Decoder + eine Ausgabewandlung; die Queue wartet nie auf die Feeder-Queue | (W9) |
| W11 | Feeder-Queue | Renderer `enqueue`/`isReadyForMoreMediaData` (AudioQueue kann haengen, Befund 3) | synchron, System | keine eigene; abgefangen durch W12 | - (Renderer laesst sich nicht kuenstlich haengen) |
| W12 | Engine (MainActor, `await`) | `Feeder.stop` (Lese-Task, Feeder-Queue) | `await` mit `TaktSteuerung.mitGrenze` | 2 s, danach "Feeder hielt nicht in 2 s an", der Feeder ist als angehalten markiert | `TaktSteuerungTests.zeitgrenze` (`mitGrenze`) |
| W13 | Engine `restart` (MainActor) | Preroll des Feeders | `await` in Schleife | 5 s + Vorpuffer; seit 73716ea auch Abbruch | - |
| W14 | Operationen-Kette | laufende Operation -> Demuxer -> Netz (Datei in Bewegung bis 5 min, Wiederverbindung 60 s, Neustart mit Ansage + 5 min) | `await` | **`close` bricht jetzt ab** (V3), der Abbruch reicht die Kette entlang; Spulen wartet weiter auf die Datei (gewollt) | `.schliessenWartetNichtAufEinHaengendesOeffnen` (naechstes Oeffnen nach 0,05 s; Gegenprobe ohne Abbruch: nach 7 s noch "loading") |
| W15 | Hauptthread (erstes Oeffnen) | VideoToolbox baut seine Decoder-Liste (`VideoDecoderSupport.available`) | **jetzt abseits** (V4): Vorwaermen beim Anlegen der Engine, im Oeffnen `await`, nur fuer MPEG-2 und VC-1 | einmal je Prozess; im VM rund 30 s (`IOServiceOpen`, sample unten), am Geraet ms | im VM beobachtet (sample), kein wiederholbarer Test (einmal je Prozess) |
| W16 | Hauptthread (Zeitbeobachter, `taktZeit`), Feeder | Uhr des Synchronizers (`CMTimebaseGetTime`) | synchron, System | Annahme: liest eine Geraeteuhr und wartet nicht (unten "Restrisiken"); kein Lock gehalten | - |
| W17 | Hauptthread | Telecine/Zeilensprung: `reset` (`arbeit.sync`, Decoder), `invalidate` (Decoder) | synchron | eigene CPU-Arbeit weniger Bilder (Sortiertiefe), Decoder; nur DVD am Mac | - (Gegenueber ist eigener Code ohne Wartestellen) |
| W18 | `TonGeraetPruefer` | CoreAudio (`AudioDeviceGetCurrentTime` u. a.) | eigene Queue, `await` mit `mitGrenze` | 1 s je Zugriff, danach "antwortet nicht" | `TonGeraetPruefungTests.haengendesTonsystem` |
| W19 | Probe-Thread | Prozessor-Aufruf der Echtzeitprobe | Semaphore mit Frist | 2 s je Aufruf, 40 s je Konfiguration; laeuft detached, nie auf dem Hauptthread | - |
| W20 | Steuerung (Anfrage-Task) | MainActor (Werkzeug, Fassade) | `await` mit Antwortfrist (`Frist.mit`, Puls `Hauptthread`) | **5 s** ohne Antwort des Hauptthreads (Puls alle 0,5 s), dann 503 `app_antwortet_nicht` (MCP -32011, `data.grund`); daneben die Frist des Werkzeugs (10 s, manche laenger, 503 `app_haengt`). Der Aufruf selbst laeuft weiter, bis der Hauptthread frei ist; die Steuerung haelt keinen Lock und der Hauptthread wartet nie auf sie: kein Zyklus | `AntwortfristTests` (Steuerung: Ersatz-Hauptthread fuer REST und MCP, echter Hauptthread mit `STEUERUNG_HAUPTTHREAD_ECHT=1`) |
| W21 | Abbau nach `invalidate` | letzter Prozessor-Aufruf (`AufrufZaehler.wennFrei`) | ohne Thread (Rueckruf beim letzten Ende) | 10 s (`abbauFristS`), dann `endSession` wie bisher nach 0,5 s | `.aufrufZaehlerMeldetSichEinmal` |
| W22 | Untertitel-Holer `beenden` | Abbruch des Lade-Tasks | `cancel` **jetzt ausserhalb des Locks** (V5) | 0 | (ServerText-/ServerBildUntertitelTests) |

Rueckrufe, die zum Hauptthread wollen (R2): Zeitbeobachter (`queue: .main`), `AVSampleBufferAudioRendererWasFlushedAutomatically`
(`queue: .main`), `TonAusgabe` (`DispatchQueue.main.async`), `GlaettungsWeiche.onWechsel` (`Task { @MainActor }`),
Wandler-Vorbereitung (`Task.detached`, Ergebnis per `await`). Keiner wartet auf die Antwort.

## Warum kein Deadlock

1. **Locks:** Die Ordnung oben ist eine Hierarchie (Ebene 1 -> 2, `wandelLock` allein). Ein Zyklus braeuchte einen
   Halter einer tieferen Ebene, der eine hoehere nimmt; den gibt es nicht. Kein Lock wird ueber ein `await` gehalten.
2. **Synchrones Warten auf Queues:** Es gibt drei Stellen: `signatur.sync {}` aus `finish` (Feeder-Queue),
   `arbeit.sync` in Telecine/Zeilensprung (`reset`, `finish`). Die Ziel-Queues rufen selbst nichts synchron auf und
   warten auf keinen Lock, den der Aufrufer dabei haelt (`finish` und `reset` geben ihren Lock vorher ab).
3. **Hauptthread:** wartet synchron nur auf Decoder (W3, W17) und kurze Lock-Abschnitte (W6). Die Decoder-Callbacks
   brauchen den Hauptthread nicht (R2) und nehmen nur Locks, die der Hauptthread beim Warten nicht haelt. Alles
   andere erreicht er mit `await` oder ohne zu warten (W1, W2, W12 bis W15).
4. **Systemteile:** Wo ein Systemteil haengen kann, liegt eine eigene Queue mit Zeitgrenze dazwischen (AudioQueue:
   Takt-Queue W1; Ton-Geraet: W18; Prozessor: Watchdog W7 und Abbau W21; GPU: nur noch auf Queues, die niemand auf dem
   Hauptthread abwartet, W4, W8, W9). Haengt eins, steht nur dieser Strang, und es ist sichtbar (`takt.haengt`,
   `ueberfaellige_aufrufe`, Haenger-Protokoll), statt dass ein Waechter es im Kreis wiederholt (Befund 3).
5. **Zyklen ueber den Hauptthread** (die Form von c730204-3: Hauptthread wartet auf X, X wartet auf den Hauptthread)
   koennen nicht entstehen, weil der Hauptthread nur auf Decoder und kurze Locks synchron wartet und beide nie auf
   ihn warten. `TaktSteuerungTests.aufrufDerAufDenHauptthreadWartet` stellt genau diese Form auf der Takt-Queue nach.

## Verstoesse dieser Durchsicht, behoben

| Nr | Verstoss | Folge | Behebung | Commit |
|---|---|---|---|---|
| V1 | `sampleBuffer()` unter dem Wandler-Lock rief `KompaktAusgabe.wandle` (GPU, `wandelLock`) fuer Quellbilder | Muster von f657137-2: Hauptthread (`statistik`, `ruhe`) wartete hinter einer GPU-Wandlung. Im Fluss nicht ausgeloest (Decoderbild schon kompakt), aber bei `GLAETTUNG_EINGANGSFORMAT=RGhA` oder ohne Eingangsstufe | Fassung fuer die Ausgabe vor dem Lock beim Einsortieren (`Bild.ausgabe`), auf der `signatur`-Queue, nie im Decoder-Callback | 2ef0425, cbcd892 |
| V2 | `invalidate()` wartete bis zu 3 s auf laufende Aufrufe, dann auf den Decoder, auf dem Hauptthread (Schliessen, Oeffnen, Wechsel, `deinit`) | ein haengender Aufruf (6,6 s in f657137-2) hielt den Hauptthread 3 s an; aus `deinit` wartete er sinnlos (Rueckrufe mit schwachem `self` zaehlen nie herunter) | synchron nur Zustand und Zielpool; Decoder, Pools der Stufen und `endSession` abseits; `AufrufZaehler` unabhaengig vom Wandler | 2ef0425 |
| V3 | `close()` reihte sich hinter eine Operation, die am Netz wartete | die App hat eine Engine: Schliessen und das naechste Oeffnen warteten bis zu 5 min (Datei in Bewegung) bzw. 60 s | `close` bricht die Kette ab (`withTaskCancellationHandler` reicht den Abbruch weiter), wartende Operationen beginnen nicht, Preroll-Schleife beachtet den Abbruch, abgebrochen ist kein Fehler | 73716ea |
| V4 | erste `VideoDecoderSupport.available` synchron im Oeffnen auf dem MainActor | VM: 30 s Hauptthread in `IOServiceOpen` (sample `NebenlaeufigkeitTests`); am Geraet kurz, aber ein wartender Systemaufruf | Vorwaermen beim Anlegen der Engine, im Oeffnen `isAvailableAbseits`; H.264 und HEVC ohne Probe (sonst wartete jedes erste Oeffnen im VM 30 s, Tests mit 4 s Frist rot) | 73716ea, 3c25800 |
| V5 | `Task.cancel()` unter dem Lock der Untertitel-Holer | Abbruch-Handler laufen synchron; heute ohne eigenen Handler harmlos | ausserhalb des Locks | cbcd892 |
| V6 | `CMTimebaseGetTime/Rate` unter dem Wandler-Lock (Latenzgrenze, Anlauf, Vorsprung, Speicherstand) | haengt die Uhr am Ton-Weg, stuende der Wandler-Lock mit (W6) | Takt vor dem Lock lesen, unter dem Lock der Stand der Runde | 2ef0425 |

Sample zu V4 (VM, `swift test --filter NebenlaeufigkeitTests/schliessen`, vor dem Vorwaermen): Hauptthread
`PlaybackEngine.open` (PlaybackEngine.swift:942) -> `VideoDecoderSupport.available` -> `VTDecompressionSessionCreateWithOptions`
-> `vtPopulateVideoDecoderRegistry` -> `VTParavirtualizationGuestSupportSetUpWithHandlers` -> `IOServiceOpen` ->
`mach_msg2_trap`, 2119 von 2119 Proben.

## Restrisiken, bewusst so gelassen

- **Uhr des Synchronizers (W16):** Die Engine liest `CMTimebaseGetTime` auf dem Hauptthread (Zeitbeobachter, `taktZeit`)
  und der Feeder ebenso. Haengt dieses Lesen am Ton-Weg, stuende der Hauptthread. Belege dagegen: im sample c730204
  (10 s AudioQueue-Haenger) wartete nur `setRate` -> `FigAudioQueuePause` -> `AudioQueueGetCurrentTime`, kein Leser der
  Timebase; die Timebase folgt der Geraeteuhr, nicht der AudioQueue. Unter keinem Lock der Engine gelesen (V6), damit
  bliebe ein solcher Haenger auf den Leser beschraenkt. Wuerde er auftreten, zeigte ihn das Ruckelprotokoll der App.
- **Renderer `enqueue` (W11):** System, nicht kuenstlich nachstellbar; der Feeder ist nach 2 s abgeschrieben (W12), der
  Waechter setzt in Stufen neu auf (Engine 23).
- **Steuerung (W20):** behoben in Engine-Sitzung 28 (575e017): steht der Hauptthread 5 s, antwortet die Anfrage mit
  503 `app_antwortet_nicht` statt mit ihm zu haengen; `geraetetest-steuerung.py` und `kadenz-pruefen.py` melden das als
  "App haengt" mit Zeitpunkt. Bleibt: die Zahlen selbst (`diagnose_lesen`) gibt es weiter nur ueber den Hauptthread; ein
  Haenger-Befund sagt also, *dass* und *seit wann* die App stand, nicht *wo*. Der haengende Aufruf laeuft im Hintergrund
  zu Ende, wenn der Hauptthread wieder frei ist (Swift-Tasks lassen sich nicht von aussen beenden).
- **Unstrukturierte Lese-Tasks** des `BufferedReader`: ein Abbruch der Operation erreicht sie nicht; sie enden mit
  ihrer Anfrage oder werden beim Vorauslesen verworfen. Sie halten keinen Lock und niemand wartet synchron auf sie.

## So nachpruefen

    cd CineviaEngine
    swift test --filter 'NebenlaeufigkeitTests|HaengerTests|TaktSteuerungTests|TonGeraetPruefungTests'
    swift test --filter WandlerEinrichtungTests     # Wandler noch nicht eingerichtet: Feeder liest weiter (WandlerZusage)
    cd ../FilmhortSteuerung && STEUERUNG_HAUPTTHREAD_ECHT=1 swift test --filter AntwortfristTests && cd ../CineviaEngine   # W20
    # R2: kein synchrones Warten auf den Hauptthread (nur Treffer in GlaettungsEchtzeitProbe, eigener Thread)
    grep -rn --include='*.swift' -E 'main\.sync|DispatchSemaphore|\.wait\(' Sources ../App/Gemeinsam ../FilmhortSteuerung/Sources
    # R3: offene Lock-Abschnitte des Wandlers (alle ohne await und ohne wartenden Systemaufruf)
    grep -n 'lock\.lock()' Sources/CineviaEngine/Glaettung/BildratenWandler.swift
