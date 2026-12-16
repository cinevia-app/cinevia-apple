# Entwurf der Oberfläche (freigegeben vom Owner am 11.12.2026)

Drei Bildschirme für das Apple TV, je 1920×1080 Punkte, als HTML-Quelltext aus der Entwurfsfläche des Owner-Vertreters:

| Datei | Bildschirm | Inhalt |
|---|---|---|
| `Main.dc.html` | Start | obere Navigation (Pillen), Hintergrund des neuesten Titels mit Verläufen, Augenbraue, Titel, Meta, Abzeichen, Kurztext, Abspielen/Details; Reihen „Weiterschauen“ (Querformat, Fortschritt) und „Zuletzt hinzugefügt“ (Plakate, am Rand angeschnitten) |
| `Detail.dc.html` | Filmdetail (The Odyssey) | Hintergrund vollflächig, Plakat 300×444, Titel, Meta, Abzeichen, Inhalt, Regie/Besetzung, Knöpfe; Fassungswahl 4K UHD / Blu-ray, die Ton, Untertitel und Zuordnung umschaltet |
| `Bibliothek.dc.html` | Bibliothek: Filme | Navigation, Kopf mit Anzahl, Filter-Chips Alle/4K UHD/Blu-ray/DVD, Sortierung, Raster 9 Spalten mit Format-Abzeichen und Jahr |

Hinweise zum Lesen:
- Maße stehen als `position: absolute` mit `left/top/width/height` in Punkten; Schriftgrößen in px = Punkte auf tvOS.
- `/_blob/…` sind Platzhalterbilder der Entwurfsfläche (Plakate aus Wikipedia, Standbilder aus eigenen MKVs) und
  liegen nicht im Repo. Die App nimmt die Bilder des Servers.
- `<x-dc>`, `<helmet>`, `support.js` und `state`/`data-*`-Attribute gehören zur Entwurfsfläche (Umschalten der Fassung,
  Filter). Sie zeigen nur das Verhalten.
- Schrift im Entwurf: Inter; in der App die Systemschrift (SF Pro).
- Farben: Grund #07080A, Flächen #0B0C0E/#1A1C20, Text #F4F5F7, Nebentext mit 78 %/55 % Deckkraft, Abzeichenrand weiß 16 %,
  aktive Pille weiß 92 % mit dunkler Schrift. Kein farbiger Akzent.

## Ist-Bilder

`ist/` nimmt die Bildschirmfotos der umgesetzten Oberfläche auf (Auftrag Engine 51, Punkt 9). Aufgenommen im
Simulator dieser VM gegen den Beispielserver (`werkzeuge/demo-server.sh --hintergrund`, Platzhalterplakate) und,
soweit erreichbar, lesend gegen den Pi; Liste der Dateien unten unter „Aufnahmen“.

### Aufnahmen (11.12.2026, lesend gegen den Pi, Build 13 in Vorbereitung)

| Datei | Gerät | Bildschirm |
|---|---|---|
| `tvos-start.jpg`, `tvos-detail.jpg`, `tvos-bibliothek.jpg` | Simulator Apple TV 4K, 1920×1080 (verkleinert von 3840×2160) | Start, Filmdetail (The Odyssey), Bibliothek |
| `ipad-start.jpg`, `ipad-detail.jpg`, `ipad-bibliothek.jpg` | Simulator iPad Pro 13" (hochkant, System im hellen Modus) | wie oben, Seitenleiste |
| `iphone-start.jpg`, `iphone-detail.jpg`, `iphone-bibliothek.jpg` | Simulator iPhone 17 | wie oben, Pillen oben |
| `mac-start.jpg`, `mac-detail.jpg`, `mac-bibliothek.jpg` | Mac-App, Fenster 1280×800 | wie oben, Seitenleiste |

Die Plakate am Pi sind zum Teil Logos (Herkunft kandidat/vorschaubild des Servers) und werden ganz gezeigt; die
Platzhalter mit Filmsymbol sind Titel ohne Bild. Hintergrund und Bildnachweis von The Odyssey kommen vom Server.

### Entwurf und Ist

