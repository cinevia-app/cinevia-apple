#!/usr/bin/env python3
"""Verbindung zur Steuerung der App (/api/v1), gemeinsam fuer geraetetest-steuerung.py und cockpit.py.

- `Steuerung`: REST mit Bearer-Token; bei https wird das selbst signierte Zertifikat der App ueber seinen
  SHA-256-Fingerabdruck festgenagelt (hex, Doppelpunkte egal). Ohne Fingerabdruck nennt sie den gesehenen und bricht ab.
- `token_besorgen`: --token, gemerktes Token aus der Zustandsdatei (0600, je Adresse und Fingerabdruck) oder Kopplung
  per PIN. Das Token steht nie auf stdout.
- `Steuerung.verbindung()`: http.client-Verbindung fuer lange Sitzungen (Cockpit); prueft den Fingerabdruck bei
  JEDEM Verbindungsaufbau, nicht nur beim ersten.

Nur Python-Standardbibliothek.
"""
import hashlib, http.client, json, os, re, socket, ssl, subprocess, time, urllib.error, urllib.parse, urllib.request


class Abbruch(Exception):
    pass


def fp_norm(s):
    return re.sub(r"[^0-9a-f]", "", (s or "").lower())


class Steuerung:
    """REST der App (/api/v1) mit Token; bei https Zertifikat per Fingerabdruck festgenagelt."""

    def __init__(self, adresse, fingerabdruck=None):
        self.adresse = adresse.rstrip("/")
        self.token = None
        self.ctx = None
        u = urllib.parse.urlparse(self.adresse)
        if u.scheme == "https":
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            gesehen = self.zertifikat_fp(u.hostname, u.port or 443, ctx)
            if not fingerabdruck:
                raise Abbruch("Zertifikat der App: %s\nMit den Einstellungen der App (API & MCP) vergleichen und mit "
                              "--fingerabdruck %s erneut starten." % (gesehen, gesehen))
            if fp_norm(fingerabdruck) != gesehen:
                raise Abbruch("Fingerabdruck passt nicht: erwartet %s, gesehen %s" % (fp_norm(fingerabdruck), gesehen))
            self.ctx = ctx
        self.fingerabdruck = fp_norm(fingerabdruck) if fingerabdruck else None
        # 503 app_antwortet_nicht (Hauptthread 5 s ohne Antwort) bzw. app_haengt (Frist des Werkzeugs): "App haengt"
        # mit Zeitpunkt (docs/steuerung.md "Fehler", W20 in docs/engine-nebenlaeufigkeit.md)
        self.haenger = []

    @staticmethod
    def zertifikat_fp(host, port, ctx):
        with socket.create_connection((host, port), timeout=10) as s:
            with ctx.wrap_socket(s, server_hostname=host) as t:
                return hashlib.sha256(t.getpeercert(binary_form=True)).hexdigest()

    def roh(self, methode, pfad, koerper=None, abfrage=None, token=True, zeit=40):
        url = self.adresse + "/api/v1" + pfad + ("?" + urllib.parse.urlencode(abfrage) if abfrage else "")
        daten = json.dumps(koerper).encode() if koerper is not None else None
        r = urllib.request.Request(url, data=daten, method=methode)
        if token and self.token:
            r.add_header("Authorization", "Bearer " + self.token)
        if daten is not None:
            r.add_header("Content-Type", "application/json")
        for versuch in range(4):
            try:
                with urllib.request.urlopen(r, context=self.ctx, timeout=zeit) as a:
                    return a.status, dict(a.headers), a.read()
            except urllib.error.HTTPError as f:
                if f.code == 429 and versuch < 3:
                    time.sleep(1.5)
                    continue
                inhalt = f.read()
                if f.code == 503:
                    try:
                        p = json.loads(inhalt)
                    except ValueError:
                        p = {}
                    code = p.get("code") if isinstance(p, dict) else None
                    if code in ("app_antwortet_nicht", "app_haengt"):
                        self.app_haengt(methode, pfad, code, p.get("detail", ""))
                        if versuch < 3:
                            time.sleep(min(10, int(f.headers.get("Retry-After") or 5)))
                            continue
                return f.code, dict(f.headers), inhalt
            except (urllib.error.URLError, socket.timeout, ConnectionError) as f:
                if versuch < 3:
                    time.sleep(2)
                    continue
                return 0, {}, str(f).encode()
            except http.client.IncompleteRead as f:
                # Befund iPad 6: Antwort ueber TLS im WLAN abgeschnitten (App vor dem sanften Schliessen der Verbindung).
                # Lesende Anfragen noch einmal; schreibende nicht (sie koennten schon gewirkt haben)
                self.abgeschnitten = getattr(self, "abgeschnitten", 0) + 1
                print("  (Antwort %s %s abgeschnitten: %s Byte gelesen, %s fehlen%s)" % (
                    methode, pfad, len(f.partial), f.expected, ", neuer Versuch" if methode in ("GET", "HEAD") and versuch < 3 else ""),
                      flush=True)
                if methode in ("GET", "HEAD") and versuch < 3:
                    time.sleep(1)
                    continue
                return 0, {}, ("IncompleteRead: %s Byte gelesen, %s fehlen" % (len(f.partial), f.expected)).encode()

    def app_haengt(self, methode, pfad, code, detail):
        zeit = time.strftime("%H:%M:%S")
        self.haenger.append({"zeit": zeit, "code": code, "methode": methode, "pfad": pfad, "detail": detail})
        print("  APP HAENGT %s: %s %s -> 503 %s (%s)" % (zeit, methode, pfad, code, detail), flush=True)

    def haenger_text(self):
        return "; ".join("%s %s %s %s" % (h["zeit"], h["code"], h["methode"], h["pfad"]) for h in self.haenger[:8]) + \
            (" ..." if len(self.haenger) > 8 else "")

    def json(self, methode, pfad, koerper=None, abfrage=None, token=True):
        s, _, d = self.roh(methode, pfad, koerper, abfrage, token)
        try:
            return s, (json.loads(d) if d else None)
        except ValueError:
            return s, {"roh": d[:300].decode(errors="replace")}


