# Barrierefreiheit

Stand: Engine-Sitzung 4 (November 2026). Ziel ist WCAG 2.2 AA für Texte und eine vollständige Bedienung
über VoiceOver, die Fernbedienung (tvOS) und die Tastatur (macOS). Geprüft wird automatisch mit
`XCUIApplication.performAccessibilityAudit` im Simulator. Das ist derselbe Audit wie im Accessibility Inspector,
nur per Kommandozeile.

## Vorgehen und Befehle

    # iOS (iPhone), Englisch: Mediathek, Serie, Detailseite, Einstellungen
    TEST_RUNNER_FILMHORT_SERVER=https://<server>:48443 TEST_RUNNER_FILMHORT_PIN=<spki> TEST_RUNNER_FILMHORT_TOKEN=<lesen> \
      xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' \
      -testLanguage en -testRegion US -only-testing:Cinevia-iOS-UITests/BarrierefreiheitTests

    # gegen den Demo-Server (werkzeuge/demo-server.sh --hintergrund), Serie und Folge des Demo-Katalogs
    TEST_RUNNER_FILMHORT_SERVER=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_TOKEN=demo \
      TEST_RUNNER_FILMHORT_SERIE=ser-n-hafenamt-lindholm TEST_RUNNER_FILMHORT_FOLGE=tit-2102 xcodebuild test … (wie oben)

    # tvOS: Mediathek und Detailseite (FokusTests/testAudit), dazu die Fokus-Tests
    … -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' -testLanguage en

Jeder Befund steht im Log als Zeile `AUDIT <bildschirm> | <art> | <kennung> | <label> | <beschreibung>`
(`grep '^AUDIT'`). Der iOS-Test schlägt fehl, sobald ein Befund auftaucht, der nicht in
`BarrierefreiheitTests.bekannt` steht. Der Schlüssel dafür ist Bildschirm, Art und Kennung bis zum ersten `:`.
Die UI-Tests arbeiten nur mit Kennungen (`accessibilityIdentifier`) und laufen deshalb in jeder Sprache. Das Audit
oeffnet Serie und Folge ueber die Steuerung der App (Port 47883), nicht per Tippen: Kacheln unterhalb des Bildschirms
traf ein Tippen auf dem iPhone nicht zuverlaessig.

## Farben und Kontrast

Das System-Grau (`.secondary`) und das System-Blau erreichen auf Weiß nur etwa 4:1. Das Audit meldet sie als
„Contrast nearly passed/failed“. Die App verwendet deshalb eigene dynamische Farben (`App/Gemeinsam/Farben.swift`):

| Farbe | Zweck | hell | Kontrast hell | dunkel | Kontrast dunkel |
|---|---|---|---|---|---|
| `.nebentext` | Jahr, Laufzeit, Restzeit, Zählungen | #636366 | 6,0:1 auf Weiß, 5,4:1 auf F2F2F7 | #A1A1A6 | 8,2:1 auf Schwarz, 5,4:1 auf 2C2C2E |
| `.akzent` (nur iOS, `.tint`) | Knöpfe, Links | #0062CC | 5,8:1 auf Weiß, 5,2:1 auf F2F2F7 | #409CFF | 7,4:1 auf Schwarz, 6,0:1 auf 1C1C1E |
| `Color.warnung` | nicht erreichbar, nicht abspielbar, Ablauf bald | #A84300 | 6,1:1 auf Weiß | #FFB340 | 11,8:1 auf Schwarz |
| `Color.fehler` | Fehler | #C0161D | 6,2:1 auf Weiß | #FF6961 | 7,5:1 auf Schwarz |
| `Color.erfolg` | erledigt (Einrichtungshinweis) | #1B7A34 | 5,1:1 auf Weiß | #4CD964 | 9,6:1 auf Schwarz |
| FSK-Plakette | 0 weiß, 6 #FFED00, 12 #00A651, 16 #00A0E3, 18 #E3000F | Schrift schwarz, auf Rot weiß | 12: 6,6:1, 16: 7,1:1, 18: 4,9:1 | – | – |
| Bild der Einstellungsseite (Einrichtungskarte) | fester dunkler Grund 0,16 Weiß | Text 0,96 Weiß | 13,9:1, Pfad 0,72 Weiß 7,4:1 | – | – |