| Stelle | Entwurf | Ist | Grund |
|---|---|---|---|
| Navigation tvOS | eigene Pillenleiste | Reiterleiste des Systems (`TabView`, Start, Filme, Serien, Bibliothek, Suche, Einstellungen) | Fokus, Menü-Taste und VoiceOver vom System; sieht fast gleich aus |
| Navigation iPhone | – (nur tvOS entworfen) | Pillen oben unter der Navigationsleiste | Eine Tab-Leiste bräuchte je Reiter einen eigenen Navigationsstapel; die App hat einen (`pfad`, Steuerung, Wiederherstellung, Deep Links) |
| Navigation iPad/Mac | – | Seitenleiste mit den Bereichen | wie bisher, Plattformkonvention |
| Rand der Abzeichen | LIESMICH: weiß 16 % | weiß 55 % | Die HTML-Quelle des Entwurfs nutzt 55 %; 16 % erreicht auf #07080A nur 1,4:1 und verfehlt den Nicht-Text-Kontrast 3:1 (WCAG 1.4.11). 55 %: 5,8:1 (docs/barrierefreiheit.md) |
| Format-Chips Bibliothek | Alle / 4K UHD / Blu-ray / DVD | nur Formate, die die App für jeden Film der Liste kennt (meist nur DVD) | Die Liste des Servers (`TitelKurz`) nennt keine Technik; 4K/Blu-ray je Kachel braucht ein Listenfeld am Server (docs/offen.md 2b). Nie geraten |
| Format-Abzeichen am Plakat | auf jeder Kachel | nur, wenn bekannt (DVD aus `umwandlung`, sonst nach dem Laden des Titels) | wie oben |
| Hero-Bild | Standbild/Hintergrund | `hintergrund` des Servers, sonst das Plakat stark unscharf und abgedunkelt, sonst ruhiger Verlauf | Ohne Server-Bild nie ein schwarzer Block (Punkt 6) |
| Titel im Kopf | Logo | Logo nur, wenn `Titel.bilder.logo` es nennt, sonst Titeltext (SF Pro, schwer) | Logos liefert der Server erst mit seiner neuen Bildstufe |
| Serien | – | Detailseite der Serie im selben Stil, Folgen als Liste je Staffel | Steuerung, Fokus und „Staffel umwandeln“ hängen an der Liste |
| Weiterschauen-Karte | Standbild | `hintergrund`, sonst unscharfes Plakat mit Plakat links | Standbilder je Datei liefert der Server noch nicht |
| TMDB-Hinweis | – | Text „This product uses the TMDB API …“, Logo nur mit Asset `TMDBLogo` | Das Logo von TMDB liegt nicht im Repo (Lizenz/Markenregeln, Owner) |
| Schrift | Inter | SF Pro (System), Größen auf tvOS 1:1 | Auftrag |

## App-Icon

**Gewählt vom Owner am 11.12.2026:** irisierende Scheibe hinter einer glänzenden Welle. Eingebaut mit
`werkzeuge/app-icon-einbauen.py` aus den Vorlagen in `~/Testdaten/icon/` (nicht im Repo; `quelle-chatgpt-1254.png` mit
eingebrannten Ecken wird nicht verwendet). Ein erneuter Lauf ersetzt nur die PNG-Dateien; Namen und `Contents.json`
bleiben. `werkzeuge/app-icon.py` (einfarbige Platzhalter) nicht mehr laufen lassen, es überschriebe das Icon.

| Platz | Stand |
|---|---|
| [x] iOS/iPadOS `ios-1024.png` | Kopie von `icon-1024.png` (vollflächig, ohne Alpha; das System rundet) |
| [x] macOS `mac-16…512@1x/@2x` | aus `icon-master-1174.png`: abgerundetes Quadrat 824 in 1024 (Eckradius 185), Rand und weicher Schatten, wie macOS 11 bis 15 es erwarten; Icon Composer nicht nötig (Deployment macOS 15) |
| [x] tvOS App Icon 400×240 @1x/@2x | drei Ebenen aus `tvos-ebenen/` (Owner, ausgebessert vom Owner-Vertreter): Hinten = Verlauf (undurchsichtig), Mitte = Scheibe, Vorn = Welle |
| [x] tvOS App Store 1280×768 | dieselben drei Ebenen in 1280×768 |
| [x] Top Shelf 1920×720 und breit 2320×720 @1x/@2x | aus dem Master: Scheibe mittig in voller Höhe, Verlauf links und rechts weich fortgesetzt, kein Text |
| [x] Parallax-Ebenen tvOS | geliefert 11.12.2026, eingebaut (siehe oben) |

| Plattform | Platz | Dateien | Maße | Ebenen |
|---|---|---|---|---|
| tvOS | `App Icon & Top Shelf Image.brandassets/App Icon.imagestack` | `Hinten`, `Vorn` (je `Content.imageset` mit @1x/@2x) | 400×240 pt (@1x 400×240, @2x 800×480 px) | 2 bis 5 Ebenen (Parallaxe); hinten deckend ohne Transparenz, vorn mit Alpha; kein Text am Rand (Sicherheitszone ca. 10 %) |
| tvOS App Store | `…/App Icon - App Store.imagestack` | `Hinten`, `Vorn` | 1280×768 px (@1x) | wie oben, dieselben Motive |
| tvOS Top Shelf | `…/Top Shelf Image.imageset` | `1920x720@1x.png`, `@2x` (3840×1440) | 1920×720 pt | eine Ebene; nur gezeigt, wenn die Erweiterung keine Inhalte liefert |
| tvOS Top Shelf breit | `…/Top Shelf Image Wide.imageset` | `2320x720@1x.png`, `@2x` (4640×1440) | 2320×720 pt | eine Ebene |
| iOS/iPadOS | `AppIcon.appiconset` | `ios-1024.png` | 1024×1024 px | eine Ebene, deckend (keine Transparenz), ohne gerundete Ecken (das System rundet); optional dunkle/getönte Variante (iOS 18) |
| macOS | `AppIcon.appiconset` | `mac-16…mac-512` je @1x/@2x | 16, 32, 128, 256, 512 pt (bis 1024 px) | eine Ebene mit eigener Form und Schatten nach macOS-Raster (824×824 Fläche in 1024) |