def token_besorgen(st, a, neu=False):
    """--token, gemerktes Token aus --zustand oder Kopplung per PIN (neu: gemerktes nicht versuchen)."""
    if a.token and not neu:
        st.token = a.token
        return "Argument"
    schluessel = "%s|%s" % (st.adresse, st.fingerabdruck or "-")
    zustand = {}
    if os.path.exists(a.zustand):
        zustand = json.load(open(a.zustand))
    if zustand.get(schluessel) and not neu:
        st.token = zustand[schluessel]
        s, _ = st.json("GET", "/zustand")
        if s == 200:
            return "gemerkt"
        print("Gemerktes Token gilt nicht mehr (Status %s), neue Kopplung." % s)
        st.token = None
    s, d = st.json("POST", "/pairing", {"geraet_name": a.geraet_name, "geraet_art": "rechner", "plattform": "macos"}, token=False)
    if s not in (200, 201) or not d or "id" not in d:
        raise Abbruch("Kopplung anfragen: Status %s %s" % (s, d))
    if st.fingerabdruck and d.get("fingerabdruck") and fp_norm(d["fingerabdruck"]) != st.fingerabdruck:
        raise Abbruch("Kopplung nennt einen anderen Fingerabdruck als das Zertifikat")
    pin = None
    if a.pin_befehl:
        # Die App schreibt die PIN alle 250 ms; erst warten, dann zwei gleiche Lesungen
        time.sleep(1)
        vorher = None
        for _ in range(20):
            r = subprocess.run(a.pin_befehl, shell=True, capture_output=True, text=True)
            m = re.search(r"\b(\d{6})\b", r.stdout)
            if m and m.group(1) == vorher:
                pin = vorher
                break
            vorher = m.group(1) if m else None
            time.sleep(0.5)
    if not pin:
        pin = input("PIN vom Bildschirm der App (6 Ziffern): ").strip()
    s, e = st.json("POST", "/pairing/%s/bestaetigen" % d["id"], {"code": pin}, token=False)
    if s not in (200, 201) or not e or not e.get("token"):
        raise Abbruch("Kopplung bestaetigen: Status %s %s" % (s, {k: v for k, v in (e or {}).items() if k != "token"}))
    st.token = e["token"]
    zustand[schluessel] = st.token
    os.makedirs(os.path.dirname(os.path.abspath(a.zustand)), exist_ok=True)
    fd = os.open(a.zustand, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(zustand, f, indent=1)
    return "Kopplung (PIN)"


class _FestgenagelteVerbindung(http.client.HTTPSConnection):
    """HTTPS, das nach dem Handshake den SHA-256 des Zertifikats mit dem erwarteten vergleicht."""

    def __init__(self, host, port, ctx, fingerabdruck, timeout):
        super().__init__(host, port, context=ctx, timeout=timeout)
        self._fingerabdruck = fingerabdruck

    def connect(self):
        super().connect()
        gesehen = hashlib.sha256(self.sock.getpeercert(binary_form=True)).hexdigest()
        if gesehen != self._fingerabdruck:
            self.close()
            raise Abbruch("Fingerabdruck passt nicht mehr: erwartet %s, gesehen %s" % (self._fingerabdruck, gesehen))


def verbindung(st, zeit=20):
    """Neue http.client-Verbindung zur App (Keep-Alive moeglich); bei https bei jedem Aufbau festgenagelt."""
    u = urllib.parse.urlparse(st.adresse)
    if u.scheme == "https":
        return _FestgenagelteVerbindung(u.hostname, u.port or 443, st.ctx, st.fingerabdruck, zeit)
    return http.client.HTTPConnection(u.hostname, u.port or 80, timeout=zeit)
