// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Cruxbit Labs
// agent-bridge site: copy buttons, the example tabs and their terminal replays, the docs' "on this page" highlight,
// heading anchors, and mermaid diagrams in the page's light or dark palette.
(() => {
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  const sysDark = matchMedia("(prefers-color-scheme: dark)");
  const root = document.documentElement;
  const isDark = () => root.dataset.theme ? root.dataset.theme === "dark" : sysDark.matches;
  const themeChanged = () => window.dispatchEvent(new Event("ab-theme"));
  sysDark.addEventListener("change", () => { if (!root.dataset.theme) themeChanged(); });
  document.querySelectorAll("[data-theme-toggle]").forEach((b) => b.addEventListener("click", () => {
    root.dataset.theme = isDark() ? "light" : "dark";
    try { localStorage.setItem("ab-theme", root.dataset.theme); } catch { /* private browsing */ }
    themeChanged();
  }));

  // copy buttons: data-copy names the <pre> to copy; the "›" prompt marks are left out
  document.querySelectorAll("button.copy").forEach((b) => {
    b.addEventListener("click", async () => {
      const src = document.getElementById(b.dataset.copy);
      if (!src) return;
      const text = src.innerText.split("\n").map((l) => l.replace(/^›\s?/, "")).join("\n").trim();
      const label = b.dataset.label || (b.dataset.label = b.textContent);
      try { await navigator.clipboard.writeText(text); b.textContent = b.dataset.done || "Copied"; b.classList.add("done"); }
      catch { b.textContent = "Ctrl+C"; getSelection().selectAllChildren(src); }
      setTimeout(() => { b.textContent = label; b.classList.remove("done"); }, 1600);
    });
  });

  // languages: remember the one a visitor reads in; on the English page, offer theirs when there's a translation
  const store = {
    get: (k) => { try { return localStorage.getItem(k); } catch { return null; } },
    set: (k, v) => { try { localStorage.setItem(k, v); } catch { /* private browsing */ } },
  };
  const pageLang = document.body.dataset.lang;
  if (pageLang) store.set("ab-lang", pageLang);
  document.querySelectorAll(".lang-menu a[hreflang]").forEach((a) => a.addEventListener("click", () => {
    store.set("ab-lang", a.hreflang); store.set("ab-offer", "no");
  }));
  document.addEventListener("click", (e) => {   // a click elsewhere closes the language menu
    document.querySelectorAll(".lang-menu[open]").forEach((d) => { if (!d.contains(e.target)) d.open = false; });
  });
  const offerData = document.getElementById("lang-offer");
  const bar = document.querySelector(".lang-offer");
  if (offerData && bar && store.get("ab-offer") !== "no") {
    const offers = JSON.parse(offerData.textContent);
    const match = (tag) => {
      const t = tag.toLowerCase();
      if (t.startsWith("zh")) return /hant|-tw|-hk|-mo/.test(t) ? "zh-TW" : "zh-CN";
      if (t.startsWith("pt")) return "pt-BR";
      return Object.keys(offers).find((c) => c.toLowerCase() === t.split("-")[0]) || null;
    };
    let code = null;
    for (const tag of navigator.languages || [navigator.language || ""]) {
      if (/^en(-|$)/i.test(tag)) break;   // English comes first: nothing to offer
      code = match(tag);
      if (code && offers[code]) break;
      code = null;
    }
    if (code) {
      const o = offers[code];
      bar.lang = code;
      const wrap = document.createElement("div"); wrap.className = "wrap";
      const text = document.createElement("span"); text.textContent = o.text;
      const go = document.createElement("a"); go.textContent = o.go + " →"; go.href = o.href; go.hreflang = code;
      go.addEventListener("click", () => store.set("ab-lang", code));
      const x = document.createElement("button"); x.type = "button"; x.textContent = "×"; x.setAttribute("aria-label", o.close);
      x.addEventListener("click", () => { bar.hidden = true; store.set("ab-offer", "no"); });
      wrap.append(text, go, x); bar.append(wrap); bar.hidden = false;
    }
  }
  // the docs are in English: their links home go back to the landing page in the visitor's language
  const saved = store.get("ab-lang");
  if (!pageLang && saved && saved !== "en" && /^[a-zA-Z]{2}(-[a-zA-Z]{2})?$/.test(saved)) {
    document.querySelectorAll('a[href^="../index.html"]').forEach((a) => {
      a.setAttribute("href", a.getAttribute("href").replace("../index.html", "../" + saved.toLowerCase() + "/index.html"));
    });
  }

  // the landing page: the section in view, marked in the header
  const navLinks = [...document.querySelectorAll('.home .top-nav a[href^="#"]')];
  if (navLinks.length && "IntersectionObserver" in window) {
    const byId = new Map(navLinks.map((a) => [a.hash.slice(1), a]));
    const io = new IntersectionObserver((es) => es.forEach((e) => {
      const a = byId.get(e.target.id); if (a) a.classList.toggle("here", e.isIntersecting);
    }), { rootMargin: "-45% 0px -50% 0px" });
    byId.forEach((_, id) => { const el = document.getElementById(id); if (el) io.observe(el); });
  }

  // the hero: the whole story in one drawing, a pure function of the time, so a chapter can be jumped to.
  // 01 discover (mDNS rings find the machines), 02 pair (a code on both sides), 03 offload (a bundle goes over, the
  // steps run, the results come back), 04 hand over (a task to the agent on linuxbox), 05 each machine updates itself
  const stage = document.querySelector("[data-stage]");
  if (stage) {
    const canvas = stage.querySelector("canvas"), ctx = canvas.getContext("2d");
    const card = {};
    stage.querySelectorAll("[data-m]").forEach((el) => {
      card[el.dataset.m] = { el, l1: el.querySelector(".l1"), l2: el.querySelector(".l2"), bar: el.querySelector(".mbar"),
        fill: el.querySelector(".mbar i"), last: {} };
    });
    const names = ["laptop", "buildbox", "linuxbox", "mini"];
    const ip = { laptop: "192.0.2.10", buildbox: "192.0.2.20", linuxbox: "192.0.2.30", mini: "192.0.2.40" };
    const btns = [...document.querySelectorAll("[data-ph]")];
    const capEl = document.querySelector("[data-cap]");
    const capsT = document.querySelector("template[data-caps]");
    const caps = capsT ? [...capsT.content.querySelectorAll("span")].map((x) => x.textContent) : [];
    const prompt = stage.dataset.prompt || "";
    const version = stage.dataset.version || "";
    const D = [4.8, 4.8, 6.8, 5.2, 3.8];
    const START = D.map((_, i) => D.slice(0, i).reduce((a, b) => a + b, 0));
    const TOTAL = START[4] + D[4];
    const clamp = (v) => Math.max(0, Math.min(1, v));
    const ease = (u) => u * u * (3 - 2 * u);
    const rand = (k) => { const x = Math.sin(k * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };   // seeded

    let W = 0, H = 0, hub = { x: 0, y: 0 }, s = 1;
    const pins = {}, ctrl = {}, C = {};
    const hex = (h, a) => {
      const n = parseInt(h.replace("#", ""), 16);
      return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`;
    };
    function colors() {
      const cs = getComputedStyle(stage.closest(".hero-field") || stage);
      ["ink", "blue", "green", "orange", "purple", "muted"].forEach((k) => { C[k] = cs.getPropertyValue("--st-" + k).trim() || "#1c58d6"; });
    }
    function layout() {
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      W = stage.clientWidth; H = stage.clientHeight;
      canvas.width = Math.round(W * dpr); canvas.height = Math.round(H * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      s = Math.max(0.62, Math.min(W / 620, 1));
      hub = { x: W * 0.5, y: H * 0.38 };
      names.forEach((n) => {
        const el = card[n].el, above = el.offsetTop + el.offsetHeight / 2 < hub.y;
        const p = { x: el.offsetLeft + el.offsetWidth / 2, y: above ? el.offsetTop + el.offsetHeight : el.offsetTop };
        pins[n] = p;
        ctrl[n] = { x: hub.x + (p.x - hub.x) * 1.08, y: hub.y + (p.y - hub.y) * 0.12 };
      });
    }
    const quad = (a, c, b, u) => ({ x: (1 - u) * (1 - u) * a.x + 2 * (1 - u) * u * c.x + u * u * b.x,
                                     y: (1 - u) * (1 - u) * a.y + 2 * (1 - u) * u * c.y + u * u * b.y });
    const core = () => ({ x: hub.x, y: hub.y + 3 });
    // a route between two machines: down one spoke into the LAN, out along the other
    const route = (a, b, u) => (u < 0.5 ? quad(pins[a], ctrl[a], core(), u * 2) : quad(core(), ctrl[b], pins[b], u * 2 - 1));

    function dot(x, y, r, color) { ctx.fillStyle = color; ctx.beginPath(); ctx.arc(x, y, r, 0, 6.2832); ctx.fill(); }

    function drawDecor() {
      // scattered dust, and dotted lines rising above the hub, like a data column
      for (let k = 0; k < 90; k++) {
        const x = rand(k) * W, y = rand(k + 500) * H * 0.95;
        if (Math.hypot((x - hub.x) / 1.6, y - hub.y) < 110 * s) continue;
        dot(x, y, 0.6 + rand(k + 900) * 0.9, hex(k % 7 ? C.blue : C.green, 0.12 + rand(k + 77) * 0.18));
      }
      ctx.setLineDash([1, 5]); ctx.lineWidth = 1;
      for (let k = 0; k < 9; k++) {
        const x = hub.x + (k - 4) * 22 * s + rand(k + 40) * 10, top = hub.y - 70 * s - rand(k + 60) * 170 * s;
        ctx.strokeStyle = hex(k % 3 ? C.blue : C.green, 0.3);
        ctx.beginPath(); ctx.moveTo(x, hub.y - 30 * s); ctx.lineTo(x, top); ctx.stroke();
        dot(x, top, 1.6, hex(k % 3 ? C.blue : C.green, 0.6));
      }
      ctx.setLineDash([]);
    }

    function drawHub(t, activity) {
      // the rings: dots on ellipses, each turning at its own speed, brighter in front
      for (let i = 0; i < 11; i++) {
        const rx = (48 + i * 15) * s, ry = rx * 0.33, n = Math.floor(rx * 0.5), spin = t * (0.32 - i * 0.022);
        for (let j = 0; j < n; j++) {
          const a = (j / n) * 6.2832 + spin, front = Math.sin(a) > 0;
          const alpha = (front ? 0.75 : 0.28) * (1 - i / 13) * (0.75 + 0.25 * activity);
          dot(hub.x + Math.cos(a) * rx, hub.y + Math.sin(a) * ry, front ? 1.35 : 1, hex((j + i) % 6 === 0 ? C.green : C.blue, alpha));
        }
      }
      // the well: nested ellipses, deeper and darker
      for (let k = 0; k < 6; k++) {
        const rx = (46 - k * 6.5) * s, ry = rx * 0.36;
        ctx.fillStyle = hex(C.blue, 0.1 + k * 0.13);
        ctx.beginPath(); ctx.ellipse(hub.x, hub.y + k * 2.6 * s, rx, ry, 0, 0, 6.2832); ctx.fill();
      }
      ctx.strokeStyle = hex(C.blue, 0.7); ctx.lineWidth = 1.2;
      ctx.beginPath(); ctx.ellipse(hub.x, hub.y, 47 * s, 47 * s * 0.33, 0, 0, 6.2832); ctx.stroke();
      // work rising out of the well
      for (let k = 0; k < 70; k++) {
        const period = 2.2 + rand(k) * 1.4, ph = ((t + rand(k + 3) * period) % period) / period;
        const lift = (60 + rand(k + 8) * 150) * s;
        const x = hub.x + (rand(k + 11) - 0.5) * 70 * s + Math.sin(ph * 6 + k) * 3;
        const a = (k < 18 ? 0.35 : activity) * (1 - ph) * 0.85;
        if (a > 0.02) dot(x, hub.y - 6 - ph * lift, 1.2, hex(k % 4 ? C.blue : C.green, a));
      }
    }

    function spoke(n, alpha) {
      if (alpha <= 0) return;
      const a = pins[n], c = ctrl[n], b = core();
      ctx.setLineDash([1.5, 4.5]); ctx.lineWidth = 1; ctx.strokeStyle = hex(C.blue, alpha);
      ctx.beginPath(); ctx.moveTo(a.x, a.y); ctx.quadraticCurveTo(c.x, c.y, b.x, b.y); ctx.stroke();
      ctx.setLineDash([]);
    }
    function lock(x, y, alpha) {
      ctx.fillStyle = hex(C.blue, alpha); ctx.strokeStyle = hex(C.blue, alpha); ctx.lineWidth = 1.3;
      ctx.beginPath(); ctx.arc(x, y - 3, 2.6, Math.PI, 0); ctx.stroke();
      ctx.fillRect(x - 3.6, y - 2.6, 7.2, 5.6);
    }
    function link(a, b, progress, alpha) {   // a paired link, drawn as far as progress
      if (progress <= 0) return;
      ctx.strokeStyle = hex(C.blue, alpha); ctx.lineWidth = 1.6; ctx.beginPath();
      const steps = 60;
      for (let i = 0; i <= steps * progress; i++) { const p = route(a, b, i / steps); if (i) ctx.lineTo(p.x, p.y); else ctx.moveTo(p.x, p.y); }
      ctx.stroke();
      if (progress >= 1) [0.16, 0.84].forEach((u) => { const p = route(a, b, u); lock(p.x, p.y, alpha); });   // key-only
    }
    function flow(a, b, now, t0, t1, color) {   // particles along a route, sent between t0 and t1
      for (let k = 0, st = t0; st <= t1; k++, st += 0.075) {
        const age = now - st;
        if (age < 0 || age > 1) continue;
        const u = ease(age), off = (rand(k + st * 10) - 0.5) * 7;
        for (let tr = 0; tr < 3; tr++) {
          const q = route(a, b, Math.max(0, u - tr * 0.025));
          dot(q.x + off, q.y + off * 0.4, 2.2 - tr * 0.6, hex(color, 0.9 - tr * 0.28));
        }
      }
    }
    function ripples(n, pt) {   // mDNS announcements: dotted rings from the machine
      const p = pins[n];
      for (let r = 0; r < 3; r++) {
        const age = pt - r * 0.9;
        if (age < 0 || age > 2.6) continue;
        const rad = age * 230 * s;
        ctx.setLineDash([1.5, 5]); ctx.lineWidth = 1.2; ctx.strokeStyle = hex(C.green, 0.5 * (1 - age / 2.6));
        ctx.beginPath(); ctx.ellipse(p.x, p.y, rad, rad * 0.62, 0, 0, 6.2832); ctx.stroke();
      }
      ctx.setLineDash([]);
    }
    function spinner(n, u) {   // updating itself: an arc turning on its pin, then a check
      const p = pins[n];
      if (u < 1) {
        ctx.strokeStyle = hex(C.green, 0.9); ctx.lineWidth = 2;
        ctx.beginPath(); ctx.arc(p.x, p.y, 9, u * 12, u * 12 + 4); ctx.stroke();
      } else {
        dot(p.x, p.y, 8, hex(C.green, 0.95));
        ctx.strokeStyle = "#ffffff"; ctx.lineWidth = 1.8;
        ctx.beginPath(); ctx.moveTo(p.x - 3.5, p.y); ctx.lineTo(p.x - 1, p.y + 2.6); ctx.lineTo(p.x + 3.6, p.y - 2.6); ctx.stroke();
      }
    }

    // the cards' text, set only when it changes
    const esc = (v) => v.replace(/&/g, "&amp;").replace(/</g, "&lt;");
    function set(n, st) {
      const c = card[n], l = c.last;
      ["on", "hot", "dim"].forEach((k) => { if (!!st[k] !== l[k]) { c.el.classList.toggle(k, !!st[k]); l[k] = !!st[k]; } });
      const h1 = st.l1 || "", h2 = st.l2 || "";
      if (h1 !== l.l1) { c.l1.innerHTML = h1; l.l1 = h1; }
      if (h2 !== l.l2) { c.l2.innerHTML = h2; l.l2 = h2; }
      const bar = st.bar == null ? "" : st.bar.toFixed(3) + (st.barKind || "");
      if (bar !== l.bar) {
        c.bar.style.visibility = st.bar == null ? "hidden" : "visible";
        c.fill.style.width = ((st.bar || 0) * 100).toFixed(1) + "%";
        c.bar.classList.toggle("done", st.barKind === "done"); c.bar.classList.toggle("msgs", st.barKind === "msgs");
        l.bar = bar;
      }
    }
    const ok = (v) => `<span class="ok">${v}</span>`;
    const code = (v) => `<span class="code">CODE ${v}</span>`;
    const msg = (v) => `<span class="msg">${v}</span>`;
    const paired = () => ({ on: 1, l1: ok("✓ paired"), l2: "idle" });
    const unpaired = () => ({ on: 1, dim: 1, l1: "found · mDNS", l2: "not paired" });
    const stagger = { laptop: 0, buildbox: 0.14, linuxbox: 0.28, mini: 0.42 };

    function frame(T) {
      const ph = T < START[1] ? 0 : T < START[2] ? 1 : T < START[3] ? 2 : T < START[4] ? 3 : 4;
      const pt = T - START[ph], p = pt / D[ph];
      ctx.clearRect(0, 0, W, H);
      drawDecor();
      // discovery: a machine is found when the first ring reaches it
      const found = {};
      names.forEach((n) => {
        if (n === "laptop") { found[n] = 1; return; }
        const d = Math.hypot(pins[n].x - pins.laptop.x, (pins[n].y - pins.laptop.y) / 0.62);
        found[n] = ph > 0 ? 1 : clamp((pt * 230 * s - d) / 60);
      });
      const activity = ph === 2 ? (p > 0.4 && p < 0.86 ? 1 : 0.35) : ph === 3 && p > 0.45 && p < 0.85 ? 0.7 : 0.15;
      drawHub(T, activity);
      names.forEach((n) => spoke(n, 0.45 * found[n]));
      if (ph === 0) ripples("laptop", pt);
      // pair links: buildbox, then linuxbox (mini is found, never paired)
      const lb = ph === 1 ? clamp((p - 0.05) / 0.3) : ph > 1 ? 1 : 0;
      const ll = ph === 1 ? clamp((p - 0.56) / 0.3) : ph > 1 ? 1 : 0;
      link("laptop", "buildbox", lb, ph === 2 ? 0.85 : 0.5);
      link("laptop", "linuxbox", ll, ph === 3 ? 0.85 : 0.5);
      if (ph === 2) {
        flow("laptop", "buildbox", pt, D[2] * 0.26, D[2] * 0.4, C.blue);
        flow("buildbox", "laptop", pt, D[2] * 0.84, D[2] * 0.93, C.green);
      }
      if (ph === 3) {
        flow("laptop", "linuxbox", pt, D[3] * 0.1, D[3] * 0.24, C.purple);
        flow("linuxbox", "laptop", pt, D[3] * 0.32, D[3] * 0.36, C.purple);
        flow("linuxbox", "laptop", pt, D[3] * 0.58, D[3] * 0.61, C.purple);
        flow("linuxbox", "laptop", pt, D[3] * 0.84, D[3] * 0.9, C.green);
      }
      if (ph === 4) names.forEach((n) => { const u = (p - stagger[n]) / 0.3; if (u > 0) spinner(n, Math.min(u, 1)); });

      const st = {};
      if (ph === 0) {
        st.laptop = { on: 1, hot: 1, l1: "$ agent-bridge pair", l2: p < 0.72 ? "announcing on the LAN…" : ok("found 3 machines") };
        ["buildbox", "linuxbox", "mini"].forEach((n) => { st[n] = { on: found[n] > 0.5, l1: "found · mDNS", l2: ip[n] }; });
      } else if (ph === 1) {
        const second = p >= 0.53;
        st.laptop = { on: 1, hot: 1, l1: second ? "pairing with linuxbox" : "pairing with buildbox", l2: code(second ? "731 206" : "482 913") };
        st.buildbox = { on: 1, hot: !second, l1: second ? ok("✓ paired") : code("482 913"),
          l2: p < 0.36 ? "same code? [y/N] " + (p > 0.24 ? "y" : "") : ok("host key pinned") };
        st.linuxbox = second
          ? { on: 1, hot: 1, l1: p < 0.86 ? code("731 206") : ok("✓ paired"), l2: p < 0.86 ? "same code? [y/N] y" : ok("host key pinned") }
          : { on: 1, l1: "found · mDNS", l2: ip.linuxbox };
        st.mini = unpaired();
      } else if (ph === 2) {
        const typed = Math.round(clamp(p / 0.22) * prompt.length);
        st.laptop = { on: 1, hot: 1, l1: "› " + esc(prompt.slice(0, typed)),
          l2: p < 0.24 ? "" : p < 0.42 ? "$ agent-bridge buildbox sync tests" : p < 0.9 ? "$ agent-bridge buildbox job tests" : ok("✓ 214 passed on buildbox") };
        const run = clamp((p - 0.42) / 0.42), cpu = 62 + Math.round(30 * Math.abs(Math.sin(T * 3.1)));
        st.buildbox = { on: 1, hot: p > 0.26,
          l1: p < 0.26 ? ok("✓ paired") : p < 0.42 ? "receiving a bundle (48K)" : run < 0.45 ? "job tests · 01-cargo-clippy"
            : run < 1 ? "job tests · 02-cargo-test" : ok("✓ exit 0 · 214 passed"),
          l2: p > 0.42 && run < 1 ? `cpu ${cpu}%  ram 21.0/64.0 GB` : "cpu 6%", bar: p < 0.42 ? null : run, barKind: run >= 1 ? "done" : "" };
        st.linuxbox = paired(); st.mini = unpaired();
      } else if (ph === 3) {
        const work = clamp((p - 0.38) / 0.46);
        st.laptop = { on: 1, hot: 1, l1: "$ agent-bridge linuxbox task new", l2: p < 0.88 ? '"Port the config loader"' : ok("✓ done · branch feat-paths") };
        st.linuxbox = { on: 1, hot: p > 0.2,
          l1: p < 0.22 ? ok("✓ paired") : p < 0.36 ? msg("task: proposed") : p < 0.42 ? msg("task: accepted")
            : p < 0.86 ? msg(`task: running ${Math.round(work * 100)}%`) : ok("task: done"),
          l2: p < 0.42 ? "" : p < 0.86 ? (work < 0.5 ? "parser done, tests next" : "tests next") : ok("14 tests pass"),
          bar: p < 0.42 ? null : work, barKind: work >= 1 ? "done" : "msgs" };
        st.buildbox = paired(); st.mini = unpaired();
      } else {
        names.forEach((n) => {
          const u = (p - stagger[n]) / 0.3;
          st[n] = { on: 1, dim: n === "mini" && u < 0, l1: u >= 1 ? ok(`✓ ${version} · up to date`) : "agent-bridge update",
            l2: u < 0 ? "" : u < 1 ? "checking releases…" : "updated itself" };
        });
      }
      names.forEach((n) => set(n, st[n]));

      // the chapters under the drawing
      btns.forEach((b, i) => {
        b.classList.toggle("on", i === ph); b.classList.toggle("past", i < ph);
        b.style.setProperty("--p", i === ph ? (p * 100).toFixed(1) + "%" : "0%");
        if (i === ph) b.setAttribute("aria-current", "step"); else b.removeAttribute("aria-current");
      });
      if (capEl && capEl.dataset.ph !== String(ph)) { capEl.textContent = caps[ph] || ""; capEl.dataset.ph = String(ph); }
    }

    let t0 = performance.now(), raf = 0, running = false, still = reduce.matches, shown = 2;
    const tick = (now) => { frame(((now - t0) / 1000) % TOTAL); raf = requestAnimationFrame(tick); };
    const play = () => { if (!running && !still) { running = true; raf = requestAnimationFrame(tick); } };
    const pause = () => { running = false; cancelAnimationFrame(raf); };
    const showStill = (i) => { shown = i; frame(START[i] + D[i] * 0.97); };   // reduced motion: each chapter as it ends
    btns.forEach((b) => b.addEventListener("click", () => {
      const i = +b.dataset.ph;
      if (still) showStill(i); else t0 = performance.now() - START[i] * 1000;
    }));
    let rt = 0;
    const redraw = () => { colors(); layout(); if (still) showStill(shown); };
    window.addEventListener("resize", () => { clearTimeout(rt); rt = setTimeout(redraw, 120); });
    window.addEventListener("ab-theme", redraw);
    reduce.addEventListener("change", () => { still = reduce.matches; if (still) { pause(); showStill(shown); } else play(); });
    colors(); layout();
    if (still) showStill(2);
    else if ("IntersectionObserver" in window) new IntersectionObserver((es) => (es[0].isIntersecting ? play() : pause())).observe(stage);
    else play();
  }

  // halftone dot fields behind the security panels: dot size follows a few soft blobs, drawn once per size
  const fields = [...document.querySelectorAll("canvas[data-halftone]")];
  if (fields.length) {
    const g = (x, y, cx, cy, r) => Math.exp(-((x - cx) ** 2 + (y - cy) ** 2) / (2 * r * r));
    const mix = (a, b, t) => a.map((v, i) => Math.round(v + (b[i] - v) * t));
    const paint = (cv) => {
      const dpr = Math.min(window.devicePixelRatio || 1, 2), w = cv.clientWidth, h = cv.clientHeight;
      if (!w || !h) return;
      cv.width = Math.round(w * dpr); cv.height = Math.round(h * dpr);
      const ctx = cv.getContext("2d"); ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.clearRect(0, 0, w, h);
      const kind = cv.dataset.halftone, blue = kind === "blue", card = /^c\d$/.test(kind);
      const step = card ? Math.max(11, Math.min(14, w / 30)) : Math.max(13, Math.min(18, w / 34));
      let cardCol = [124, 196, 255], heroCol = [36, 80, 127];
      if (kind === "hero") {
        const hx = getComputedStyle(cv).getPropertyValue("--st-blue").trim().replace("#", "");
        if (/^[0-9a-f]{6}$/i.test(hx)) heroCol = [0, 2, 4].map((o) => parseInt(hx.slice(o, o + 2), 16));
      }
      if (card) {
        const hx = getComputedStyle(cv).getPropertyValue("--" + kind).trim().replace("#", "");
        if (/^[0-9a-f]{6}$/i.test(hx)) cardCol = [0, 2, 4].map((o) => parseInt(hx.slice(o, o + 2), 16));
      }
      for (let y = step / 2; y < h; y += step) {
        for (let x = step / 2; x < w; x += step) {
          const nx = x / w, ny = y / h;
          let i, col;
          if (kind === "hero") {   // the hero: faint, in two corners, nothing under the text or the drawing
            i = Math.max(g(nx, ny, 0.0, 1.0, 0.24), 0.85 * g(nx, ny, 1.0, 0.0, 0.2));
            i *= 1 - 0.95 * g(nx, ny, 0.3, 0.5, 0.2);
            // a hue gradient across the hero: blue, violet, then lime (teal on light paper)
            const stops = true ? [[124, 196, 255], [201, 167, 255], [182, 255, 59]] : [[29, 111, 209], [122, 79, 216], [15, 139, 141]];
            const t = Math.max(0, Math.min(1, nx * 0.75 + (1 - ny) * 0.25));
            col = t < 0.5 ? mix(stops[0], stops[1], t * 2) : mix(stops[1], stops[2], (t - 0.5) * 2);
          } else if (card) {   // a card in Ask Claude: a glow of dots around its window, in the card's colour
            // like the security panel: a band along the top, a column down the right, strongest bottom-right
            i = Math.max(g(nx, ny, 0.96, 0.78, 0.3), 0.8 * g(nx, ny, 0.12, 0.0, 0.26), 0.22 + 0.16 * Math.sin(nx * 7 + ny * 4));
            i *= nx > 0.8 || ny < 0.13 ? 1 : 0.2;
            col = cardCol;
          } else if (blue) {
            i = Math.max(g(nx, ny, 0.92, 0.72, 0.28), 0.75 * g(nx, ny, 0.15, 0.04, 0.22), 0.2 + 0.18 * Math.sin(nx * 7 + ny * 4));
            i *= 1 - 0.97 * g(nx, ny, 0.36, 0.56, 0.3);   // quiet under the text
            i *= nx > 0.8 || ny < 0.16 ? 1 : 0.35;
            col = mix([59, 130, 246], [124, 196, 255], Math.min(1, i));
          } else {
            i = Math.max(g(nx, ny, 0.45, -0.05, 0.42), 0.55 * g(nx, ny, 0.95, 0.55, 0.22));
            i *= Math.max(0, 1 - ny * 2.6);   // only the top third
            col = mix([255, 193, 94], [182, 255, 59], Math.max(0, Math.min(1, 1 - ny * 1.4)));
          }
          i = Math.max(0, Math.min(1, i));
          const r = 0.5 + i * step * 0.3;
          ctx.fillStyle = `rgba(${col[0]},${col[1]},${col[2]},${kind === "hero" ? 0.08 + 0.55 * i : card ? 0.1 + 0.85 * i : 0.18 + 0.8 * i})`;
          ctx.beginPath(); ctx.arc(x, y, r, 0, 6.2832); ctx.fill();
        }
      }
    };
    const all = () => fields.forEach(paint);
    let ht = 0;
    window.addEventListener("resize", () => { clearTimeout(ht); ht = setTimeout(all, 150); });
    window.addEventListener("ab-theme", () => setTimeout(all, 30));
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(all); else all();
    all();
  }

  // terminal replays: commands are typed, output appears line by line
  const plays = new WeakMap();
  function play(term) {
    const pre = term.querySelector("pre");
    if (!pre) return;
    if (!plays.has(term)) plays.set(term, { html: pre.innerHTML, timer: 0 });
    const st = plays.get(term);
    clearTimeout(st.timer);
    if (reduce.matches) { pre.innerHTML = st.html; return; }
    const lines = st.html.split("\n");
    pre.innerHTML = "";
    term.classList.add("playing");
    let i = 0;
    const next = () => {
      if (i >= lines.length) { term.classList.remove("playing"); return; }
      const line = lines[i++];
      const isCmd = line.startsWith('<span class="c">$');
      if (!isCmd) {
        pre.innerHTML += (i > 1 ? "\n" : "") + line;
        st.timer = setTimeout(next, line.trim() === "" ? 60 : 110);
        return;
      }
      // type the command's text, then show it with its markup
      const tmp = document.createElement("span"); tmp.innerHTML = line;
      const text = tmp.textContent;
      const before = pre.innerHTML + (i > 1 ? "\n" : "");
      let n = 0;
      const type = () => {
        n += 2;
        if (n < text.length) {
          pre.innerHTML = before + '<span class="c">' + text.slice(0, n).replace(/&/g, "&amp;").replace(/</g, "&lt;") + "</span>";
          st.timer = setTimeout(type, 14);
        } else { pre.innerHTML = before + line; st.timer = setTimeout(next, 260); }
      };
      type();
    };
    next();
  }
  document.querySelectorAll("[data-play] .replay").forEach((b) => b.addEventListener("click", () => play(b.closest("[data-play]"))));

  // first replay when the examples scroll into view
  const examples = document.querySelector(".ex-more") || document.getElementById("examples");
  if (examples && "IntersectionObserver" in window) {
    const io = new IntersectionObserver((es) => {
      if (es.some((e) => e.isIntersecting)) {
        io.disconnect();
        const visible = examples.querySelector('[role="tabpanel"]:not([hidden]) [data-play]');
        if (visible) play(visible);
      }
    }, { threshold: 0.35 });
    io.observe(examples);
  }

  // the replays sit in a fold: start the visible one when it opens
  const more = document.querySelector(".ex-more");
  if (more) more.addEventListener("toggle", () => {
    const v = more.open && more.querySelector('[role="tabpanel"]:not([hidden]) [data-play]');
    if (v) play(v);
  });

  // tabs (arrow keys move between them)
  const tabs = [...document.querySelectorAll('[role="tab"]')];
  function select(t, focus) {
    tabs.forEach((x) => {
      const on = x === t;
      x.setAttribute("aria-selected", on); x.tabIndex = on ? 0 : -1;
      document.getElementById(x.getAttribute("aria-controls")).hidden = !on;
    });
    if (focus) t.focus();
    const term = document.getElementById(t.getAttribute("aria-controls")).querySelector("[data-play]");
    if (term) play(term);
  }
  tabs.forEach((t, i) => {
    t.addEventListener("click", () => select(t));
    t.addEventListener("keydown", (e) => {
      const d = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
      if (d) { e.preventDefault(); select(tabs[(i + d + tabs.length) % tabs.length], true); }
      if (e.key === "Home") { e.preventDefault(); select(tabs[0], true); }
      if (e.key === "End") { e.preventDefault(); select(tabs[tabs.length - 1], true); }
    });
  });

  // docs: an anchor on each section heading, and the section in view marked in "On this page"
  const body = document.querySelector(".doc-body");
  if (body) {
    body.querySelectorAll("h2[id], h3[id]").forEach((h) => {
      const a = document.createElement("a");
      a.className = "anchor"; a.href = "#" + h.id; a.textContent = "#";
      a.setAttribute("aria-label", "Link to this section");
      h.appendChild(a);
    });
    const links = new Map([...document.querySelectorAll(".doc-toc a")].map((a) => [decodeURIComponent(a.hash.slice(1)), a]));
    if (links.size && "IntersectionObserver" in window) {
      const io = new IntersectionObserver((es) => {
        es.forEach((e) => {
          if (!e.isIntersecting) return;
          links.forEach((a) => a.classList.remove("active"));
          const a = links.get(e.target.id); if (a) a.classList.add("active");
        });
      }, { rootMargin: "-80px 0px -70% 0px" });
      body.querySelectorAll("h2[id]").forEach((h) => io.observe(h));
    }
  }

  // mermaid, drawn in the palette that matches the page; drawn again when the system switches light/dark
  const diagrams = [...document.querySelectorAll("pre.mermaid")];
  if (diagrams.length) {
    diagrams.forEach((d) => { d.dataset.src = d.textContent; });

    const draw = async () => {
      if (!window.mermaid) return;
      diagrams.forEach((d) => { d.removeAttribute("data-processed"); d.textContent = d.dataset.src; });
      const v = isDark()
        ? { darkMode: true, background: "#0B1C15", primaryColor: "#10261C", primaryTextColor: "#EEF5F0", primaryBorderColor: "#4F6B5C",
            secondaryColor: "#0E2219", tertiaryColor: "#0B1C15", lineColor: "#8AA396", textColor: "#EEF5F0",
            clusterBkg: "#0B1C15", clusterBorder: "#1E3A2D", edgeLabelBackground: "#0B1C15", noteBkgColor: "#2e2a1a",
            noteBorderColor: "#9e6a03", noteTextColor: "#EEF5F0", actorBkg: "#10261C", actorBorder: "#4F6B5C",
            signalColor: "#EEF5F0", signalTextColor: "#EEF5F0", labelBoxBkgColor: "#10261C", labelBoxBorderColor: "#4F6B5C" }
        : { background: "#ffffff", primaryColor: "#f6f8fa", primaryTextColor: "#1f2328", primaryBorderColor: "#8c959f",
            secondaryColor: "#ddf4ff", tertiaryColor: "#ffffff", lineColor: "#59636e", textColor: "#1f2328",
            clusterBkg: "#ffffff", clusterBorder: "#d1d9e0", edgeLabelBackground: "#ffffff", noteBkgColor: "#fff8c5",
            noteBorderColor: "#d4a72c", noteTextColor: "#1f2328", actorBkg: "#f6f8fa", actorBorder: "#8c959f",
            signalColor: "#1f2328", signalTextColor: "#1f2328", labelBoxBkgColor: "#f6f8fa", labelBoxBorderColor: "#8c959f" };
      window.mermaid.initialize({ startOnLoad: false, securityLevel: "strict", theme: "base",
        themeVariables: { ...v, fontFamily: getComputedStyle(document.body).fontFamily, fontSize: "14px" },
        flowchart: { useMaxWidth: false }, sequence: { useMaxWidth: false }, state: { useMaxWidth: false } });
      try { await window.mermaid.run({ nodes: diagrams }); } catch (e) { console.warn("mermaid:", e); }
      fit();
    };
    // fill the column, but never below 70% of the natural size (text stays readable): wider ones scroll in their box
    const fit = () => diagrams.forEach((d) => {
      const svg = d.querySelector("svg"); if (!svg) return;
      const w = svg.viewBox.baseVal && svg.viewBox.baseVal.width; if (!w) return;
      const room = d.parentElement.clientWidth - 34;
      const width = Math.max(Math.min(w, room), w * 0.7);
      svg.style.width = width + "px"; svg.style.maxWidth = "none"; svg.removeAttribute("height"); svg.style.height = "auto";
    });
    window.addEventListener("load", draw);
    let t; window.addEventListener("resize", () => { clearTimeout(t); t = setTimeout(fit, 150); });
    window.addEventListener("ab-theme", draw);
  }
})();
