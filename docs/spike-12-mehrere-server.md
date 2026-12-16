# Spike 12: mehrere Server als eine Mediathek

Auftrag Engine 12, Punkt 3 (10.11.2026). Der Owner verschiebt Abbilder auf einen zweiten Rechner (Ferienhaus) mit eigenem
Server. Frage: was braucht die App, damit sie zwei gekoppelte Server als eine Mediathek zeigt? Ergebnis: ein Plan in
Stufen, eine Aufwandsschaetzung, die Minimalfassung und ein kleiner Prototyp der Serverwahl (Abschnitt 5). Zusammengefuehrt
wird noch nichts.

## 1. Befunde

Gemessen am 10.11.2026 gegen den Pi (Server 0.2.0, nur gelesen), einen lokal gebauten Server 0.2.0 aus dem Submodul
("Ferienhaus (Test)", 127.0.0.1:8798, ohne TLS, drei Filme) und den Demo-Server.

| Befund | Wert |
|---|---|
| Titel-IDs | je Server fortlaufend: Pi `tit-7`, `tit-30` … `tit-655`, zweiter Server `tit-1` … `tit-3`. **Sie kollidieren sicher**, sobald der zweite Server mehr als ein paar Titel hat. Dasselbe gilt fuer `dat-`, `fas-`, Serien-Schluessel und Profil-IDs. |
| Server-Kennung | `GET /server` liefert `server_id` (Pi `srv-57df1d4af049`, Testserver `srv-fb0b1392de6e`), stabil ueber Neustarts und Adresswechsel; die App schluesselt heute nach der **Adresse**. |
| Kopplung | je Server eigenes Token, eigene `geraet_id`, eigene Rechte, eigener Schluessel (TLS-Pin). Mit einem Token geht nur ein Server. |
| Server-Weg | eine SSE-Verbindung je Server (`GeraeteWeg`); Befehle kommen nur von dem Server, mit dem sie offen ist. |
| Profile | liegen am Server (`GET /profile`), IDs und PINs je Server; dieselbe Familie hat zwei Profillisten. |

Was die App heute schon **je Server** haelt (traegt eine Zusammenfuehrung): Katalog auf der Platte
(`Caches/Katalog/<Server>.json`), Antworten fuer Detailseite, Weiterschauen und Merkliste (`AntwortPlatte`,
`Caches/Katalog/antworten/<Server>/`), Poster (`Caches/Poster/<Server>/`), aktives Profil (`app.profil.<adresse>`),
ausstehender Fortschritt (`FortschrittMelder.ausstehend[adresse]`), Erreichbarkeit (`ServerErreichbarkeit`,
`VerbindungsWaechter`), Versatz am Server, Rechte (`Eingetragen.rechte`).

Was **nur die Titel-ID** kennt (muss den Server dazubekommen): `Oberflaeche.pfad` (`.titel(id)`, `.serie(schluessel)`),
`titelStaende`, Wiederherstellung (`Caches/Katalog/zustand.json`), Deep Links (`://titel/<id>`, `://abspielen/<id>`),
Top-Shelf-Schnappschuss (ein `server`-Feld fuer alle Eintraege), Merkliste und Weiterschauen in der Oberflaeche,
Verfuegbarkeit, naechste Folge, die Element-IDs der Steuerung (`titel:<id>`, `weiterschauen:<id>`, `abspielen:<dat>`)
und die Ein-/Ausgaben der Steuerwerkzeuge (`titel_id`).

## 2. Plan: was eine vereinte Mediathek braucht

1. **Kennungen je Server.** Intern `TitelRef(server: server_id, titel: id)` statt `String`; nach aussen (Deep Links, Top
   Shelf, Wiederherstellung) `<server_id>/<id>`. Die Steuerung behaelt `titel:<id>`, solange nur ein Server gekoppelt
   ist, und nimmt mit zweien die volle Form `titel:<server_id>/<id>` (alte Form bleibt fuer den ersten Server gueltig,
   damit Skripte nicht brechen). Schluessel der Zwischenspeicher und Einstellungen von der Adresse auf `server_id`
   umziehen (einmalige Migration beim Start; eine geaenderte IP verliert dann nichts mehr).
2. **Katalog.** `/titel` beider Server parallel, Seiten je Server mit eigenem `weiter`-Zeiger, in der App sortiert
   zusammengefuegt (k-Wege-Mischen nach der gewaehlten Sortierung). Filter und Genres gelten je Server gleich. Dubletten
   (waehrend des Umzugs liegt derselbe Film auf beiden): zusammenfassen ueber die Zuordnung (TMDB-ID) und Laufzeit, sonst
   beide zeigen mit dem Servernamen als Unterzeile. Abspielen nimmt den erreichbaren, bei beiden den mit dem Fortschritt.
