// The phone companion page. One file, no outside scripts or fonts, relative links only, so it
// works the same from the Mac on church Wi-Fi and through the relay.
// swiftlint:disable file_length
public enum PhonePage {
    public static let manifest = #"""
    {"name":"Spotter","short_name":"Spotter","display":"standalone","background_color":"#0e1013",
     "theme_color":"#0e1013","start_url":".","icons":[{"src":"icon.svg","sizes":"any","type":"image/svg+xml"}]}
    """#

    public static let icon = #"""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="14" fill="#0e1013"/>
    <circle cx="32" cy="30" r="13" fill="none" stroke="#f2b84b" stroke-width="5"/><circle cx="32" cy="30" r="4" fill="#f2b84b"/>
    <path d="M18 52h28" stroke="#f2b84b" stroke-width="5" stroke-linecap="round"/></svg>
    """#

    public static let html = #"""
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
    <meta name="apple-mobile-web-app-title" content="Spotter">
    <meta name="theme-color" content="#0e1013">
    <link rel="manifest" href="manifest.webmanifest">
    <link rel="icon" href="icon.svg">
    <link rel="apple-touch-icon" href="icon.svg">
    <title>Spotter</title>
    <style>
    :root { --bg:#0e1013; --card:#181b20; --line:#2a2f37; --text:#eef0f3; --muted:#98a0ab; --accent:#f2b84b;
            --live:#e5484d; --next:#30a46c; --radius:14px; color-scheme: dark; }
    * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
    html,body { margin:0; background:var(--bg); color:var(--text);
                font:16px/1.35 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; }
    body { padding: max(12px, env(safe-area-inset-top)) 12px max(24px, env(safe-area-inset-bottom)); }
    header { display:flex; align-items:center; gap:10px; margin:2px 2px 12px; }
    header h1 { font-size:20px; margin:0; letter-spacing:.2px; }
    .dot { width:9px; height:9px; border-radius:50%; background:var(--muted); }
    .dot.ok { background:var(--next); } .dot.bad { background:var(--live); }
    header .who { margin-left:auto; color:var(--muted); font-size:13px; }
    section { background:var(--card); border:1px solid var(--line); border-radius:var(--radius); padding:12px; margin-bottom:12px; }
    h2 { font-size:13px; text-transform:uppercase; letter-spacing:.6px; color:var(--muted); margin:0 0 10px; font-weight:600; }
    button { font:inherit; color:var(--text); background:#232830; border:1px solid var(--line); border-radius:11px;
             padding:11px 12px; min-height:44px; cursor:pointer; touch-action:manipulation; user-select:none; -webkit-user-select:none; }
    button:active { transform:scale(.98); background:#2b313b; }
    button.on { border-color:var(--accent); background:#3a3019; color:#ffe2a6; }
    button.live { border-color:var(--live); background:#3b1618; }
    button.next { border-color:var(--next); background:#12301f; }
    button.warn { color:#ffb4b6; }
    button:disabled { opacity:.45; }
    .grid { display:grid; grid-template-columns:repeat(auto-fill, minmax(100px, 1fr)); gap:8px; }
    .grid button { padding:10px 6px; font-size:15px; }
    #modes { grid-template-columns:repeat(auto-fill, minmax(140px, 1fr)); }
    .row { display:flex; gap:8px; flex-wrap:wrap; }
    .row > button { flex:1 1 auto; }
    .chips { display:flex; gap:8px; overflow-x:auto; padding-bottom:2px; scrollbar-width:none; }
    .chips::-webkit-scrollbar { display:none; }
    .chips button { flex:0 0 auto; min-height:40px; padding:8px 12px; font-size:15px; }
    .label { color:var(--muted); font-size:13px; margin:12px 0 6px; }
    .banner { background:#3a3019; border:1px solid var(--accent); color:#ffe2a6; border-radius:11px; padding:10px 12px; margin-bottom:12px; font-size:14px; }
    .msg { color:#ffb4b6; font-size:14px; margin-top:8px; }
    .cam-head { display:flex; align-items:center; gap:8px; margin-bottom:8px; }
    .cam-head strong { font-size:17px; }
    .badge { font-size:12px; font-weight:700; padding:3px 7px; border-radius:6px; background:var(--live); color:white; letter-spacing:.4px; }
    .badge.hold { background:#3a3019; color:#ffe2a6; }
    .pic { position:relative; width:100%; aspect-ratio:16/9; background:#000; border-radius:10px; overflow:hidden; border:2px solid transparent; }
    .pic.live { border-color:var(--live); }
    .pic img { width:100%; height:100%; object-fit:cover; display:block; }
    .pic .none { position:absolute; inset:0; display:flex; align-items:center; justify-content:center; color:var(--muted); font-size:14px; }
    .status { font-size:14px; color:var(--muted); margin:8px 0; }
    .status.problem { color:#ffb4b6; } .status.working { color:#b5e8c9; }
    .pad { display:grid; grid-template-columns:repeat(3, 1fr); gap:8px; margin-top:10px; }
    .pad button { min-height:54px; font-size:20px; }
    .pad .wide { grid-column: span 3; }
    .pair { max-width:420px; margin:10vh auto 0; }
    .pair h1 { font-size:26px; margin:0 0 6px; }
    .pair p { color:var(--muted); margin:0 0 18px; }
    input { font:inherit; width:100%; color:var(--text); background:#0b0d10; border:1px solid var(--line); border-radius:11px;
            padding:13px 12px; margin-bottom:10px; }
    input.code { font-size:28px; letter-spacing:8px; text-align:center; font-variant-numeric:tabular-nums; }
    .primary { width:100%; background:var(--accent); color:#1a1405; border-color:var(--accent); font-weight:700; }
    .toast { position:fixed; left:12px; right:12px; bottom:max(16px, env(safe-area-inset-bottom)); background:#2a1416; border:1px solid var(--live);
             color:#ffd5d6; padding:12px 14px; border-radius:12px; font-size:15px; display:none; z-index:10; }
    .sheet { position:fixed; inset:0; background:rgba(0,0,0,.6); display:none; align-items:flex-end; z-index:20; }
    .sheet > div { background:var(--card); border-top:1px solid var(--line); border-radius:18px 18px 0 0; padding:18px 14px max(18px, env(safe-area-inset-bottom)); width:100%; }
    .sheet p { margin:0 0 14px; }
    .sheet .row { margin-top:8px; }
    .note { color:var(--muted); font-size:14px; margin:0 0 10px; }
    .steps { margin:12px 0 0; padding-left:20px; font-size:15px; } .steps li { margin-bottom:12px; }
    .addr { font:13px ui-monospace, Menlo, monospace; background:#0b0d10; border:1px solid var(--line); border-radius:9px;
            padding:9px; margin:6px 0; word-break:break-all; user-select:all; -webkit-user-select:all; }
    .bigcode { font:700 30px ui-monospace, Menlo, monospace; letter-spacing:6px; margin:6px 0; color:#ffe2a6; }
    .hidden { display:none !important; }
    </style>
    </head>
    <body>
    <div id="pairView" class="pair hidden">
      <h1>Spotter</h1>
      <p>Pair this phone with the Spotter Mac. On the Mac, open Setup → Phone and press “Pair a phone”, then type the code it shows.</p>
      <input id="code" class="code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" placeholder="000000">
      <input id="name" placeholder="This phone's name (for example: Sam's iPhone)" maxlength="40">
      <button id="pairBtn" class="primary">Pair</button>
      <div id="pairMsg" class="msg"></div>
    </div>

    <div id="mainView" class="hidden">
      <header><span id="dot" class="dot"></span><h1>Spotter</h1><span id="who" class="who"></span></header>
      <div id="rehearsal" class="banner hidden">Rehearsal is on: real cameras and the switcher won't move.</div>
      <section>
        <h2>Service moment</h2>
        <div id="modes" class="grid"></div>
      </section>
      <section id="switcher" class="hidden">
        <h2>On the screen</h2>
        <div id="voiceMsg" class="msg hidden"></div>
        <div id="sources" class="grid"></div>
        <div class="row" style="margin-top:8px">
          <button id="mixBtn">Mix to next</button>
          <button id="cutBtn">Cut to next</button>
        </div>
        <div id="keysLabel" class="label">Keys</div>
        <div id="keys" class="chips"></div>
        <div id="lyricsMsg" class="msg hidden"></div>
        <div class="row hidden" id="fixRow" style="margin-top:8px"><button id="fixBtn"></button></div>
        <div class="row" style="margin-top:10px"><button id="ftbBtn" class="warn">Fade to black…</button></div>
        <div id="switcherMsg" class="msg hidden"></div>
      </section>
      <section id="recording" class="hidden">
        <h2>Recording</h2>
        <div id="recWarnings"></div>
        <div id="recLines" class="note"></div>
        <div class="row" style="margin-top:8px"><button id="recBtn">● Record</button><button id="recStopBtn" class="live">■ Stop…</button><button id="liveBtn"></button></div>
        <div id="recMsg" class="msg hidden"></div>
      </section>
      <div id="cameras"></div>
      <section id="learn">
        <h2>Learn mode</h2>
        <p class="note" id="learnLine"></p>
        <button id="learnBtn">Watch the operators</button>
        <div id="learnReport" class="hidden">
          <div class="label" id="learnHeadline"></div>
          <pre class="note" id="learnCoaching" style="white-space:pre-wrap;font-family:inherit"></pre>
        </div>
      </section>
      <section id="claude" class="hidden">
        <h2>Claude</h2>
        <p class="note">Let Claude set up and run everything in Spotter from your own Claude chats.</p>
        <button id="claudeBtn">Connect Claude…</button>
        <div id="claudeHow" class="hidden">
          <ol class="steps">
            <li>In the Claude app: Settings → Connectors → Add custom connector.</li>
            <li>Name it Spotter and paste this address:<div class="addr" id="claudeAddr"></div><button id="copyAddr">Copy address</button></li>
            <li>Press Connect. When Spotter's page asks, type this code:<div class="bigcode" id="claudeCode"></div>It works once, for 10 minutes.</li>
          </ol>
        </div>
      </section>
    </div>

    <div id="sheet" class="sheet"><div><p id="sheetText"></p><div class="row"><button id="sheetCancel">Cancel</button><button id="sheetOk" class="primary">OK</button></div></div></div>
    <div id="toast" class="toast"></div>

    <script>
    (() => {
      const store = "spotter.key:" + location.pathname;
      let key = localStorage.getItem(store);
      let state = null, failures = 0, polling = false;
      const $ = (id) => document.getElementById(id);
      const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };

      function toast(text) {
        const t = $("toast"); t.textContent = text; t.style.display = "block";
        clearTimeout(toast.timer); toast.timer = setTimeout(() => t.style.display = "none", 4000);
      }
      function confirmSheet(text, okLabel) {
        return new Promise((resolve) => {
          $("sheetText").textContent = text; $("sheetOk").textContent = okLabel || "OK";
          $("sheet").style.display = "flex";
          const done = (v) => { $("sheet").style.display = "none"; $("sheetOk").onclick = $("sheetCancel").onclick = null; resolve(v); };
          $("sheetOk").onclick = () => done(true); $("sheetCancel").onclick = () => done(false);
        });
      }

      async function api(path, body) {
        const opts = { headers: { "Authorization": "Bearer " + key }, cache: "no-store" };
        if (body !== undefined) { opts.method = "POST"; opts.headers["Content-Type"] = "application/json"; opts.body = JSON.stringify(body); }
        const r = await fetch(path, opts);
        if (r.status === 401) { forget(); throw new Error("unpaired"); }
        return r;
      }
      async function act(body) {
        try {
          const r = await api("api/action", body);
          const j = await r.json().catch(() => ({}));
          if (j.needsConfirm) {
            if (await confirmSheet(j.error, j.okLabel || "Take anyway")) return act(Object.assign({}, body, { confirm: true }));
            return j;
          }
          if (!r.ok || j.ok === false) toast(j.error || "Spotter couldn't do that.");
          refresh();
          return j;
        } catch (e) { if (e.message !== "unpaired") toast("Can't reach Spotter right now."); }
      }

      function forget() {
        localStorage.removeItem(store); key = null; state = null;
        showPair("This phone isn't paired any more. Pair it again from the Mac.");
      }

      // ---------- pairing ----------
      function showPair(message) {
        $("mainView").classList.add("hidden"); $("pairView").classList.remove("hidden");
        $("pairMsg").textContent = message || "";
        const m = location.hash.match(/pair=(\d{6})/);
        if (m) { $("code").value = m[1]; history.replaceState(null, "", location.pathname + location.search); $("name").focus(); }
      }
      $("pairBtn").onclick = async () => {
        const code = $("code").value.replace(/\D/g, ""), name = $("name").value.trim();
        if (code.length !== 6) { $("pairMsg").textContent = "Type the six-digit code from the Mac."; return; }
        $("pairBtn").disabled = true; $("pairMsg").textContent = "";
        try {
          const r = await fetch("api/pair", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code, name }) });
          const j = await r.json().catch(() => ({}));
          if (r.ok && j.key) { key = j.key; localStorage.setItem(store, key); start(); }
          else $("pairMsg").textContent = j.error || "That didn't work. Check the code on the Mac.";
        } catch { $("pairMsg").textContent = "Can't reach Spotter. Is this phone on the church Wi-Fi?"; }
        $("pairBtn").disabled = false;
      };

      // ---------- main screen ----------
      function start() {
        $("pairView").classList.add("hidden"); $("mainView").classList.remove("hidden");
        if (!polling) { polling = true; loop(); }
      }
      async function loop() {
        while (key) {
          if (!document.hidden) await refresh();
          await new Promise((r) => setTimeout(r, 1000));
        }
        polling = false;
      }
      async function refresh() {
        if (!key) return;
        try {
          const r = await api("api/state");
          if (!r.ok) throw new Error("bad");
          state = await r.json(); failures = 0; $("dot").className = "dot ok"; render();
        } catch (e) {
          if (e.message === "unpaired") return;
          failures++; if (failures > 2) $("dot").className = "dot bad";
        }
      }

      function render() {
        const s = state;
        $("who").textContent = s.deviceName || "";
        $("rehearsal").classList.toggle("hidden", !s.rehearsal);
        // modes
        const modes = $("modes"); modes.replaceChildren();
        for (const m of s.modes) {
          const b = el("button", m.id === s.mode ? "on" : "", m.title);
          b.onclick = () => { if (m.id !== s.mode) act({ action: "setMode", mode: m.id }); };
          modes.append(b);
        }
        // switcher
        $("switcher").classList.toggle("hidden", !s.switcherOn);
        if (s.switcherOn) {
          const src = $("sources"); src.replaceChildren();
          for (const x of s.sources) {
            const b = el("button", x.program ? "live" : (x.preview ? "next" : ""), x.name);
            b.onclick = () => act({ action: "take", source: x.source });
            src.append(b);
          }
          $("mixBtn").classList.toggle("hidden", !s.smoothTakes);
          const keys = $("keys"); keys.replaceChildren();
          $("keysLabel").classList.toggle("hidden", s.keys.length === 0);
          for (const k of s.keys) {
            const b = el("button", k.on ? "on" : "", k.name);
            b.onclick = () => act({ action: "toggleKey", number: k.number });
            keys.append(b);
          }
          $("fixRow").classList.toggle("hidden", !s.fixLyrics);
          $("fixBtn").textContent = s.fixLyrics || "";
          $("fixBtn").onclick = () => act({ action: "fixLyrics" });
          const voice = $("voiceMsg"); voice.textContent = s.director ? "🎙 " + s.director : ""; voice.classList.toggle("hidden", !s.director);
          const warn = $("lyricsMsg"); warn.textContent = s.lyricsWarning || ""; warn.classList.toggle("hidden", !s.lyricsWarning);
          const msg = $("switcherMsg"); msg.textContent = s.switcherMessage || ""; msg.classList.toggle("hidden", !s.switcherMessage);
        }
        const rec = s.recording;
        $("recording").classList.toggle("hidden", !rec);
        if (rec) {
          $("recWarnings").replaceChildren(...rec.warnings.map((w) => el("div", "msg", w)));
          $("recLines").replaceChildren(...rec.lines.map((l) => el("div", "", l)));
          $("recBtn").classList.toggle("hidden", !rec.canRecord);
          $("recBtn").onclick = () => act({ action: "record", on: true });
          $("recStopBtn").classList.toggle("hidden", !rec.recording);
          $("recStopBtn").onclick = () => act({ action: "record", on: false });
          const lb = $("liveBtn");
          lb.textContent = rec.live ? "End stream…" : "Go live…"; lb.className = (rec.live ? "live" : "") + (rec.canStream ? "" : " hidden");
          lb.onclick = () => act({ action: "stream", on: !rec.live });
          const m = $("recMsg"); m.textContent = rec.message || ""; m.classList.toggle("hidden", !rec.message);
        }
        renderCameras();
        if (s.learn) {
          $("learnLine").textContent = s.learn.status;
          const lb = $("learnBtn");
          lb.textContent = s.learn.on ? "Stop watching (write the report)" : "Watch the operators";
          lb.className = s.learn.on ? "on" : "";
          lb.onclick = async () => {
            if (!s.learn.on && !(await confirmSheet("Spotter will keep its hands off every camera and the switcher, and watch the operators until you stop it.", "Start"))) return;
            act({ action: "learn", on: !s.learn.on });
          };
          $("learnReport").classList.toggle("hidden", !s.learn.headline);
          $("learnHeadline").textContent = s.learn.headline || "";
          $("learnCoaching").textContent = s.learn.coaching || "";
        }
        $("claude").classList.toggle("hidden", !s.claudeConnector);
      }

      const cards = new Map();
      function renderCameras() {
        const box = $("cameras");
        const ids = new Set(state.cameras.map((c) => c.id));
        for (const [id, card] of cards) if (!ids.has(id)) { card.root.remove(); cards.delete(id); }
        for (const c of state.cameras) {
          let card = cards.get(c.id);
          if (!card) { card = makeCard(c); cards.set(c.id, card); }
          box.append(card.root);
          updateCard(card, c);
        }
      }

      function makeCard(c) {
        const root = el("section");
        const head = el("div", "cam-head"); const name = el("strong"); const badge = el("span", "badge", "LIVE");
        head.append(name, badge);
        const pic = el("div", "pic"); const img = el("img"); img.alt = ""; const none = el("div", "none", "No picture");
        pic.append(img, none);
        const status = el("div", "status");
        const controls = el("div", "row");
        const pauseBtn = el("button"); const otherBtn = el("button", "", "Someone else"); const steerBtn = el("button", "", "Steer");
        controls.append(pauseBtn, otherBtn, steerBtn);
        const shotsLabel = el("div", "label", "Go to a saved shot"); const shots = el("div", "chips");
        const movesLabel = el("div", "label", "Play a move"); const moves = el("div", "chips");
        const pad = el("div", "pad hidden");
        const card = { root, name, badge, pic, img, none, status, pauseBtn, otherBtn, steerBtn, shotsLabel, shots, movesLabel, moves, pad, id: c.id, url: null, loading: false, visible: false };
        const dirs = [["", 0, 0, 0], ["▲", 0, 1, 0], ["", 0, 0, 0], ["◀", -1, 0, 0], ["■", 0, 0, 0], ["▶", 1, 0, 0], ["", 0, 0, 0], ["▼", 0, -1, 0], ["", 0, 0, 0]];
        for (const [label, p, t, z] of dirs) {
          if (!label) { pad.append(el("div")); continue; }
          const b = el("button", "", label);
          if (label === "■") b.onclick = () => act({ action: "stop", camera: c.id });
          else hold(b, c.id, p * 0.3, t * 0.3, z);
          pad.append(b);
        }
        const zoomOut = el("button", "", "Zoom out"); const zoomIn = el("button", "", "Zoom in");
        hold(zoomOut, c.id, 0, 0, -0.5); hold(zoomIn, c.id, 0, 0, 0.5);
        const zoomRow = el("div", "row wide"); zoomRow.append(zoomOut, zoomIn); pad.append(zoomRow);
        root.append(head, pic, status, controls, pad, shotsLabel, shots, movesLabel, moves);
        steerBtn.onclick = () => { pad.classList.toggle("hidden"); steerBtn.classList.toggle("on", !pad.classList.contains("hidden")); };
        otherBtn.onclick = () => act({ action: "followSomeoneElse", camera: c.id });
        pauseBtn.onclick = () => act({ action: card.paused ? "letSpotterDrive" : "pause", camera: c.id });
        observer.observe(root);
        return card;
      }

      function updateCard(card, c) {
        card.paused = c.paused;
        card.name.textContent = c.name;
        card.badge.classList.toggle("hidden", !c.onAir);
        card.pic.classList.toggle("live", c.onAir);
        card.none.classList.toggle("hidden", c.hasVideo && !!card.url);
        card.none.textContent = c.hasVideo ? "Loading picture…" : "No picture";
        card.status.textContent = c.status + (c.job && !c.paused && c.turns ? " · " + c.job : "");
        card.status.className = "status " + c.tone;
        card.pauseBtn.textContent = c.paused ? "Let Spotter drive" : "Pause";
        card.pauseBtn.classList.toggle("on", c.paused);
        card.otherBtn.classList.toggle("hidden", !c.follows || c.paused);
        for (const b of [card.pauseBtn, card.steerBtn]) b.classList.toggle("hidden", !c.turns);
        fillChips(card.shots, card.shotsLabel, c.shots, (x) => act({ action: "goToShot", camera: c.id, shot: x.id }));
        fillChips(card.moves, card.movesLabel, c.moves, (x) => act(x.active ? { action: "stop", camera: c.id } : { action: "playMove", camera: c.id, move: x.id }));
      }

      function fillChips(box, label, items, onTap) {
        label.classList.toggle("hidden", items.length === 0);
        const sig = JSON.stringify(items);
        if (box.dataset.sig === sig) return;
        box.dataset.sig = sig; box.replaceChildren();
        for (const x of items) { const b = el("button", x.active ? "on" : "", (x.active ? "■ " : "") + x.name); b.onclick = () => onTap(x); box.append(b); }
      }

      // Hold-to-steer: repeat while held; Spotter stops the camera if repeats stop arriving.
      function hold(button, camera, pan, tilt, zoom) {
        let timer = null;
        const send = (p, t, z) => api("api/action", { action: "nudge", camera, pan: p, tilt: t, zoom: z }).catch(() => {});
        const stop = () => { if (!timer) return; clearInterval(timer); timer = null; button.classList.remove("on"); send(0, 0, 0); };
        button.addEventListener("pointerdown", (e) => {
          e.preventDefault(); button.setPointerCapture(e.pointerId); button.classList.add("on");
          send(pan, tilt, zoom); clearInterval(timer); timer = setInterval(() => send(pan, tilt, zoom), 200);
        });
        for (const ev of ["pointerup", "pointercancel", "lostpointercapture"]) button.addEventListener(ev, stop);
        button.addEventListener("contextmenu", (e) => e.preventDefault());
        document.addEventListener("visibilitychange", stop);
      }

      // Pictures: only for cameras on screen, one request at a time per camera.
      const observer = new IntersectionObserver((entries) => {
        for (const en of entries) for (const card of cards.values()) if (card.root === en.target) {
          card.visible = en.isIntersecting; if (card.visible) picture(card);
        }
      });
      async function picture(card) {
        if (card.loading || !key) return;
        card.loading = true;
        try {
          while (card.visible && key && cards.get(card.id) === card) {
            if (!document.hidden) {
              const cam = state && state.cameras.find((c) => c.id === card.id);
              if (cam && cam.hasVideo) {
                const r = await api("api/camera/" + card.id + "/frame.jpg");
                if (r.ok) {
                  const url = URL.createObjectURL(await r.blob());
                  card.img.src = url; if (card.url) URL.revokeObjectURL(card.url); card.url = url;
                  card.none.classList.add("hidden");
                }
              }
            }
            await new Promise((r) => setTimeout(r, 350));
          }
        } catch {}
        card.loading = false;
      }

      $("claudeBtn").onclick = async () => {
        try {
          const r = await api("api/connect-code", {});
          const j = await r.json().catch(() => ({}));
          if (!r.ok || !j.code) { toast(j.error || "Spotter couldn't make a code."); return; }
          $("claudeAddr").textContent = j.connector;
          $("claudeCode").textContent = j.code.slice(0, 3) + " " + j.code.slice(3);
          $("claudeHow").classList.remove("hidden");
        } catch (e) { if (e.message !== "unpaired") toast("Can't reach Spotter right now."); }
      };
      $("copyAddr").onclick = async () => {
        try { await navigator.clipboard.writeText($("claudeAddr").textContent); $("copyAddr").textContent = "Copied"; }
        catch { toast("Press and hold the address to copy it."); }
      };
      $("mixBtn").onclick = () => act({ action: "auto" });
      $("cutBtn").onclick = () => act({ action: "cut" });
      $("ftbBtn").onclick = async () => { if (await confirmSheet("Fade the screen to black? Press it again to fade back in.", "Fade to black")) act({ action: "fadeToBlack" }); };
      document.addEventListener("visibilitychange", () => { if (!document.hidden) { refresh(); for (const c of cards.values()) if (c.visible) picture(c); } });

      if (key && !/pair=/.test(location.hash)) start(); else showPair();
    })();
    </script>
    </body>
    </html>
    """#
}
