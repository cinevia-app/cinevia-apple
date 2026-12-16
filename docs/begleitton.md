# Begleitton in der App (Engine 54)

Gegenstück zu `docs/server.md`, Abschnitt Begleitton, im Server-Repo (Stand 647308d, Auftrag Server 70). Was die App
vom Protokoll erwartet und wie sie es benutzt. Abweichungen oder Wünsche an den Server stehen unten unter **Abstimmung**.

## Was die App meldet

`POST /wiedergabe/aushandeln` trägt `faehigkeiten.audio_eingeschraenkt: ["dts", "dtshd"]` (App/Gemeinsam/Begleitton.swift).
Bedeutung: DTS spielt die App nur als Kern über den eigenen Decoder (DTSCore, ohne Erweiterungen); wo der Server einen
Begleitton hat, soll er ihn anbieten. `audio` nennt `dts`/`dtshd` weiter, Fassungen mit nur DTS bleiben spielbar.

Das Feld steht noch nicht im Submodul-Typ (`Abhaengigkeiten/filmhort` auf 76289dc); die App fügt es als JSON hinzu.
Beim nächsten Submodul-Stand: `Faehigkeiten.audioEingeschraenkt` nehmen und den Umweg streichen.

## Was die App aus dem Angebot liest

Range-Angebot, `audio[]`: eine Spur mit `datei_id` ≠ `angebot.datei_id` ist ein Begleitton. Daraus:

| Feld | Benutzt für |
|---|---|
| `spur` (ab 20001) | Spur in der Tondatei: 20000 + k = k-te Tonspur der Tondatei (1-basiert). Werte bis 20000 nimmt die Engine als Matroska-Spurnummer. |
| `url` | Range-Strom der Tondatei, relativ zur Serveradresse (`/api/v1/dateien/<id>/stream?zugang=…`); Header wie beim Bild |
| `datei_id` | Anzeige, Messlauf (`aushandeln`: `Begleitton ger dat-…#20001`) |
| `sprache`, `codec` | Spurwahl, Anzeige |
| `abgeleitet_von` (noch nicht gelesen, s. Abstimmung) | Quellspur im Abbild (Rückfall bei Ausfall, Versatzmessung). Fehlt es, nimmt die Engine die DTS-Spur derselben Sprache, dann TrueHD, dann irgendeine Tonspur der Sprache. |

HLS (`hls_abbild`, `hls_remux`): Renditions in einer Sprache, für die das Range-Angebot einen Begleitton nennt, zeigt
die App als „E-AC-3 · Begleitton“, Tonweg `begleitton_hls`. Der Rückfall von HLS auf die eigene Engine nimmt die
Begleitton-Spuren mit.

## Tondatei

Matroska mit einer oder mehreren E-AC-3-Spuren; Zeitachse wie die Wiedergabezeit der Fassung (bei Abbildern: Summe der
PlayItem-Dauern der Playlist, wie `BlurayPlaylistDemuxer`). Die Engine zieht ein vorhandenes `CodecDelay` ab (ffmpeg
schreibt 5,333 ms), der Server schreibt laut server.md keines (erster Block bei 0 = erstes hörbares Sample); beides
ergibt dieselbe Uhr. Hinweis: Hauptdateien (Matroska) liest die Engine wie bisher ohne Abzug des CodecDelay; bei
ffmpeg-Dateien mit Begleitton aus einer Spur derselben Datei läge der Begleitton damit 5,333 ms vor der Originalspur
(gemessen mit der Attrappe vor dem Fix; Abbilder als M2TS betrifft das nicht). Öffnen der Tondatei mit 8 s Frist. Die Datei wird mit eigener Verbindung und eigenem Puffer (bis 20 s Ton) gelesen, nur die gewählte
Spur.

## Verhalten

- Spurwahl: Begleitton vor allen anderen Spuren derselben Sprache, DTS-Kern zuletzt; Sprachvorlieben bleiben vorn.
- Spulen, Kapitel, Clip-Wechsel, Sprach- und Winkelwechsel: beide Ströme springen an dieselbe Zeit.
- Tondatei nicht erreichbar (Öffnen scheitert): Originalspur, Hinweis „Begleitton nicht erreichbar“ (mit
  „– Ton eingeschränkt“, wenn das DTS-Kern ist), Messlauf-Fehler.
- Ausfall während der Wiedergabe (Lesefehler oder 15 s ohne Daten): Rückfall auf `abgeleitet_von` an der aktuellen
  Stelle, sonst ohne Ton weiter; Hinweis oben, Log `begleitton_ausfall`. Kein stummes Stehenbleiben.
- Ohne Begleitton und nur DTS: DTS-Kern, Spurliste „Ton eingeschränkt“, kurz oben beim Start.

## Messung

`letzter-lauf.json`/JSONL: `tonweg` und `versatz[]` (docs/geraetetest.md 2a). Der Versatz wird gemessen, indem die App
ein Stück Begleitton und dasselbe Stück der Originalspur aus dem Abbild (gleiche Uhr wie das Bild) selbst decodiert und
kreuzkorreliert; Ziel ≤ 20 ms.

## Test ohne Server 70

`werkzeuge/begleitton-attrappe.py` vor dem Demo-Server hängt an tit-2001 eine Begleitton-Spur 20001 und liefert eine
Tondatei aus der AC-3-Spur des Demo-Films; Modus `kaputt` für den Ausfall. UI-Test `BegleittonLaufTests` (tvOS).

## Abstimmung mit der Server-Sitzung

- 20001-Zählung, `datei_id`, `url`, `abgeleitet_von`, `audio_eingeschraenkt`: übernommen wie in server.md 647308d.
- Wunsch (additiv, nicht nötig): `abgeleitet_von` auch im Aushandeln-Angebot an der Begleitton-Spur, nicht nur in
  `technik.audio[]`. Die Engine hat das Feld (`BegleittonSpur.abgeleitetVon`); die App füllt es, sobald der
  Submodul-Typ `AudioSpur` es trägt. Bis dahin gilt die Ableitung über die Sprache (oben).