3. **Weiterschauen und Merkliste.** Je Server laden (wie heute), nach `zuletzt` mischen; bei Dubletten der neuere Stand.
   Fortschritt bleibt **je Server**: gemeldet wird an den Server der gespielten Datei (FortschrittMelder ist schon so
   geschnitten, nur der Schluessel wird `server_id`). Kein Abgleich zwischen Servern in der App; fuer den Umzug hat der
   Server `exportieren`/`importieren` (Fortschritt, Zuordnungen).
4. **Suche.** Beide Server parallel mit eigener Frist; Treffer des schnelleren erscheinen sofort, die des anderen
   kommen dazu. Ein nicht erreichbarer Server liefert seine Treffer aus dem Katalog auf der Platte (gekennzeichnet).
5. **Ausfall eines Servers.** Die Erreichbarkeit ist schon je Adresse (Punkt 1 dieses Auftrags); die Leiste nennt dann
   den Server ("Ferienhaus nicht erreichbar, versuche es wieder"). Seine Titel bleiben aus dem Zwischenspeicher sichtbar,
   Abspielen zeigt die Meldung mit "Erneut versuchen". Liegt der Titel auch auf dem anderen Server (Dublette), bietet die
   Meldung "Vom anderen Server abspielen" an der gleichen Stelle an. Waehrend einer Wiedergabe wechselt die Engine den
   Server nicht von selbst (andere Datei, andere Byte-Positionen).
6. **Top Shelf.** Der Schnappschuss bekommt den Server je Eintrag (`server_id`, Links in voller Form); die Erweiterung
   liest weiter nur die Datei, kein Netz. Inhalt: das gemischte Weiterschauen (Punkt 3).
7. **Profile.** Getrennt je Server. Vereint nur, wenn auf beiden ein Profil gleichen Namens existiert (dann gemeinsam
   gewaehlt, PIN je Server); sonst bleibt die Mediathek des zweiten Servers fuer dieses Profil aus. Die Altersfreigabe
   gilt je Server (ein Kinderprofil darf am zweiten Server nicht offen sein, nur weil es dort fehlt).
8. **Server-Weg, Rechte, Pflege.** Je Server eine Kopplung und ein Server-Weg (zwei SSE-Verbindungen; beide Server
   duerfen die App steuern). Einstellungen > Server-Stand, Auftraege, Nicht abspielbar, Umwandler: mit Serverwahl oben,
   nicht vereint.

## 3. Aufwand

Geschaetzt in Sitzungen wie dieser (je etwa 300 bis 600 Werkzeugaufrufe):

| Stufe | Inhalt | Aufwand |
|---|---|---|
| A Serverwahl | Prototyp (Abschnitt 5) fertig machen: Seitenleiste (iOS/macOS) bzw. Reiter (tvOS) mit den gekoppelten Servern, Schluessel `server_id` statt Adresse mit Migration, beide Server-Wege offen, UI-Tests, Top Shelf des gewaehlten Servers | 1 bis 2 |
| B Kennungen | `TitelRef` durch Pfad, Wiederherstellung, Deep Links, Top Shelf, Steuerung (Golden, Doku), Zwischenspeicher | 2 bis 3 |
| C Zusammenfuehren | Katalog mit Seiten je Server, Suche, Weiterschauen und Merkliste gemischt, Dubletten, Profile gleichen Namens | 3 bis 5 |
| D Ausfall | Leiste je Server, Titel aus dem Zwischenspeicher gekennzeichnet, Abspielen vom anderen Server bei Dubletten | 1 bis 2 |

Zusammen 7 bis 12 Sitzungen. Server-seitig ist fuer A und B nichts noetig; fuer C hilft eine stabile Kennung je Film
in `TitelKurz` (TMDB-ID der Zuordnung oder Pruefsumme der Hauptdatei) fuer die Dubletten, sonst muss die App je Titel die
Detailseite holen.

## 4. Minimalfassung

**Stufe A: Serverwahl.** Beide Server bleiben gekoppelt, die Mediathek zeigt einen, umgeschaltet wird in der
Seitenleiste bzw. auf tvOS oben. Das deckt den Umzug ab (ein Film liegt entweder auf dem Pi oder in Ferienhaus, die
Dubletten sind voruebergehend), kostet am wenigsten und laesst B und C offen: die Kennungen kollidieren nicht, weil immer
nur ein Server sichtbar ist. Danach B, weil Top Shelf und Deep Links sonst nach einem Wechsel auf den falschen Server
zeigen; C erst, wenn der Owner beide Mediatheken dauerhaft nebeneinander nutzt.

## 5. Prototyp der Serverwahl (ueberholt durch Abschnitt 6)

Umgesetzt (Commit "Serverwahl (Prototyp, Spike 12)"):