Neue Oberfläche (Auftrag Engine 51, `Palette` in `App/Gemeinsam/Farben.swift`): immer dunkel, ohne farbigen Akzent.
Berechnet wie oben (WCAG 2.x), Nebentext als Weiß #F4F5F7 mit Deckkraft über dem Grund gemischt:

| Farbe | Zweck | auf Grund #07080A | auf Bibliothek #0C0D10 | auf Fläche #1A1C20 |
|---|---|---|---|---|
| `Palette.text` #F4F5F7 | Titel, Werte, Knopftext (Glas) | 18,4:1 | 17,8:1 | 15,6:1 |
| `Palette.neben` (78 %) | Meta, Kurztext | 11,1:1 | 10,9:1 | 9,9:1 |
| `Palette.neben2` (55 %) | Jahr, Regie, Spaltenköpfe, Anzahl | 5,8:1 | 5,8:1 | 5,6:1 |
| Weißer Knopf | Text #0B0C0E auf #F4F5F7 | 17,9:1 | – | – |
| Rand der Abzeichen (55 %) | Nicht-Text-Kontrast (WCAG 1.4.11, ≥ 3:1) | 5,8:1 | – | – |

Über dem Hintergrundbild liegen die beiden Verläufe des Entwurfs (links 96 % Grund, unten bis 100 %); Text steht nur
in den abgedunkelten Bereichen.

- Auf macOS bleibt die Akzentfarbe des Nutzers.
- Auf tvOS kommt der Fokus vom System.
- Platzhalter-Poster haben einen festen dunklen Grund und deshalb helle Schrift (Weiß mindestens 9,1:1, Jahr mit 80 % Deckkraft mindestens 6,5:1 am helleren Ende des Verlaufs).
- Die Wiedergabe-Bedienung ist immer dunkel (`colorScheme .dark`).
- Die Werte sind nach WCAG 2.x berechnet (relative Leuchtdichte).

## VoiceOver

- **Kacheln:**
  - Der Knopf trägt als Label den Titel und als Wert die Unterzeile (Restzeit, nächste Folge, Staffeln/Folgen).
  - Mit der Tastatur ausgewählte Kacheln haben `.isSelected`.
  - Poster sind dekorativ (`Image(decorative:)`, im Kopf der Detailseite `accessibilityHidden`).
- **Serie und Detailseite:**
  - Staffelköpfe sind Überschriften (`.isHeader`, Kennung `staffel:<n>`).
  - Spuren, Kapitel und Speicherorte stehen als eigene Zeilen in der Liste.
- **Wiedergabe:**
  - Die Spulknöpfe sagen „10 Sekunden zurück/vor“ (Plural über den Katalog).
  - Die Position ist ein einstellbares Element: Label „Position“, Wert „x von y“, Wischen spult.
  - Die Spuren-Taste meldet „eingeblendet/ausgeblendet“.
- **Kopplung:** Die PIN wird Ziffer für Ziffer gelesen (Wert „1 2 3 4“), die Restzeit hat eine eigene Kennung.
- **Kennungen:** Sie bleiben sprachunabhängig und stimmen mit `ansicht_lesen` der Steuerung überein. Siehe docs/steuerung.md.

## Fokus auf tvOS

Die Fokus-Reihenfolge prüfen die `FokusTests` gegen einen echten Server:

- Erststart
- Mediathek mit Fernbedienung
- Serienansicht
- Weiterschauen fokussiert weiter
- Zuordnung sichtbar und bedienbar

Gesperrte Knöpfe sind auf tvOS nicht fokussierbar. „Auf diesem Gerät nicht abspielbar“ bleibt deshalb ein
fokussierbarer Knopf ohne Wirkung, sonst ließe sich die Seite nicht rollen.

## Dynamic Type

- **iOS:**
  - Alle Texte verwenden Textstile (`.caption`, `.headline` …).
  - Feste Größen gibt es nur über `@ScaledMetric`: Kachelbreite, PIN-Ziffern in der Mediathek und in den Einstellungen.
  - Kachelnamen haben zwei Zeilen.
- **macOS:** Hat kein Dynamic Type; die Schrift folgt den Systemeinstellungen.
- **tvOS:** Feste Größen vom System.

