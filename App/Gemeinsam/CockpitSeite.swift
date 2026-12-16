// ERZEUGT von werkzeuge/cockpit-seite.py aus werkzeuge/cockpit/ -- nicht von Hand aendern.
// Nur im Testbetrieb: der Kundenbuild enthaelt die Seite nicht und liefert /cockpit/ nicht aus.
// swiftlint:disable all
#if DEBUG || TESTBETRIEB
import FilmhortSteuerung

enum CockpitSeite {
    static let dateien: [String: SteuerSeite] = [
        "index.html": SteuerSeite(mime: "text/html; charset=utf-8", text: #"""
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>Cinevia Cockpit</title>
<link rel="stylesheet" href="cockpit.css">
</head>
<body>
<header>
  <strong>Cockpit</strong>
  <span id="geraet">verbinde …</span>
  <span id="pfad"></span>
  <span id="verbindung" role="status" hidden></span>
  <span id="meldung" role="status"></span>
</header>

<section id="anmeldung" hidden>
  <h2>Zugang</h2>
  <p>Diese Seite kommt aus der App (Testbetrieb). Das Token bleibt nur in diesem Tab (sessionStorage).</p>
  <p><label>Token <input id="token" type="password" autocomplete="off" spellcheck="false"></label>
     <button id="token_nehmen">Verbinden</button></p>
  <p>Oder koppeln: <button id="koppeln">Kopplung anfragen</button>
     <label>PIN vom Bildschirm <input id="pin" inputmode="numeric" maxlength="6" size="6" autocomplete="off"></label>
     <button id="pin_senden" disabled>Bestaetigen</button></p>
  <p id="anmeldung_meldung"></p>
</section>

<main id="haupt" hidden>
  <section id="links">
    <div id="bildleiste">
      <label>Takt <select id="takt">
        <option value="auto" selected>automatisch (Menue 2/s, Film 1/s)</option>
        <option value="0">nur nach Befehlen</option>
        <option value="0.5">alle 2 s</option><option value="1">1/s</option><option value="2">2/s</option>
        <option value="5">5/s</option><option value="99">so schnell es geht</option></select></label>
      <label>Breite <select id="breite"><option>480</option><option selected>960</option><option>1280</option><option value="0">voll</option></select></label>
      <label>Format <select id="format"><option value="auto" selected>automatisch</option><option value="png">PNG</option><option value="jpeg">JPEG</option></select></label>
      <button id="anhalten" aria-pressed="false">Bild anhalten</button>
      <button id="einbild">Ein Bild</button>
      <button id="systembild" hidden>Systembild</button>
      <span id="bildzahlen"></span>
    </div>
    <div id="buehne" tabindex="0" aria-label="Bild der App; Pfeile bewegen den Fokus, Enter aktiviert">
      <img id="bild" alt="Bild der App">
      <div id="fokusrahmen" hidden></div>
      <div id="zeiger" hidden></div>
    </div>
    <p id="bildhinweis"></p>
    <div id="tasten">
      <button data-ansicht='{"bildschirm":"zurueck"}' title="Esc">Zurück</button>
      <button data-fokus="links" title="Pfeil links">←</button>
      <button data-fokus="hoch" title="Pfeil hoch">↑</button>
      <button data-fokus="runter" title="Pfeil runter">↓</button>
      <button data-fokus="rechts" title="Pfeil rechts">→</button>
      <button id="ok" title="Enter">OK</button>
      <span class="trenner"></span>
      <button id="pause" title="Leertaste">Pause/Weiter</button>
      <button data-relativ="-60">−60 s</button>
      <button data-relativ="-10" title="J">−10 s</button>
      <button data-relativ="10" title="L">+10 s</button>
      <button data-relativ="60">+60 s</button>
      <span class="trenner"></span>
      <button data-ansicht='{"bildschirm":"mediathek"}'>Mediathek</button>
      <button data-ansicht='{"bildschirm":"einstellungen"}'>Einstellungen</button>
      <button id="hud">HUD</button>
      <button id="export">Diagnose exportieren</button>
    </div>
    <div id="fernbedienung" hidden>
      <span>Fernbedienung (pyatv):</span>
      <button data-pyatv="left">◀</button><button data-pyatv="up">▲</button><button data-pyatv="down">▼</button>
      <button data-pyatv="right">▶</button><button data-pyatv="select">Auswahl</button><button data-pyatv="menu">Menü</button>
      <button data-pyatv="home">Home</button><button data-pyatv="play_pause">Play/Pause</button>
      <label><input type="checkbox" id="pyatv_tasten"> Pfeile, Enter und Esc der Tastatur als echte Tasten senden</label>
    </div>
    <div id="unten">
      <div><h2>Zustand</h2><dl id="zustand"></dl></div>
      <div><h2>HUD-Zahlen</h2><dl id="hudzahlen"></dl></div>
      <div id="protokollkasten"><h2>Protokoll <label><input type="checkbox" id="protokoll_alles"> auch Abfragen des Cockpits</label></h2>
        <ol id="protokoll"></ol></div>
    </div>
  </section>
  <aside id="rechts">
    <h2><span id="bildschirm"></span> <span id="titel"></span></h2>
    <p id="ansichthinweis"></p>
    <p><input id="filter" type="search" placeholder="Elemente filtern" aria-label="Elemente filtern">
       <span class="klein">Klick = aktivieren, Alt-Klick = Fokus</span></p>
    <ul id="elemente"></ul>
  </aside>
</main>
<script src="cockpit.js"></script>
</body>
</html>
"""#),
        "cockpit.css": SteuerSeite(mime: "text/css; charset=utf-8", text: #"""
:root { color-scheme: dark; --grund: #15171a; --flaeche: #1f2226; --rand: #353a41; --text: #e6e8eb; --leise: #9aa3ad;
        --akzent: #ffb224; --fokus: #3dd68c; --fehler: #ff6b6b; }
* { box-sizing: border-box; }
html, body { height: 100%; margin: 0; }
body { background: var(--grund); color: var(--text); font: 13px/1.4 -apple-system, system-ui, sans-serif; display: flex; flex-direction: column; }
header { display: flex; gap: 16px; align-items: baseline; padding: 6px 12px; border-bottom: 1px solid var(--rand); flex-wrap: wrap; }
#pfad { color: var(--leise); font-family: ui-monospace, Menlo, monospace; font-size: 12px; }
#meldung { margin-left: auto; color: var(--akzent); max-width: 60%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
#meldung.fehler { color: var(--fehler); }
#verbindung { color: var(--fehler); font-weight: 600; white-space: nowrap; }
main { flex: 1; min-height: 0; display: grid; grid-template-columns: minmax(0, 1fr) 380px; }
main[hidden], section[hidden] { display: none; }
#links { padding: 8px 12px; overflow: auto; min-width: 0; }
#rechts { border-left: 1px solid var(--rand); padding: 8px 12px; overflow: auto; }
#anmeldung { padding: 16px; max-width: 640px; }
h2 { font-size: 13px; margin: 0 0 6px; color: var(--leise); font-weight: 600; }
button, select, input { font: inherit; color: var(--text); background: var(--flaeche); border: 1px solid var(--rand); border-radius: 5px; padding: 3px 8px; }
button { cursor: pointer; }
button:hover { border-color: var(--leise); }
button:focus-visible, select:focus-visible, input:focus-visible, #buehne:focus-visible { outline: 2px solid var(--akzent); outline-offset: 1px; }
button[aria-pressed="true"] { background: var(--akzent); color: #000; }
button:disabled { opacity: .45; cursor: default; }
#bildleiste, #tasten, #fernbedienung { display: flex; gap: 6px; align-items: center; flex-wrap: wrap; margin: 6px 0; }
#bildzahlen { color: var(--leise); font-variant-numeric: tabular-nums; }
.trenner { width: 10px; }
#buehne { position: relative; background: #000; border: 1px solid var(--rand); line-height: 0; display: inline-block; max-width: 100%; min-width: 320px; min-height: 180px; }
#bild { max-width: 100%; max-height: 62vh; display: block; }
#fokusrahmen { position: absolute; border: 2px solid var(--fokus); box-shadow: 0 0 0 1px #000; pointer-events: none; border-radius: 3px; }
#zeiger { position: absolute; border: 1px dashed var(--akzent); pointer-events: none; }
#bildhinweis, #ansichthinweis, .klein { color: var(--leise); font-size: 12px; margin: 4px 0; overflow-wrap: anywhere; }
#unten { display: grid; grid-template-columns: 240px 260px minmax(0, 1fr); gap: 16px; margin-top: 8px; }
dl { margin: 0; display: grid; grid-template-columns: auto 1fr; gap: 1px 8px; font-size: 12px; }
dt { color: var(--leise); }
dd { margin: 0; font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
#protokoll { margin: 0; padding: 0; list-style: none; font: 11px/1.35 ui-monospace, Menlo, monospace; max-height: 220px; overflow: auto; }
#protokoll li { white-space: pre-wrap; overflow-wrap: anywhere; }
#protokoll li.warnung { color: var(--akzent); }
#protokoll li.fehler { color: var(--fehler); }
#protokollkasten h2 label { font-weight: 400; margin-left: 12px; }
#elemente { list-style: none; margin: 0; padding: 0; }
#elemente li { border: 1px solid transparent; border-radius: 4px; padding: 2px 6px; cursor: pointer; display: grid; grid-template-columns: 1fr; }
#elemente li:hover { background: var(--flaeche); }
#elemente li.inaktiv { opacity: .5; }
#elemente li.fokus { border-color: var(--fokus); }
#elemente li.auswahl { background: #2a2f36; }
#elemente .id { font: 11px ui-monospace, Menlo, monospace; color: var(--leise); overflow-wrap: anywhere; }
#elemente .details { color: var(--leise); font-size: 11px; overflow-wrap: anywhere; }
#filter { width: 100%; margin-bottom: 4px; }
@media (max-width: 1000px) { main { grid-template-columns: 1fr; } #rechts { border-left: 0; border-top: 1px solid var(--rand); } #unten { grid-template-columns: 1fr; } }
"""#),
        "cockpit.js": SteuerSeite(mime: "text/javascript; charset=utf-8", text: #"""
// Cockpit der App: Bild sehen, Elemente bedienen, Zustand lesen. Zwei Betriebsarten, eine Seite:
//  - "mac": geliefert von werkzeuge/cockpit.py; das Skript setzt das Token, der Browser kennt es nicht (Cookie der Sitzung).
//  - "app": geliefert von der App selbst (nur Testbetrieb, /cockpit/); das Token steht nur in sessionStorage dieses Tabs.
// Alles, was von App oder Server kommt (Titel, Texte, Protokoll), sind Daten: nur ueber textContent ins DOM, nie als HTML.
"use strict";
(() => {
  const $ = (id) => document.getElementById(id);
  const API = "/api/v1";
  // "app" setzt werkzeuge/cockpit-seite.py in der Kopie, die die App ausliefert (dann keine Anfrage an lokal/info, die
  // App kennt es nicht: 404 in der Konsole); sonst wie bisher an lokal/info erkennen
  const BETRIEB = "app";
  // Zurueckweichen, wenn das Geraet nicht antwortet (App beendet, Netz weg): naechster Versuch nach 1 s, 2 s, 5 s, dann
  // alle 10 s; vorher fragte die Seite rund alle 100 ms weiter an
  const RUECKZUG_MS = [1000, 2000, 5000, 10000];
  const S = {
    modus: "mac", token: null, lokal: {}, geraet: null, ansicht: null, zustand: null,
    angehalten: false, bildLaeuft: false, bildUrl: null, bildZeit: 0, jpeg: null, fokusBewegen: null,
    kopplung: null, hud: false, letzteBilder: [], gedrosseltBis: 0,
    verloren: { seit: 0, versuche: 0, naechster: 0, unterwegs: false },
  };

  // --- Verbindung: verloren, Zurueckweichen, wieder da
  function darfAnfragen() {
    const v = S.verloren;
    return !v.seit || (!v.unterwegs && performance.now() >= v.naechster);
  }

  function verbindungVerloren() {
    const v = S.verloren, jetzt = performance.now();
    if (!v.seit) v.seit = jetzt;
    v.naechster = jetzt + RUECKZUG_MS[Math.min(v.versuche, RUECKZUG_MS.length - 1)];
    v.versuche += 1;
    zeigeVerbindung();
  }

  function verbindungDa() {
    if (!S.verloren.seit) return;
    S.verloren = { seit: 0, versuche: 0, naechster: 0, unterwegs: false };
    zeigeVerbindung();
    melde("Verbindung wieder da");
  }

  function zeigeVerbindung() {
    const v = S.verloren, e = $("verbindung");
    if (!v.seit) { e.hidden = true; e.textContent = ""; return; }
    const weg = Math.round((performance.now() - v.seit) / 1000);
    const rest = Math.max(0, Math.ceil((v.naechster - performance.now()) / 1000));
    e.hidden = false;
    e.textContent = "Geraet nicht erreichbar seit " + weg + " s · " +
      (v.unterwegs ? "versuche …" : "naechster Versuch in " + rest + " s") + " (" + v.versuche + ". Fehlschlag)";
  }
  setInterval(() => { if (S.verloren.seit) zeigeVerbindung(); }, 1000);

  // --- Anfragen
  async function api(methode, pfad, koerper, roh) {
    const kopf = {};
    if (S.token) kopf["Authorization"] = "Bearer " + S.token;
    if (koerper !== undefined) kopf["Content-Type"] = "application/json";
    if (!darfAnfragen()) throw new Error("Geraet nicht erreichbar, naechster Versuch folgt");
    const probe = !!S.verloren.seit;
    if (probe) { S.verloren.unterwegs = true; zeigeVerbindung(); }
    let a;
    try {
      a = await fetch(API + pfad, { method: methode, headers: kopf, cache: "no-store", credentials: "same-origin",
                                    body: koerper !== undefined ? JSON.stringify(koerper) : undefined });
    } catch (f) {
      S.verloren.unterwegs = false;
      verbindungVerloren();
      throw f;
    }
    S.verloren.unterwegs = false;
    // Ueber werkzeuge/cockpit.py kommt ein verlorenes Geraet als 502 (app_nicht_erreichbar, fingerabdruck) zurueck
    if (a.status === 502 && S.modus === "mac") verbindungVerloren(); else verbindungDa();
    if (roh) return a;
    let d = null;
    try { d = await a.json(); } catch (_) { d = null; }
    return { status: a.status, ok: a.ok, d: d || {} };
  }

  function melde(text, fehler) {
    const m = $("meldung");
    m.textContent = text || "";
    m.classList.toggle("fehler", !!fehler);
    if (text) { clearTimeout(melde.t); melde.t = setTimeout(() => { m.textContent = ""; }, fehler ? 9000 : 4000); }
  }

  function problem(a) {
    const d = a.d || {};
    return (d.code || "Status " + a.status) + (d.detail ? ": " + d.detail : "");
  }

  // --- Befehle (jeder Befehl holt danach sofort ein Bild und die Ansicht)
  async function befehl(text, methode, pfad, koerper) {
    let a;
    try { a = await api(methode, pfad, koerper); } catch (f) { melde(text + ": " + f, true); return null; }
    if (!a.ok) { melde(text + " → " + problem(a), true); nachBefehl(); return null; }
    melde(text + (a.d.hinweis ? " · " + a.d.hinweis : ""));
    if (a.d.elemente) zeigeAnsicht(a.d);
    nachBefehl();
    return a.d;
  }

  function nachBefehl() {
    bildJetzt();
    setTimeout(leseAnsicht, 150);
    setTimeout(bildJetzt, 500);
  }

  const navigiere = (text, was) => befehl(text, "POST", "/ansicht", was);
  const steuere = (text, was) => befehl(text, "POST", "/befehle", was);

  function fokusId() {
    const a = S.ansicht || {};
    return a.fokus || a.auswahl || null;
  }

  async function fokusBewegen(richtung) {
    if (S.fokusBewegen !== false) {
      let a;
      try { a = await api("POST", "/ansicht/fokus", { richtung }); } catch (f) { melde("Fokus " + richtung + ": " + f, true); return; }
      if (a.status !== 404 && a.status !== 405) {
        S.fokusBewegen = true;
        if (!a.ok) melde("Fokus " + richtung + " → " + problem(a), true);
        else melde("Fokus " + richtung + ": " + (a.d.fokus || "-") + (a.d.hinweis ? " · " + a.d.hinweis : ""));
        nachBefehl();
        return;
      }
      S.fokusBewegen = false;   // App vor Build 12: Ersatz nach der Reihenfolge der Elemente
    }
    const e = ((S.ansicht || {}).elemente || []).filter((x) => x.aktiv !== false && x.art !== "text");
    if (!e.length) return;
    const i = e.findIndex((x) => x.id === fokusId());
    const schritt = (richtung === "rechts" || richtung === "runter") ? 1 : -1;
    const ziel = e[Math.max(0, Math.min(e.length - 1, (i < 0 ? (schritt > 0 ? -1 : e.length) : i) + schritt))];
    await navigiere("Fokus (Reihenfolge) " + ziel.id, { fokus: ziel.id });
  }

  function aktiviereFokus() {
    const id = fokusId();
    if (!id) { melde("Kein Fokus bekannt; ein Element rechts anklicken.", true); return; }
    navigiere("aktivieren " + id, { aktivieren: id });
  }

  function pauseWeiter() {
    const st = (S.zustand || {}).status;
    if (st === "spielt" || st === "puffert") steuere("Pause", { befehl: "pause" });
    else if (st === "pausiert") steuere("Weiter", { befehl: "weiter" });
    else melde("Keine Wiedergabe offen.", true);
  }

  async function pyatv(taste) {
    try {
      const a = await fetch("lokal/pyatv", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ taste }) });
      const d = await a.json().catch(() => ({}));
      melde(a.ok ? "Taste " + taste + " (" + d.ms + " ms)" : "pyatv " + taste + " → " + (d.detail || a.status), !a.ok);
    } catch (f) { melde("pyatv: " + f, true); }
    nachBefehl();
  }

  // --- Bild
  function takt() {
    const w = $("takt").value;
    if (w !== "auto") return parseFloat(w);
    const b = (S.ansicht || {}).bildschirm;
    return b === "wiedergabe" ? 1 : 2;
  }

  async function bildJetzt() {
    if (S.bildLaeuft || (S.modus === "app" && !S.token) || !darfAnfragen()) return;
    S.bildLaeuft = true;
    try {
      const p = new URLSearchParams();
      const breite = parseInt($("breite").value, 10);
      if (breite) p.set("max_breite", String(breite));
      const wunsch = $("format").value;
      const jpeg = wunsch === "jpeg" || (wunsch === "auto" && S.jpeg !== false);
      if (jpeg) { p.set("format", "jpeg"); p.set("qualitaet", "0.6"); }
      const beginn = performance.now();
      const a = await api("GET", "/ansicht/bild?" + p, undefined, true);
      const typ = a.headers.get("Content-Type") || "";
      if (a.ok && typ.startsWith("image/")) {
        const blob = await a.blob();
        const ms = performance.now() - beginn;
        if (jpeg) S.jpeg = true;
        const url = URL.createObjectURL(blob);
        const alt = S.bildUrl;
        $("bild").src = url;
        S.bildUrl = url;
        if (alt) setTimeout(() => URL.revokeObjectURL(alt), 1000);
        const jetzt = performance.now();
        S.letzteBilder.push(jetzt);
        S.letzteBilder = S.letzteBilder.filter((t) => jetzt - t < 5000);
        const appMs = a.headers.get("X-Bild-Ms");
        $("bildzahlen").textContent = Math.round(ms) + " ms" + (appMs ? " (App " + appMs + " ms)" : "") + " · " +
          (blob.size / 1024).toFixed(0) + " KiB · " + typ.replace("image/", "").toUpperCase() + " · " +
          (S.letzteBilder.length / 5).toFixed(1) + " Bilder/s";
        const hinweis = a.headers.get("X-Bild-Hinweis");
        $("bildhinweis").textContent = (hinweis ? decodeURIComponent(hinweis) + " · " : "") + (a.headers.get("X-Ansicht-Link") || "");
        S.bildZeit = jetzt;
      } else {
        let d = {};
        try { d = await a.json(); } catch (_) { /* kein JSON */ }
        if (jpeg && wunsch === "auto" && S.jpeg === null && a.status === 400) {
          S.jpeg = false;   // App vor Build 12 kennt format nicht: PNG
        } else if (a.status === 429) {
          // Haeufige Bilder brauchen die Rolle steuern (ab Build 12) oder das Rate-Limit greift: langsamer
          S.gedrosseltBis = performance.now() + 1000 * (parseInt(a.headers.get("Retry-After") || "2", 10) || 2);
          if (d.code === "bild_zu_haeufig" && $("takt").value !== "1") { $("takt").value = "1"; }
          melde("Bild → " + (d.code || 429) + (d.detail ? ": " + d.detail : ""), true);
        } else {
          $("bildzahlen").textContent = "kein Bild: " + (d.code || "Status " + a.status);
          $("bildhinweis").textContent = d.detail || "";
        }
      }
    } catch (f) {
      $("bildzahlen").textContent = "kein Bild: " + f;
    } finally {
      S.bildLaeuft = false;
    }
  }

  function bildSchleife() {
    const t = takt();
    const jetzt = performance.now();
    if (!S.angehalten && !document.hidden && t > 0 && jetzt >= S.gedrosseltBis && jetzt - S.bildZeit >= 1000 / t - 15) bildJetzt();
    setTimeout(bildSchleife, t >= 5 ? 30 : 100);
  }

  // Rahmen beziehen sich auf das Fenster (fenster_breite/_hoehe, Build 12); breite/hoehe nennen die Flaeche der
  // Ansicht (tvOS ohne Sicherheitsrand) und sind nur der Ersatz.
  function fenster() {
    const a = S.ansicht || {};
    return { b: a.fenster_breite || a.breite || 0, h: a.fenster_hoehe || a.hoehe || 0 };
  }

  function rahmenSetzen(el, r) {
    const f = fenster();
    if (!r || !f.b || !f.h) { el.hidden = true; return; }
    el.hidden = false;
    el.style.left = (100 * r.x / f.b) + "%";
    el.style.top = (100 * r.y / f.h) + "%";
    el.style.width = (100 * r.breite / f.b) + "%";
    el.style.height = (100 * r.hoehe / f.h) + "%";
  }

  function elementBei(x, y) {
    let bestes = null;
    for (const e of (S.ansicht || {}).elemente || []) {
      const r = e.rahmen;
      if (!r || x < r.x || y < r.y || x > r.x + r.breite || y > r.y + r.hoehe) continue;
      if (!bestes || r.breite * r.hoehe < bestes.rahmen.breite * bestes.rahmen.hoehe) bestes = e;
    }
    return bestes;
  }

  function bildPunkt(ereignis) {
    const k = $("bild").getBoundingClientRect();
    const f = fenster();
    if (!k.width || !f.b) return null;
    return { x: (ereignis.clientX - k.left) / k.width * f.b, y: (ereignis.clientY - k.top) / k.height * f.h };
  }

  // --- Ansicht und Elemente
  function zeigeAnsicht(a) {
    S.ansicht = a;
    $("bildschirm").textContent = a.bildschirm || "";
    $("titel").textContent = a.titel || "";
    $("pfad").textContent = (a.pfad || []).join(" › ") + ((a.eingeblendet || []).length ? "  [" + a.eingeblendet.join(", ") + "]" : "");
    $("ansichthinweis").textContent = a.hinweis || "";
    rahmenSetzen($("fokusrahmen"), a.fokus_rahmen || ((a.elemente || []).find((e) => e.id === a.fokus) || {}).rahmen);
    const filter = $("filter").value.trim().toLowerCase();
    const liste = $("elemente");
    const teile = document.createDocumentFragment();
    for (const e of a.elemente || []) {
      if (filter && !((e.id + " " + (e.text || "") + " " + (e.details || "")).toLowerCase().includes(filter))) continue;
      const li = document.createElement("li");
      li.dataset.id = e.id;
      if (e.aktiv === false) li.classList.add("inaktiv");
      if (e.id === a.fokus) li.classList.add("fokus");
      if (e.id === a.auswahl) li.classList.add("auswahl");
      const kopf = document.createElement("span");
      kopf.textContent = (e.text || "") + (e.art ? "  ·  " + e.art : "");
      const id = document.createElement("span");
      id.className = "id";
      id.textContent = e.id + (e.id === a.fokus ? "  ◀ Fokus" : "") + (e.id === a.auswahl ? "  ◀ Auswahl" : "");
      li.append(kopf, id);
      if (e.details) {
        const d = document.createElement("span");
        d.className = "details";
        d.textContent = e.details;
        li.append(d);
      }
      teile.append(li);
    }
    liste.replaceChildren(teile);
  }

  async function leseAnsicht() {
    if (document.hidden || (S.modus === "app" && !S.token) || !darfAnfragen()) return;
    try {
      const a = await api("GET", "/ansicht");
      if (a.ok) zeigeAnsicht(a.d);
      else if (a.status === 401) abgemeldet(problem(a));
      else melde("ansicht_lesen → " + problem(a), true);
    } catch (f) { if (!S.verloren.seit) melde("App nicht erreichbar: " + f, true); }
  }

  function zeit(s) {
    if (typeof s !== "number" || !isFinite(s)) return "-";
    const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), r = Math.floor(s % 60);
    return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(r).padStart(2, "0");
  }

  function liste(dl, paare) {
    const teile = document.createDocumentFragment();
    for (const [n, w] of paare) {
      if (w === undefined || w === null || w === "") continue;
      const dt = document.createElement("dt"), dd = document.createElement("dd");
      dt.textContent = n;
      dd.textContent = typeof w === "object" ? JSON.stringify(w) : String(w);
      teile.append(dt, dd);
    }
    dl.replaceChildren(teile);
  }

  async function leseZustand() {
    if (document.hidden || (S.modus === "app" && !S.token) || !darfAnfragen()) return;
    try {
      const a = await api("GET", "/zustand");
      if (!a.ok) return;
      const z = S.zustand = a.d;
      liste($("zustand"), [["Status", z.status], ["Stelle", z.position !== undefined ? zeit(z.position) + " von " + zeit(z.dauer) : null],
        ["Titel", z.titel_id], ["Datei", z.datei_id], ["Ton", z.audio_spur], ["Untertitel", z.untertitel_spur],
        ["Lautstaerke", z.lautstaerke], ["Rate", z.rate], ["Fehler", z.fehler]]);
    } catch (_) { /* naechste Runde */ }
  }

  const EIGENE = /(rest|mcp) (ansicht_lesen|zustand_lesen|ansicht_bild|bildschirmfoto|protokoll_lesen|diagnose_lesen|geraet_info) .*-> ok/;

  async function leseDiagnose() {
    if (document.hidden || (S.modus === "app" && !S.token) || !darfAnfragen()) return;
    try {
      const a = await api("GET", "/diagnose");
      if (a.ok) {
        const h = a.d.hud || {}, r = a.d.ruckeln || {}, an = a.d.anzeige || {};
        S.hud = !!a.d.hud;
        liste($("hudzahlen"), [["Anzeige", h.display_modus || an.modus], ["Ausgabe Hz", h.ausgabe_hz_gemessen],
          ["Inhalt Bilder/s", h.inhalt_bilder_s], ["gezeigt Bilder/s", h.gezeigt_bilder_s], ["verworfen", h.renderer_verworfen],
          ["Glaettung", h.glaettung], ["Bild", h.groesse ? h.groesse + " " + (h.dynamik_bild || "") : null], ["Ton", h.ton_format],
          ["Vorsprung s", h.vorsprung_s], ["Haenger Hauptthread", r.hauptthread_haenger], ["laengster ms", r.hauptthread_max_ms],
          ["HUD", a.d.hud ? "an" : "aus (Zahlen nur mit HUD in der Wiedergabe)"]]);
      }
      const p = await api("GET", "/protokoll?anzahl=80");
      if (p.ok) {
        const alles = $("protokoll_alles").checked;
        const teile = document.createDocumentFragment();
        for (const z of (p.d.zeilen || []).filter((x) => alles || !EIGENE.test(x.text || "")).slice(-40)) {
          const li = document.createElement("li");
          if (z.stufe === "warnung" || z.stufe === "fehler") li.className = z.stufe;
          li.textContent = String(z.zeit || "").slice(11, 19) + " " + (z.text || "");
          teile.append(li);
        }
        const kasten = $("protokoll");
        const unten = kasten.scrollHeight - kasten.scrollTop - kasten.clientHeight < 30;
        kasten.replaceChildren(teile);
        if (unten) kasten.scrollTop = kasten.scrollHeight;
      }
    } catch (_) { /* naechste Runde */ }
  }

  // --- Anmeldung (nur Modus "app")
  function abgemeldet(grund) {
    if (S.modus !== "app") { melde(grund, true); return; }
    S.token = null;
    try { sessionStorage.removeItem("cockpit_token"); } catch (_) { /* gesperrt */ }
    $("haupt").hidden = true;
    $("anmeldung").hidden = false;
    $("anmeldung_meldung").textContent = grund || "";
  }

  async function anmelden(token) {
    S.token = token;
    const a = await api("GET", "/geraet");
    if (!a.ok) { abgemeldet("Token gilt nicht: " + problem(a)); return; }
    try { sessionStorage.setItem("cockpit_token", token); } catch (_) { /* gesperrt */ }
    $("token").value = "";
    $("anmeldung").hidden = true;
    start(a.d);
  }

  function start(g) {
    S.geraet = g;
    const gd = g.geraet || {};
    $("geraet").textContent = (gd.name || "?") + " · " + (gd.plattform || "?") + " · App " + ((g.steuerung || {}).version || "?") +
      " · Rolle " + (g.rolle || "?") + (S.lokal.adresse ? " · " + S.lokal.adresse : "");
    document.title = "Cockpit · " + (gd.name || "Cinevia");
    $("haupt").hidden = false;
    if (start.laeuft) return;
    start.laeuft = true;
    leseAnsicht(); leseZustand(); leseDiagnose(); bildSchleife();
    setInterval(leseAnsicht, 500);
    setInterval(leseZustand, 1200);
    setInterval(leseDiagnose, 3000);
  }

  // --- Bedienung
  function verdrahten() {
    $("anhalten").addEventListener("click", () => {
      S.angehalten = !S.angehalten;
      $("anhalten").setAttribute("aria-pressed", String(S.angehalten));
      $("anhalten").textContent = S.angehalten ? "Bild laeuft nicht" : "Bild anhalten";
    });
    $("einbild").addEventListener("click", bildJetzt);
    $("filter").addEventListener("input", () => S.ansicht && zeigeAnsicht(S.ansicht));
    $("ok").addEventListener("click", aktiviereFokus);
    $("pause").addEventListener("click", pauseWeiter);
    $("hud").addEventListener("click", () => befehl("HUD " + (S.hud ? "aus" : "an"), "PATCH", "/diagnose/anzeige", { an: !S.hud }));
    $("export").addEventListener("click", async () => {
      const d = await befehl("Diagnose exportieren", "POST", "/diagnose/export", {});
      if (!d || !d.inhalt) return;
      const url = URL.createObjectURL(new Blob([typeof d.inhalt === "string" ? d.inhalt : JSON.stringify(d.inhalt, null, 1)], { type: "application/json" }));
      const a = document.createElement("a");
      a.href = url;
      a.download = d.datei_name || "cinevia-diagnose.json";
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 5000);
    });
    $("systembild").addEventListener("click", async () => {
      melde("Systembild (devicectl) …");
      try {
        const a = await fetch("lokal/systembild", { method: "POST" });
        if (!a.ok) { const d = await a.json().catch(() => ({})); melde("Systembild → " + (d.detail || a.status), true); return; }
        const blob = await a.blob();
        S.angehalten = true;
        $("anhalten").setAttribute("aria-pressed", "true");
        $("anhalten").textContent = "Bild laeuft nicht";
        $("bild").src = URL.createObjectURL(blob);
        $("bildzahlen").textContent = "Systembild · " + a.headers.get("X-Cockpit-Ms") + " ms · " + (blob.size / 1024).toFixed(0) + " KiB";
        $("fokusrahmen").hidden = true;
      } catch (f) { melde("Systembild: " + f, true); }
    });
    for (const k of document.querySelectorAll("[data-ansicht]")) k.addEventListener("click", () => navigiere(k.textContent, JSON.parse(k.dataset.ansicht)));
    for (const k of document.querySelectorAll("[data-fokus]")) k.addEventListener("click", () => fokusBewegen(k.dataset.fokus));
    for (const k of document.querySelectorAll("[data-relativ]")) k.addEventListener("click", () => steuere(k.textContent, { befehl: "relativ", sekunden: parseFloat(k.dataset.relativ) }));
    for (const k of document.querySelectorAll("[data-pyatv]")) k.addEventListener("click", () => pyatv(k.dataset.pyatv));
    $("elemente").addEventListener("click", (e) => {
      const li = e.target.closest("li");
      if (!li) return;
      if (e.altKey) navigiere("Fokus " + li.dataset.id, { fokus: li.dataset.id });
      else navigiere("aktivieren " + li.dataset.id, { aktivieren: li.dataset.id });
    });
    $("elemente").addEventListener("mouseover", (e) => {
      const li = e.target.closest("li");
      const el = li && ((S.ansicht || {}).elemente || []).find((x) => x.id === li.dataset.id);
      rahmenSetzen($("zeiger"), el && el.rahmen);
    });
    $("elemente").addEventListener("mouseleave", () => { $("zeiger").hidden = true; });
    $("bild").addEventListener("click", (e) => {
      $("buehne").focus();
      const p = bildPunkt(e);
      const el = p && elementBei(p.x, p.y);
      if (!el) {
        const kennt = ((S.ansicht || {}).elemente || []).some((x) => x.rahmen);
        melde(kennt ? "Dort liegt kein Element." : "Klick ins Bild braucht die Rahmen der Elemente (App ab Build 12).", !kennt);
        return;
      }
      if (e.altKey) navigiere("Fokus " + el.id, { fokus: el.id });
      else navigiere("aktivieren " + el.id, { aktivieren: el.id });
    });
    $("bild").addEventListener("mousemove", (e) => {
      const p = bildPunkt(e);
      const el = p && elementBei(p.x, p.y);
      rahmenSetzen($("zeiger"), el && el.rahmen);
      $("bild").title = el ? el.id + (el.text ? " · " + el.text : "") : "";
    });
    $("bild").addEventListener("mouseleave", () => { $("zeiger").hidden = true; });

    document.addEventListener("keydown", (e) => {
      const ziel = e.target;
      if (ziel instanceof HTMLInputElement || ziel instanceof HTMLSelectElement || ziel instanceof HTMLTextAreaElement) return;
      if (e.metaKey || e.ctrlKey || e.altKey || $("haupt").hidden) return;
      const echt = S.lokal.pyatv && $("pyatv_tasten").checked;
      const pfeile = { ArrowLeft: ["links", "left"], ArrowRight: ["rechts", "right"], ArrowUp: ["hoch", "up"], ArrowDown: ["runter", "down"] };
      if (pfeile[e.key]) { echt ? pyatv(pfeile[e.key][1]) : fokusBewegen(pfeile[e.key][0]); }
      else if (e.key === "Enter") { if (ziel instanceof HTMLButtonElement) return; echt ? pyatv("select") : aktiviereFokus(); }
      else if (e.key === "Escape" || e.key === "Backspace") { echt ? pyatv("menu") : navigiere("Zurück", { bildschirm: "zurueck" }); }
      else if (e.key === " ") { if (ziel instanceof HTMLButtonElement) return; echt ? pyatv("play_pause") : pauseWeiter(); }
      else if (e.key === "j" || e.key === "J") steuere("−10 s", { befehl: "relativ", sekunden: -10 });
      else if (e.key === "l" || e.key === "L") steuere("+10 s", { befehl: "relativ", sekunden: 10 });
      else return;
      e.preventDefault();
    });

    // Anmeldung (Modus "app")
    $("token_nehmen").addEventListener("click", () => { const t = $("token").value.trim(); if (t) anmelden(t); });
    $("token").addEventListener("keydown", (e) => { if (e.key === "Enter") $("token_nehmen").click(); });
    $("koppeln").addEventListener("click", async () => {
      const a = await api("POST", "/pairing", { geraet_name: "Cockpit (Browser)", geraet_art: "rechner", plattform: "web" });
      if (!a.ok || !a.d.id) { $("anmeldung_meldung").textContent = "Kopplung anfragen → " + problem(a); return; }
      S.kopplung = a.d.id;
      $("pin_senden").disabled = false;
      $("anmeldung_meldung").textContent = "Die PIN steht jetzt am Bildschirm der App. Fingerabdruck: " + (a.d.fingerabdruck || "-");
      $("pin").focus();
    });
    $("pin_senden").addEventListener("click", async () => {
      const a = await api("POST", "/pairing/" + encodeURIComponent(S.kopplung) + "/bestaetigen", { code: $("pin").value.trim() });
      $("pin").value = "";
      if (!a.ok || !a.d.token) { $("anmeldung_meldung").textContent = "Kopplung bestaetigen → " + problem(a); return; }
      $("pin_senden").disabled = true;
      anmelden(a.d.token);
    });
    $("pin").addEventListener("keydown", (e) => { if (e.key === "Enter" && !$("pin_senden").disabled) $("pin_senden").click(); });
  }

  async function los() {
    verdrahten();
    if (BETRIEB === "app") {
      S.modus = "app";
    } else {
      try {
        const a = await fetch("lokal/info", { cache: "no-store" });
        if (a.ok && (a.headers.get("Content-Type") || "").includes("json")) S.lokal = await a.json();
        else S.modus = "app";
      } catch (_) { S.modus = "app"; }
    }
    if (S.modus === "app") {
      let t = null;
      try { t = sessionStorage.getItem("cockpit_token"); } catch (_) { /* gesperrt */ }
      if (t) anmelden(t); else abgemeldet("");
      return;
    }
    $("systembild").hidden = !S.lokal.systembild;
    $("fernbedienung").hidden = !S.lokal.pyatv;
    const g = await api("GET", "/geraet");
    if (!g.ok) { $("geraet").textContent = "keine Verbindung: " + problem(g); return; }
    start(g.d);
  }

  los();
})();
"""#),
    ]
}
#endif