- `ServerVerbindung.weitere`: gekoppelte Server, die gerade nicht eingetragen sind, mit eigenem Token im Schluesselbund
  (Konto `token.<adresse>`), gespeichert unter `server.weitere`. `server_verbinden` auf eine neue Adresse **parkt** den
  bisherigen gekoppelten Server, statt sein Token zu loeschen; so kommt ein zweiter mit Verbinden und Koppeln dazu.
- `umschalten(adresse)`: parkt den eingetragenen, traegt den gewaehlten ein (Token zurueck in den Hauptplatz), beendet
  den Server-Weg des alten und startet den des neuen, fragt die Rechte neu. `Oberflaeche.serverGewechselt` leert die
  Mediathek, geht in die Mediathek und laedt wie nach einer Rueckkehr; der `VerbindungsWaechter` uebernimmt den Stand des
  neuen Servers (getrennt: Leiste und Proben).
- Oberflaeche: Einstellungen > Mediathek-Server "Wechseln zu <Name>" je weiterem Server (`server_umschalten:<adresse>`).
- Steuerung: `server_umschalten` (POST /server/umschalten), `server_liste` zeigt die weiteren mit `herkunft: weiterer`.
- Testbetrieb: `-server2 <adresse> -server2-token <token>` legt einen weiteren Server nur im Speicher dazu.

Geprueft (iOS-Simulator, Steuerung):

| Fall | Ergebnis |
|---|---|
| Demo-Server eingetragen, Testserver 0.2.0 als weiterer | `server_liste`: eingetragen Mediathek, weiterer "Ferienhaus (Test)" |
| Umschalten in den Einstellungen | Mediathek zeigt `tit-1` … `tit-3` des Testservers, keine Titel des Demo-Servers; der Demo-Server ist jetzt weiterer |
| Server-Stand nach dem Umschalten | Version 0.2.0, Last, Sicherung und Quellen des Testservers |
| Umschalten auf einen Server, dessen Port zu ist (verbindung-attrappe) | sofort Mediathek aus dem Zwischenspeicher (Weiterschauen, Merkliste, Kacheln) mit Leiste, `verbindung_lesen` getrennt "Verbindung abgelehnt (-1004)"; Port auf: nach 12 s verbunden, Leiste weg |

Grenzen des Prototyps: nur der eingetragene Server hat einen Server-Weg (der geparkte kann die App nicht steuern); Top
Shelf, Deep Links und Wiederherstellung zeigen nach einem Wechsel noch mit blossen IDs (Stufe B); Schluessel nach Adresse
(eine neue IP des Servers heisst neu koppeln); keine eigene Seitenleiste, nur der Knopf in den Einstellungen; gegen den Pi
nicht geprueft (dort nichts anlegen, eine Kopplung waere ein neues Geraet am Server).

## 6. Stufe A umgesetzt (Auftrag Engine 13)

Erledigt. Was der Prototyp noch offen liess:

- **Schluessel `server_id`** statt Adresse fuer Zwischenspeicher, Poster, Profilwahl, Fortschritt, Versatz, eigene
  Auftraege, Wiederherstellung und geparktes Token (`token.<server_id>`). Alte Eintraege ziehen um, sobald die App die
  Kennung erfaehrt (`GET /server` ohne Token beim Start); eine neue Adresse desselben Servers heisst nicht mehr neu
  koppeln, `server_verbinden` zieht die Adresse nach.
- **Bildschirm `server_wahl`**: tvOS oben in der Mediathek (Knopf mit dem Namen des gezeigten Servers), iOS/macOS
  Einstellungen ▸ "Server waehlen …". Je Server Name, Adresse, Ampel (eingetragener aus dem Waechter, geparkte einmal je
  Oeffnen geprobt), "Wechseln", "Entfernen …" mit Rueckfrage, "Weiteren Server koppeln …".
- **Wechseln beendet die Wiedergabe** (Stand geht noch an den alten Server) und schliesst die Einstellungen.
- **Entfernen** loescht Token und alles Lokale dieses Servers (auch ausstehenden Fortschritt, die Rueckfrage nennt die
  Zahl); ueber die Steuerung nur Vorschau (`server_entfernen`), `aktivieren server_entfernen:<k>` antwortet 409.
- **Bonjour**: gekoppelte Server tragen in der Suche "aktiv" bzw. "gekoppelt", Antippen schaltet um statt neu zu koppeln
  (der TXT-Eintrag hat keine `server_id`; Abgleich ueber die Adresse, nach dem Verbinden ueber die Kennung).
- Werkzeuge `server_liste` (mit `server_id`, `schluessel`, `ampel`), `server_umschalten` (Adresse oder `server_id`),
  `server_entfernen` (Vorschau); Bildschirm `server_wahl` in `ansicht_navigieren`; Texte de/en.