## Ergebnis des Audits

| Plattform | Bildschirm | vorher | jetzt | offen (nicht bekannt) |
|---|---|---|---|---|
| iOS (iPhone 17, en) | Mediathek | 28 | 8 | 0 |
| | Serie | 15 | 2 | 0 |
| | Detailseite | 5 | 2 | 0 |
| | Einstellungen | 9 | 9 | 0 |
| tvOS (Apple TV 4K, en) | Mediathek, Detailseite | 0 | 0 | 0 |
| iOS (iPhone 18 Pro Max, de), Demo-Server, 09.11.2026 | Mediathek / Serie / Detailseite / Einstellungen | – | 13 / 3 / 4 / 11 | 0 |
| iOS (iPhone 17, de), Demo-Server, Engine-Sitzung 6 | Filterleiste / Detail mit Metadaten / Serie mit Folgentexten / gesperrt / Altersfreigabe (PIN) | – | 3 / 8 / 4 / 1 / 1 | 0 |
| tvOS (Apple TV 4K, de und en), Engine-Sitzung 6 | Einrichtungskarte "Bildrate und HDR anpassen" | – | 0 | 0 |

- „vorher“ ist der erste Lauf mit System-Grau und System-Blau.
- Demo-Server: Neu bekannt sind `serie element -` und `detail element -` ("Potentially inaccessible text" ohne
  Element). Das Audit liest die Schrift in den Demo-Postern; die Poster sind Schmuck und fuer VoiceOver ausgeblendet.
  Neu bekannt ist auch `detail text-abgeschnitten -` beim Inhaltstext: Er steht im Bildschirmfoto der App vollstaendig
  da (vier Zeilen), den Befund loest die Silbentrennung aus. Die neuen Technikzeilen (`technik:…`) erzeugen keinen
  Befund.
- Engine-Sitzung 6 (`testAuditMetadatenUndAltersfreigabe`, Demo-Server mit erfundenen Metadaten): Die
  Metadatenfelder (`meta:originaltitel`, `meta:inhalt`, `meta:besetzung` …) meldet das Audit als „Text clipped“.
  Die Rahmen sagen etwas anderes: Ihre Höhe ist Zeilen mal Zeilenhöhe, etwa Besetzung zwei Zeilen mit 40 pt (Ausgabe
  `RAHMEN` im Test). Der Befund kommt also vom Umbruch, nicht vom Kürzen. Behoben ist der Grund für die vielen Umbrüche:
  Auf dem iPhone stehen die langen Texte jetzt in voller Breite unter dem Poster, vorher in einer Spalte von 194 pt.
  Der Kontrast „Gesperrt durch die Altersfreigabe“ ist der Abschnittskopf der Liste in Systemfarbe, wie in den
  Einstellungen.
- Die FSK-Plakette ist für VoiceOver ein Element „FSK 12“ (`meta:fsk`). Die Einrichtungskarte liest Überschrift
  (Header), Satz, die Schritte einzeln („1., „Einstellungen“ öffnen“) und das Bild als Beschreibung („Bild der
  Einstellungsseite „Inhalt anpassen“: Dynamikbereich anpassen Ein, …“); der Fokus steht auf „Einstellungen öffnen“.
- Die Anzahlen schwanken zwischen Läufen um ein, zwei Befunde: Je nach Ladezustand liegen andere Poster und Kacheln im Bild.
- Auf Deutsch laufen die iOS-UI-Tests ebenfalls (MediathekTests 4/4).

## Behobene Ursachen

- **„Von vorn“ meldete „Contrast failed“:**
  - Der Knopf war **gesperrt** (`aktiv: false` in `ansicht_lesen`). tit-270 ist MPEG-2 und auf iOS ohne Umwandler nicht abspielbar. Gesperrte Knöpfe zeichnet das System grau.
  - Nach WCAG 1.4.3 sind inaktive Bedienelemente zwar vom Kontrast ausgenommen. Das Audit meldet sie trotzdem, und ein grauer Knopf „Von vorn“ sagt nicht, warum er nicht geht.
  - Jetzt steht auf iOS und macOS wie schon auf tvOS der Hinweis „Auf diesem Gerät nicht abspielbar“ in der Warnfarbe (6,1:1), mit derselben Kennung `abspielen:<datei>`. „Weiterschauen ab …“ entfällt in dem Fall.
  - `ansicht_lesen` meldet denselben Text.
  - Auf tvOS liegt der fokussierte Hinweis auf weißem Grund. Im Store-Bild gemessen hat der Text dort etwa #A63E00: tvOS schaltet den fokussierten Knopf auf das helle Schema, die Warnfarbe nimmt ihre dunkle Variante (6,1:1).
