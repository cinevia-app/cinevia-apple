// The app's cockpit: see the image, operate elements, read the state. Two modes, one page:
//  - "mac": served by scripts/cockpit.py; the script sets the token, the browser never knows it (session cookie).
//  - "app": served by the app itself (test mode only, /cockpit/); the token lives only in this tab's sessionStorage.
// Everything that comes from the app or the server (titles, texts, log) is data: into the DOM only via textContent, never as HTML.
"use strict";
(() => {
  const $ = (id) => document.getElementById(id);
  const API = "/api/v2";
  // scripts/cockpit-page.py sets "app" in the copy the app serves (then no request to local/info, which the app does
  // not know: 404 in the console); otherwise detect it via local/info as before
  const MODE = "recognize";
  // Back off when the device does not answer (app quit, network gone): next attempt after 1 s, 2 s, 5 s, then every
  // 10 s; before, the page kept asking about every 100 ms
  const BACKOFF_MS = [1000, 2000, 5000, 10000];
  const S = {
    mode: "mac", token: null, local: {}, device: null, view: null, state: null,
    paused: false, imageRunning: false, imageUrl: null, imageTime: 0, jpeg: null, moveFocus: null,
    pairing: null, hud: false, lastImages: [], throttledUntil: 0,
    lost: { since: 0, attempts: 0, next: 0, inFlight: false },
  };

  // --- Connection: lost, backing off, back again
  function mayRequest() {
    const v = S.lost;
    return !v.since || (!v.inFlight && performance.now() >= v.next);
  }

  function connectionLost() {
    const v = S.lost, now = performance.now();
    if (!v.since) v.since = now;
    v.next = now + BACKOFF_MS[Math.min(v.attempts, BACKOFF_MS.length - 1)];
    v.attempts += 1;
    showConnection();
  }

  function connectionBack() {
    if (!S.lost.since) return;
    S.lost = { since: 0, attempts: 0, next: 0, inFlight: false };
    showConnection();
    notify("Connection is back");
  }

  function showConnection() {
    const v = S.lost, e = $("connection");
    if (!v.since) { e.hidden = true; e.textContent = ""; return; }
    const gone = Math.round((performance.now() - v.since) / 1000);
    const rest = Math.max(0, Math.ceil((v.next - performance.now()) / 1000));
    e.hidden = false;
    e.textContent = "Device unreachable for " + gone + " s · " +
      (v.inFlight ? "trying …" : "next attempt in " + rest + " s") + " (failure " + v.attempts + ")";
  }
  setInterval(() => { if (S.lost.since) showConnection(); }, 1000);

  // --- Requests
  async function api(method, path, body, raw) {
    const headers = {};
    if (S.token) headers["Authorization"] = "Bearer " + S.token;
    if (body !== undefined) headers["Content-Type"] = "application/json";
    if (!mayRequest()) throw new Error("device unreachable, next attempt follows");
    const probe = !!S.lost.since;
    if (probe) { S.lost.inFlight = true; showConnection(); }
    let a;
    try {
      a = await fetch(API + path, { method, headers, cache: "no-store", credentials: "same-origin",
                                    body: body !== undefined ? JSON.stringify(body) : undefined });
    } catch (f) {
      S.lost.inFlight = false;
      connectionLost();
      throw f;
    }
    S.lost.inFlight = false;
    // Through scripts/cockpit.py a lost device comes back as 502 (app_unreachable, fingerprint_mismatch)
    if (a.status === 502 && S.mode === "mac") connectionLost(); else connectionBack();
    if (raw) return a;
    let d = null;
    try { d = await a.json(); } catch (_) { d = null; }
    return { status: a.status, ok: a.ok, d: d || {} };
  }

  function notify(text, error) {
    const m = $("message");
    m.textContent = text || "";
    m.classList.toggle("error", !!error);
    if (text) { clearTimeout(notify.t); notify.t = setTimeout(() => { m.textContent = ""; }, error ? 9000 : 4000); }
  }

  function problem(a) {
    const d = a.d || {};
    return (d.code || "Status " + a.status) + (d.detail ? ": " + d.detail : "");
  }

  // --- Commands (every command fetches an image and the view right afterwards)
  async function command(text, method, path, body) {
    let a;
    try { a = await api(method, path, body); } catch (f) { notify(text + ": " + f, true); return null; }
    if (!a.ok) { notify(text + " → " + problem(a), true); afterCommand(); return null; }
    notify(text + (a.d.hint ? " · " + a.d.hint : ""));
    if (a.d.elements) showView(a.d);
    afterCommand();
    return a.d;
  }

  function afterCommand() {
    imageNow();
    setTimeout(readView, 150);
    setTimeout(imageNow, 500);
  }

  const navigate = (text, what) => command(text, "POST", "/view", what);
  // control_playback keeps the protocol's command field names
  const control = (text, what) => command(text, "POST", "/commands", what);

  function focusId() {
    const a = S.view || {};
    return a.focus || a.selection || null;
  }

  async function moveFocus(direction) {
    if (S.moveFocus !== false) {
      let a;
      try { a = await api("POST", "/view/focus", { direction }); } catch (f) { notify("Focus " + direction + ": " + f, true); return; }
      if (a.status !== 404 && a.status !== 405) {
        S.moveFocus = true;
        if (!a.ok) notify("Focus " + direction + " → " + problem(a), true);
        else notify("Focus " + direction + ": " + (a.d.focus || "-") + (a.d.hint ? " · " + a.d.hint : ""));
        afterCommand();
        return;
      }
      S.moveFocus = false;   // app before build 12: fall back to the order of the elements
    }
    const e = ((S.view || {}).elements || []).filter((x) => x.enabled !== false && x.kind !== "text");
    if (!e.length) return;
    const i = e.findIndex((x) => x.id === focusId());
    const step = (direction === "right" || direction === "down") ? 1 : -1;
    const target = e[Math.max(0, Math.min(e.length - 1, (i < 0 ? (step > 0 ? -1 : e.length) : i) + step))];
    await navigate("Focus (order) " + target.id, { focus: target.id });
  }

  function activateFocus() {
    const id = focusId();
    if (!id) { notify("No known focus; click an element on the right.", true); return; }
    navigate("activate " + id, { activate: id });
  }

  function pauseResume() {
    const st = (S.state || {}).status;
    if (st === "playing" || st === "buffering") control("Pause", { command: "pause" });
    else if (st === "paused") control("Resume", { command: "next" });
    else notify("No playback open.", true);
  }

  async function pyatv(key) {
    try {
      const a = await fetch("local/pyatv", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ key }) });
      const d = await a.json().catch(() => ({}));
      notify(a.ok ? "Key " + key + " (" + d.ms + " ms)" : "pyatv " + key + " → " + (d.detail || a.status), !a.ok);
    } catch (f) { notify("pyatv: " + f, true); }
    afterCommand();
  }

  // --- Image
  function rate() {
    const w = $("rate").value;
    if (w !== "auto") return parseFloat(w);
    const b = (S.view || {}).screen;
    return b === "playback" ? 1 : 2;
  }

  async function imageNow() {
    if (S.imageRunning || (S.mode === "app" && !S.token) || !mayRequest()) return;
    S.imageRunning = true;
    try {
      const p = new URLSearchParams();
      const width = parseInt($("width").value, 10);
      if (width) p.set("max_width", String(width));
      const wanted = $("format").value;
      const jpeg = wanted === "jpeg" || (wanted === "auto" && S.jpeg !== false);
      if (jpeg) { p.set("format", "jpeg"); p.set("quality", "0.6"); }
      const start = performance.now();
      const a = await api("GET", "/view/image?" + p, undefined, true);
      const type = a.headers.get("Content-Type") || "";
      if (a.ok && type.startsWith("image/")) {
        const blob = await a.blob();
        const ms = performance.now() - start;
        if (jpeg) S.jpeg = true;
        const url = URL.createObjectURL(blob);
        const old = S.imageUrl;
        $("image").src = url;
        S.imageUrl = url;
        if (old) setTimeout(() => URL.revokeObjectURL(old), 1000);
        const now = performance.now();
        S.lastImages.push(now);
        S.lastImages = S.lastImages.filter((t) => now - t < 5000);
        const appMs = a.headers.get("X-Image-Ms");
        $("imagestats").textContent = Math.round(ms) + " ms" + (appMs ? " (app " + appMs + " ms)" : "") + " · " +
          (blob.size / 1024).toFixed(0) + " KiB · " + type.replace("image/", "").toUpperCase() + " · " +
          (S.lastImages.length / 5).toFixed(1) + " images/s";
        const hint = a.headers.get("X-Image-Hint");
        $("imagehint").textContent = (hint ? decodeURIComponent(hint) + " · " : "") + (a.headers.get("X-View-Link") || "");
        S.imageTime = now;
      } else {
        let d = {};
        try { d = await a.json(); } catch (_) { /* no JSON */ }
        if (jpeg && wanted === "auto" && S.jpeg === null && a.status === 400) {
          S.jpeg = false;   // app before build 12 does not know format: PNG
        } else if (a.status === 429) {
          // Frequent images need the role control (from build 12), or the rate limit applies: slow down
          S.throttledUntil = performance.now() + 1000 * (parseInt(a.headers.get("Retry-After") || "2", 10) || 2);
          if (d.code === "too_many_images" && $("rate").value !== "1") { $("rate").value = "1"; }
          notify("Image → " + (d.code || 429) + (d.detail ? ": " + d.detail : ""), true);
        } else {
          $("imagestats").textContent = "no image: " + (d.code || "Status " + a.status);
          $("imagehint").textContent = d.detail || "";
        }
      }
    } catch (f) {
      $("imagestats").textContent = "no image: " + f;
    } finally {
      S.imageRunning = false;
    }
  }

  function imageLoop() {
    const t = rate();
    const now = performance.now();
    if (!S.paused && !document.hidden && t > 0 && now >= S.throttledUntil && now - S.imageTime >= 1000 / t - 15) imageNow();
    setTimeout(imageLoop, t >= 5 ? 30 : 100);
  }

  // Frames refer to the window (window_width/_height, build 12); width/height name the area of the view (tvOS
  // without the safe area) and are only the fallback.
  function windowSize() {
    const a = S.view || {};
    return { w: a.window_width || a.width || 0, h: a.window_height || a.height || 0 };
  }

  function placeFrame(el, r) {
    const f = windowSize();
    if (!r || !f.w || !f.h) { el.hidden = true; return; }
    el.hidden = false;
    el.style.left = (100 * r.x / f.w) + "%";
    el.style.top = (100 * r.y / f.h) + "%";
    el.style.width = (100 * r.width / f.w) + "%";
    el.style.height = (100 * r.height / f.h) + "%";
  }

  function elementAt(x, y) {
    let best = null;
    for (const e of (S.view || {}).elements || []) {
      const r = e.frame;
      if (!r || x < r.x || y < r.y || x > r.x + r.width || y > r.y + r.height) continue;
      if (!best || r.width * r.height < best.frame.width * best.frame.height) best = e;
    }
    return best;
  }

  function imagePoint(event) {
    const k = $("image").getBoundingClientRect();
    const f = windowSize();
    if (!k.width || !f.w) return null;
    return { x: (event.clientX - k.left) / k.width * f.w, y: (event.clientY - k.top) / k.height * f.h };
  }

  // --- View and elements
  function showView(a) {
    S.view = a;
    $("screen").textContent = a.screen || "";
    $("title").textContent = a.title || "";
    $("path").textContent = (a.path || []).join(" › ") + ((a.revealed || []).length ? "  [" + a.revealed.join(", ") + "]" : "");
    $("viewhint").textContent = a.hint || "";
    placeFrame($("focusframe"), a.focus_frame || ((a.elements || []).find((e) => e.id === a.focus) || {}).frame);
    const filter = $("filter").value.trim().toLowerCase();
    const list = $("elements");
    const parts = document.createDocumentFragment();
    for (const e of a.elements || []) {
      if (filter && !((e.id + " " + (e.text || "") + " " + (e.details || "")).toLowerCase().includes(filter))) continue;
      const li = document.createElement("li");
      li.dataset.id = e.id;
      if (e.enabled === false) li.classList.add("disabled");
      if (e.id === a.focus) li.classList.add("focus");
      if (e.id === a.selection) li.classList.add("selection");
      const head = document.createElement("span");
      head.textContent = (e.text || "") + (e.kind ? "  ·  " + e.kind : "");
      const id = document.createElement("span");
      id.className = "id";
      id.textContent = e.id + (e.id === a.focus ? "  ◀ focus" : "") + (e.id === a.selection ? "  ◀ selection" : "");
      li.append(head, id);
      if (e.details) {
        const d = document.createElement("span");
        d.className = "details";
        d.textContent = e.details;
        li.append(d);
      }
      parts.append(li);
    }
    list.replaceChildren(parts);
  }

  async function readView() {
    if (document.hidden || (S.mode === "app" && !S.token) || !mayRequest()) return;
    try {
      const a = await api("GET", "/view");
      if (a.ok) showView(a.d);
      else if (a.status === 401) signedOut(problem(a));
      else notify("get_view → " + problem(a), true);
    } catch (f) { if (!S.lost.since) notify("App unreachable: " + f, true); }
  }

  function clock(s) {
    if (typeof s !== "number" || !isFinite(s)) return "-";
    const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), r = Math.floor(s % 60);
    return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(r).padStart(2, "0");
  }

  function pairs(dl, rows) {
    const parts = document.createDocumentFragment();
    for (const [n, w] of rows) {
      if (w === undefined || w === null || w === "") continue;
      const dt = document.createElement("dt"), dd = document.createElement("dd");
      dt.textContent = n;
      dd.textContent = typeof w === "object" ? JSON.stringify(w) : String(w);
      parts.append(dt, dd);
    }
    dl.replaceChildren(parts);
  }

  async function readState() {
    if (document.hidden || (S.mode === "app" && !S.token) || !mayRequest()) return;
    try {
      const a = await api("GET", "/state");
      if (!a.ok) return;
      // Playback state in the protocol's field names
      const z = S.state = a.d;
      pairs($("state"), [["Status", z.status], ["Position", z.position !== undefined ? clock(z.position) + " of " + clock(z.duration) : null],
        ["Title", z.title_id], ["File", z.file_id], ["Audio", z.audio_track], ["Subtitles", z.subtitle_track],
        ["Volume", z.volume], ["Rate", z.rate], ["Message", z.message]]);
    } catch (_) { /* next round */ }
  }

  const OWN = /(rest|mcp) (get_view|get_state|get_view_image|screenshot|get_log|diagnose|get_device_info) .*-> ok/;

  async function readDiagnostics() {
    if (document.hidden || (S.mode === "app" && !S.token) || !mayRequest()) return;
    try {
      const a = await api("GET", "/diagnostics");
      if (a.ok) {
        const h = a.d.hud || {}, r = a.d.stutter || {}, dm = a.d.display || {};
        S.hud = !!a.d.hud;
        pairs($("hudstats"), [["Display", h.display_mode || dm.mode], ["Output Hz", h.output_hz_measured],
          ["Content frames/s", h.content_frames_s], ["Shown frames/s", h.shown_frames_s], ["Discarded", h.renderer_discarded],
          ["Smoothing", h.smoothing], ["Image", h.size ? h.size + " " + (h.dynamic_range_frame || "") : null], ["Audio", h.ton_format],
          ["Lead s", h.lead_s], ["Main thread stalls", r.main_thread_stall], ["Longest ms", r.main_thread_max_ms],
          ["HUD", a.d.hud ? "on" : "off (numbers only with the HUD during playback)"]]);
      }
      const p = await api("GET", "/log?count=80");
      if (p.ok) {
        const all = $("log_all").checked;
        const parts = document.createDocumentFragment();
        for (const z of (p.d.lines || []).filter((x) => all || !OWN.test(x.text || "")).slice(-40)) {
          const li = document.createElement("li");
          if (z.level === "warning" || z.level === "error") li.className = z.level;
          li.textContent = String(z.time || "").slice(11, 19) + " " + (z.text || "");
          parts.append(li);
        }
        const box = $("log");
        const atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 30;
        box.replaceChildren(parts);
        if (atBottom) box.scrollTop = box.scrollHeight;
      }
    } catch (_) { /* next round */ }
  }

  // --- Sign-in (mode "app" only)
  function signedOut(reason) {
    if (S.mode !== "app") { notify(reason, true); return; }
    S.token = null;
    try { sessionStorage.removeItem("cockpit_token"); } catch (_) { /* blocked */ }
    $("main").hidden = true;
    $("signin").hidden = false;
    $("signin_message").textContent = reason || "";
  }

  async function signIn(token) {
    S.token = token;
    const a = await api("GET", "/device");
    if (!a.ok) { signedOut("Token is not valid: " + problem(a)); return; }
    try { sessionStorage.setItem("cockpit_token", token); } catch (_) { /* blocked */ }
    $("token").value = "";
    $("signin").hidden = true;
    start(a.d);
  }

  function start(g) {
    S.device = g;
    // The device object keeps the protocol's field names
    const gd = g.device || {};
    $("device").textContent = (gd.name || "?") + " · " + (gd.platform || "?") + " · app " + ((g.control || {}).version || "?") +
      " · role " + (g.role || "?") + (S.local.address ? " · " + S.local.address : "");
    document.title = "Cockpit · " + (gd.name || "Cinevia");
    $("main").hidden = false;
    if (start.running) return;
    start.running = true;
    readView(); readState(); readDiagnostics(); imageLoop();
    setInterval(readView, 500);
    setInterval(readState, 1200);
    setInterval(readDiagnostics, 3000);
  }

  // --- Controls
  function wireUp() {
    $("pause_image").addEventListener("click", () => {
      S.paused = !S.paused;
      $("pause_image").setAttribute("aria-pressed", String(S.paused));
      $("pause_image").textContent = S.paused ? "Image paused" : "Pause image";
    });
    $("one_image").addEventListener("click", imageNow);
    $("filter").addEventListener("input", () => S.view && showView(S.view));
    $("ok").addEventListener("click", activateFocus);
    $("pause").addEventListener("click", pauseResume);
    $("hud").addEventListener("click", () => command("HUD " + (S.hud ? "off" : "on"), "PATCH", "/diagnostics/overlay", { on: !S.hud }));
    $("export").addEventListener("click", async () => {
      const d = await command("Export diagnostics", "POST", "/diagnostics/export", {});
      if (!d || !d.content) return;
      const url = URL.createObjectURL(new Blob([typeof d.content === "string" ? d.content : JSON.stringify(d.content, null, 1)], { type: "application/json" }));
      const a = document.createElement("a");
      a.href = url;
      a.download = d.file_name || "cinevia-diagnostics.json";
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 5000);
    });
    $("system_image").addEventListener("click", async () => {
      notify("System image (devicectl) …");
      try {
        const a = await fetch("local/system-image", { method: "POST" });
        if (!a.ok) { const d = await a.json().catch(() => ({})); notify("System image → " + (d.detail || a.status), true); return; }
        const blob = await a.blob();
        S.paused = true;
        $("pause_image").setAttribute("aria-pressed", "true");
        $("pause_image").textContent = "Image paused";
        $("image").src = URL.createObjectURL(blob);
        $("imagestats").textContent = "System image · " + a.headers.get("X-Cockpit-Ms") + " ms · " + (blob.size / 1024).toFixed(0) + " KiB";
        $("focusframe").hidden = true;
      } catch (f) { notify("System image: " + f, true); }
    });
    for (const k of document.querySelectorAll("[data-view]")) k.addEventListener("click", () => navigate(k.textContent, JSON.parse(k.dataset.view)));
    for (const k of document.querySelectorAll("[data-focus]")) k.addEventListener("click", () => moveFocus(k.dataset.focus));
    for (const k of document.querySelectorAll("[data-relative]")) k.addEventListener("click", () => control(k.textContent, { command: "relative", seconds: parseFloat(k.dataset.relative) }));
    for (const k of document.querySelectorAll("[data-pyatv]")) k.addEventListener("click", () => pyatv(k.dataset.pyatv));
    $("elements").addEventListener("click", (e) => {
      const li = e.target.closest("li");
      if (!li) return;
      if (e.altKey) navigate("Focus " + li.dataset.id, { focus: li.dataset.id });
      else navigate("activate " + li.dataset.id, { activate: li.dataset.id });
    });
    $("elements").addEventListener("mouseover", (e) => {
      const li = e.target.closest("li");
      const el = li && ((S.view || {}).elements || []).find((x) => x.id === li.dataset.id);
      placeFrame($("pointer"), el && el.frame);
    });
    $("elements").addEventListener("mouseleave", () => { $("pointer").hidden = true; });
    $("image").addEventListener("click", (e) => {
      $("stage").focus();
      const p = imagePoint(e);
      const el = p && elementAt(p.x, p.y);
      if (!el) {
        const known = ((S.view || {}).elements || []).some((x) => x.frame);
        notify(known ? "There is no element there." : "Clicking into the image needs the elements' frames (app from build 12).", !known);
        return;
      }
      if (e.altKey) navigate("Focus " + el.id, { focus: el.id });
      else navigate("activate " + el.id, { activate: el.id });
    });
    $("image").addEventListener("mousemove", (e) => {
      const p = imagePoint(e);
      const el = p && elementAt(p.x, p.y);
      placeFrame($("pointer"), el && el.frame);
      $("image").title = el ? el.id + (el.text ? " · " + el.text : "") : "";
    });
    $("image").addEventListener("mouseleave", () => { $("pointer").hidden = true; });

    document.addEventListener("keydown", (e) => {
      const target = e.target;
      if (target instanceof HTMLInputElement || target instanceof HTMLSelectElement || target instanceof HTMLTextAreaElement) return;
      if (e.metaKey || e.ctrlKey || e.altKey || $("main").hidden) return;
      const real = S.local.pyatv && $("pyatv_keys").checked;
      const arrows = { ArrowLeft: ["left", "left"], ArrowRight: ["right", "right"], ArrowUp: ["up", "up"], ArrowDown: ["down", "down"] };
      if (arrows[e.key]) { real ? pyatv(arrows[e.key][1]) : moveFocus(arrows[e.key][0]); }
      else if (e.key === "Enter") { if (target instanceof HTMLButtonElement) return; real ? pyatv("select") : activateFocus(); }
      else if (e.key === "Escape" || e.key === "Backspace") { real ? pyatv("menu") : navigate("Back", { screen: "back" }); }
      else if (e.key === " ") { if (target instanceof HTMLButtonElement) return; real ? pyatv("play_pause") : pauseResume(); }
      else if (e.key === "j" || e.key === "J") control("−10 s", { command: "relative", seconds: -10 });
      else if (e.key === "l" || e.key === "L") control("+10 s", { command: "relative", seconds: 10 });
      else return;
      e.preventDefault();
    });

    // Sign-in (mode "app"); the pairing request keeps the protocol's field names
    $("use_token").addEventListener("click", () => { const t = $("token").value.trim(); if (t) signIn(t); });
    $("token").addEventListener("keydown", (e) => { if (e.key === "Enter") $("use_token").click(); });
    $("pair").addEventListener("click", async () => {
      const a = await api("POST", "/pairing", { device_name: "Cockpit (Browser)", device_kind: "computer", platform: "web" });
      if (!a.ok || !a.d.id) { $("signin_message").textContent = "Request pairing → " + problem(a); return; }
      S.pairing = a.d.id;
      $("send_pin").disabled = false;
      $("signin_message").textContent = "The PIN is now on the app's screen. Fingerprint: " + (a.d.fingerprint || "-");
      $("pin").focus();
    });
    $("send_pin").addEventListener("click", async () => {
      const a = await api("POST", "/pairing/" + encodeURIComponent(S.pairing) + "/confirm", { code: $("pin").value.trim() });
      $("pin").value = "";
      if (!a.ok || !a.d.token) { $("signin_message").textContent = "Confirm pairing → " + problem(a); return; }
      $("send_pin").disabled = true;
      signIn(a.d.token);
    });
    $("pin").addEventListener("keydown", (e) => { if (e.key === "Enter" && !$("send_pin").disabled) $("send_pin").click(); });
  }

  async function go() {
    wireUp();
    if (MODE === "app") {
      S.mode = "app";
    } else {
      try {
        const a = await fetch("local/info", { cache: "no-store" });
        if (a.ok && (a.headers.get("Content-Type") || "").includes("json")) S.local = await a.json();
        else S.mode = "app";
      } catch (_) { S.mode = "app"; }
    }
    if (S.mode === "app") {
      let t = null;
      try { t = sessionStorage.getItem("cockpit_token"); } catch (_) { /* blocked */ }
      if (t) signIn(t); else signedOut("");
      return;
    }
    $("system_image").hidden = !S.local.system_image;
    $("remote").hidden = !S.local.pyatv;
    const g = await api("GET", "/device");
    if (!g.ok) { $("device").textContent = "no connection: " + problem(g); return; }
    start(g.d);
  }

  go();
})();