Geprueft (Simulator, Demo-Server 1.0.0-entwurf.1 und lokal gebauter Server 0.2.0 "Ferienhaus (Test)"):

| Fall | Ergebnis |
|---|---|
| UI-Test iOS `ServerwahlTests` | zwei Server mit Ampel gruen, Wechseln zeigt nur `tit-1`/`tit-3`, Entfernen abbrechen laesst beide stehen, Bestaetigen entfernt und zeigt wieder den Demo-Server (95 s, gruen) |
| UI-Test tvOS `ServerwahlTests` | Fernbedienung hoch/rechts zu "Server", runter zu "Wechseln", Kopfzeile nennt den neuen Server |
| Umzug Adresse → `server_id` | Server aus, App startet mit Katalog unter `http___127_0_0_1_8798`; Server an: Dateien und `app.profil` unter `srv-fb0b1392de6e` |
| Steuerung | `server_liste` beide mit Kennung und Ampel, `server_entfernen` Vorschau, `aktivieren server_entfernen:…` 409 |

Grenzen: nur der eingetragene Server hat einen Server-Weg; Top Shelf und Deep Links tragen blosse IDs (Stufe B), die
Wiederherstellung greift nach einem Wechsel nicht; am Pi nicht geprueft (keine zweite Kopplung dort anlegen), das macht
der Owner in Lauf AJ (`docs/geraetetest.md`). Naechste Stufe: B.

## 7. Stufe B umgesetzt (Auftrag Engine 14)

Erledigt, schlanker als in Abschnitt 2 Punkt 1 geplant: solange die Mediathek immer nur einen Server zeigt (Stufe A),
brauchen Oberflaeche und Steuerung intern keine `TitelRef`; die IDs gelten fuer den eingetragenen Server. Nach aussen
tragen Links den Server:

- **Deep Links** `titel`, `serie`, `abspielen` mit `server=<server_id>` als Abfrageparameter (nicht als Pfad
  `<server_id>/<id>`): aeltere Links ohne ihn bleiben gueltig (eingetragener Server), andere Ziele tragen ihn nie.
  `AnsichtLink.text(schema:server:)`, `AnsichtLink.server(_:)`.
- **Link auf einen anderen gekoppelten Server** schaltet um (wie "Wechseln"); laeuft eine Wiedergabe, fragt die App
  ("Zu <Server> wechseln?", Elemente `link_rueckfrage`, `link_wechseln`, `link_abbrechen`). Unbekannter Server: 404.
- **Top Shelf**: Schnappschuss und Eintraege mit `serverID`, Links mit `server=`; die Erweiterung liest weiter nur die
  Datei. Ein Tipp auf eine Kachel des vorigen Servers (der Schnappschuss wird nach einem Wechsel neu geschrieben, bis
  dahin zeigt die Top Shelf noch die alten) fuehrt auf den richtigen Server.
- **Wiederherstellung**: gehoert der Stand zu einem anderen gekoppelten Server, schaltet die App beim Start dorthin
  (ohne Rueckfrage, beim Start laeuft nichts) und stellt Pfad und Karte her.

Geprueft (iOS-Simulator, Demo-Server `srv-beispiel` und lokaler Server 0.2.0 `srv-fb0b1392de6e`):

| Fall | Ergebnis |
|---|---|
| `link_oeffnen ://titel/tit-1?server=srv-fb0b…` mit Demo eingetragen | umgeschaltet, Detailseite "Langer Abend (2020)" |
| `?server=srv-gibtsnicht` | 404 `nicht_gefunden`, nichts umgeschaltet |
| Link auf den Demo-Server waehrend einer Wiedergabe am zweiten | Rueckfrage; Abbrechen: Wiedergabe laeuft weiter; Wechseln: Titel auf dem Demo-Server |
| Wiedergabe am zweiten Server, App beendet, Start mit `-server` Demo und `-wiederherstellen an` | umgeschaltet auf `srv-fb0b…`, Karte "Weiterschauen bei 0:39?" |
| UI-Test `ServerwahlTests` (iOS) | `testLinkMitServer` und `testWechselnUndEntfernen` gruen |

Befund dabei: die Rueckfrage als SwiftUI-`alert` setzte beim Antippen von "Wechseln" erst die Bindung zurueck und
dann die Knopfaktion, die die Rueckfrage nicht mehr fand; jetzt mit `presenting:`. Steuerung: `server_umschalten`,
`link_oeffnen` und die Element-IDs bleiben ohne Server (`titel:<id>` gilt fuer den eingetragenen); die volle Form
`titel:<server_id>/<id>` braucht erst Stufe C, wenn zwei Mediatheken nebeneinander stehen. Am Pi nicht geprueft (keine
zweite Kopplung dort), das macht der Owner in Lauf AK.