- **„Text clipped“ bei „Kapitel (12)“ und beim Hinweis:**
  - Beide waren `Label` in einer Listenzeile; das Audit meldet sie dort als abgeschnitten, obwohl der Platz reicht.
  - Jetzt steht dort ein HStack aus Symbol (für VoiceOver verborgen) und Text, und der Befund ist weg.

## Bekannte Befunde

Die folgenden Befunde bleiben bewusst. Sie stehen mit Begründung in `BarrierefreiheitTests.bekannt`.

| Bildschirm | Art | Element | Begründung |
|---|---|---|---|
| Mediathek | Kontrast | Kachelname über Poster | Das Audit misst gegen das Posterbild (Inhalt vom Server) |
| Mediathek | Text abgeschnitten | Kachelname | Nach zwei Zeilen gekürzt; der volle Name steht im VoiceOver-Label des Knopfs |
| Mediathek | Dynamic Type | Unterzeile der Weiterschauen-Kacheln | Feste Kachelbreite in der waagrechten Reihe |
| Mediathek | Element | Name/Jahr auf dem Platzhalter-Poster | Teil des Kachelknopfs (Label = Name); tritt nicht in jedem Lauf auf |
| Serie | Dynamic Type | Staffelkopf | Abschnittsköpfe von Listen deckelt das System |
| Serie | Text abgeschnitten | „Weiter mit S01E02“ | Knopftext in der Kopfzeile, voll im Label |
| Detailseite | Dynamic Type | „Kapitel (12)“, Grund „nicht abspielbar“ (caption) | Größe in der Liste vom System begrenzt |
| Einstellungen | Kontrast | „Fertig“, Abschnittsköpfe und -füße | Systemknopf (Glas) und Systemfarben der Liste |
| Einstellungen | Dynamic Type | „Fertig“, Picker-Beschriftung, Abschnittsfuß | Größe vom System begrenzt |
| Einstellungen | Text abgeschnitten | „Wie das System (…)“ | Der Picker kürzt seinen Wert im Menü |
| Server-Stand | Kontrast | Abschnittsköpfe und -füße, Werte von LabeledContent, „Aufräumen …“ | Systemfarben der Liste (nearly passed), wie Einstellungen; „Protokoll“ nur beim Rollen unter der Navigationsleiste |
| Server-Stand | Dynamic Type | LabeledContent, Schalter, Uhrzeit, Zeilen der Quelle, „Aufräumen …“ | Größe in der Liste vom System begrenzt, wie Einstellungen und Aufträge |
| Nicht abspielbar | Text abgeschnitten | zweizeiliger Abschnittsfuß (ohne Element) | System, wie Altersfreigabe |
| Detailseite | Text abgeschnitten | `meta:beschreibung` | Umbrochene Beschreibungszeile, wie `meta:*` mit Metadaten |
| Detail mit Metadaten | Text abgeschnitten | `meta:*` | Umbrochener Text, Rahmenhöhe passt zu den Zeilen (siehe oben) |
| Detail mit Metadaten | Kontrast | `meta:kopf`, `meta:originaltitel`, `meta:inhalt`, `meta:regie`, am Pi auch `meta:folge` | Der Kopf steht über dem Hintergrundbild (0,8 abgedunkelt, unscharf); der Beispielserver liefert es seit fd36184. Das Audit misst gegen die Bildebene der Zeile und meldet sogar den weißen Inhaltstext. Gemessen am Bildschirmfoto der App (09.11.2026): Nebentext 7 bis 9:1, Weiß 21:1 |
| Gesperrt | Kontrast | Abschnittskopf „Gesperrt durch die Altersfreigabe“ | Systemfarbe des Listenkopfs |
| Serie, Detail, Umwandeln (Engine 51) | Kontrast | ohne Element bzw. Überschrift „Fassung“ | Text der neuen Oberfläche über der Hintergrund-Ebene (Bild oder unscharfes Plakat unter den Verläufen des Entwurfs, links 96 %/80 % Grund). Das Audit misst gegen die Bildebene ohne die Verläufe, wie `metadaten kontrast meta`. Behoben statt eingetragen: Glasknöpfe („Von vorn“, „Kapitel“, „Merken“) liegen jetzt auf 75 % Grund unter dem Weiß-Schimmer, Staffelköpfe in `Palette.text` |
| Gesperrt, Umwandeln (Engine 51) | Text abgeschnitten | kleiner Navigationstitel „Titel (Jahr)“ | Der große Titel stand über dem Kopf der Seite, deshalb `.inline`; das System kürzt ihn, der Titel steht voll im Kopf |
| Altersfreigabe | Text abgeschnitten | Abschnittsfuß „PIN der Altersfreigabe eingeben.“ | Systemfuß der Liste |
| Filterleiste | wie Mediathek | Kacheln | dieselben Kacheln, gefiltert |
| Karte „DVD umwandeln“ | wie Detailseite | Poster, `meta:*`, Text der Karte, „Umwandeln lassen“, „Platz 2 in der Warteschlange“ | Dieselbe Detailseite; Überschrift (headline), Text (callout) und Knopf in Listenzeilen, Größe vom System begrenzt |
| Karte mit Auftrag | Kontrast | ohne Element | Das Audit nennt kein Element. Am Bildschirmfoto der App (09.11.2026, iPhone 17) stehen nur Primärtext, `nebentext` und die (für VoiceOver ausgeblendete) Sanduhr auf Weiß; vermutlich misst es die dünnen Striche des Symbols |
| Detailseite | Dynamic Type | „Von vorn“ (`abspielen:*`) | Folge mit Stand (Demo-Server, seit `testAudit` die erste Serie der Mediathek nimmt): Knopf in der Listenzeile, Größe vom System begrenzt, wie „Auftrag abbrechen“ |
| Aufträge | Dynamic Type | „Auftrag abbrechen“ | Knopf in der Listenzeile; Farbe `Color.fehler` statt Systemrot (das Audit meldete „nearly passed“) |
| Aufträge | Dynamic Type | Abschnittsfuß unter „DVDs, die für dieses Gerät umgewandelt werden müssen“ | Systemfuß der Liste, wie Einstellungen |
| Aufträge | Kontrast, Dynamic Type | Warteschlange, „Alle DVDs für dieses Gerät umwandeln …“, Umwandler-Einstellungen (Schalter „Nur nachts umwandeln“, Picker, Abschnittsfuß) | Knopf in der Listenzeile, Beschriftungen und Werte von Schalter und Picker, Abschnittsfuß: Systembestandteile der Liste, wie Einstellungen. Zwei „Contrast failed“ ohne Element: vermutlich Picker-Werte in der Systemfarbe, wie Einstellungen |
| Blatt „Alle DVDs umwandeln“ | Kontrast, Dynamic Type, Text abgeschnitten | „Abbrechen“ (Werkzeugleiste), Abschnittskopf „Nicht dabei“, -füße, „Einzeln zeigen“, „n DVD-Titel umwandeln lassen“ | Werkzeugleiste wie „Fertig“, Knöpfe in Listenzeilen, Systemköpfe und -füße der Liste |
| Serie | Dynamic Type, Text abgeschnitten | „Staffel für dieses Gerät umwandeln (3 DVDs)“ | Knopf in der Listenzeile (Größe vom System begrenzt). Der Text bricht um (`fixedSize`, 331 × 42 auf dem iPhone 17 = zwei Zeilen), das Audit meldet trotzdem „clipped“; fällt unter den bekannten Eintrag `serie text-abgeschnitten -` |

## Offen

- **macOS-UI-Tests:** Brauchen den Automation Mode. Der Owner muss ihn einmal freigeben (siehe docs/offen.md).
  Bis dahin ist macOS nur über `ansicht_lesen` geprüft, ohne Audit.
- **Echtes Gerät:** VoiceOver ist bisher nicht von Hand durchgegangen (Owner, mit Gerätetest docs/geraetetest.md).
