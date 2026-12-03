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

  // the hero: a hand-drawn story. Every stroke and note carries data-t="in,dur[,out]" (seconds into the loop):
  // strokes draw themselves, notes settle in, the package and the sticky note travel along their path.
  // A pure function of the time, so a chapter can be jumped to, and shown as a still with reduced motion.
  const sketch = document.querySelector("[data-sketch]");
  if (sketch) {
    const D = [5, 5, 7, 5, 4];
    const START = D.map((_, i) => D.slice(0, i).reduce((a, b) => a + b, 0));
    const TOTAL = START[4] + D[4];
    const clamp = (v) => Math.max(0, Math.min(1, v));
    const ease = (u) => (u < 0.5 ? 4 * u * u * u : 1 - (-2 * u + 2) ** 3 / 2);   // a pen: slow in, quick, slow out
    const glide = (u) => -(Math.cos(Math.PI * u) - 1) / 2;
    const btns = [...document.querySelectorAll("[data-ph]")];
    const capEl = document.querySelector("[data-cap]");
    const capsT = document.querySelector("template[data-caps]");
    const caps = capsT ? [...capsT.content.querySelectorAll("span")].map((x) => x.textContent) : [];
    const items = [...sketch.querySelectorAll("[data-t]")].map((el) => {
      const [a, d, o] = el.dataset.t.split(",").map(Number);
      const it = { el, a, d: d || 0.001, o: Number.isFinite(o) ? o : null, kind: el.classList.contains("ink") ? "ink" : el.dataset.move ? "move" : "fade" };
      if (it.kind === "move") { it.path = sketch.querySelector("#" + el.dataset.move); it.len = it.path ? it.path.getTotalLength() : 0; }
      return it;
    });
    let lastPh = -1;
    function frame(T) {
      for (const it of items) {
        const p = clamp((T - it.a) / it.d), gone = it.o === null ? 0 : glide(clamp((T - it.o) / 0.7));
        const s = it.el.style;
        if (it.kind === "ink") { s.strokeDashoffset = String(1 - ease(p)); s.opacity = String(1 - gone); }
        else if (it.kind === "move") {
          if (p <= 0 || p >= 1 || !it.path) { s.opacity = "0"; continue; }
          const pt = it.path.getPointAtLength(glide(p) * it.len);
          it.el.setAttribute("transform", `translate(${pt.x.toFixed(1)} ${pt.y.toFixed(1)})`);
          s.opacity = String(Math.min(1, p * 6, (1 - p) * 6));
        } else { s.opacity = String(ease(p) * (1 - gone)); s.transform = `translateY(${((1 - glide(p)) * 5).toFixed(2)}px)`; }
      }
      const ph = T < START[1] ? 0 : T < START[2] ? 1 : T < START[3] ? 2 : T < START[4] ? 3 : 4, prog = (T - START[ph]) / D[ph];
      btns.forEach((b, i) => {
        b.classList.toggle("on", i === ph); b.classList.toggle("past", i < ph);
        b.style.setProperty("--p", i === ph ? (prog * 100).toFixed(1) + "%" : "0%");
        if (i === ph) b.setAttribute("aria-current", "step"); else b.removeAttribute("aria-current");
      });
      if (capEl && ph !== lastPh) { capEl.textContent = caps[ph] || ""; lastPh = ph; }
    }
    let t0 = performance.now(), raf = 0, running = false, still = reduce.matches, shown = 2;
    const tick = (now) => { frame(((now - t0) / 1000) % TOTAL); raf = requestAnimationFrame(tick); };
    const play = () => { if (!running && !still) { running = true; raf = requestAnimationFrame(tick); } };
    const pause = () => { running = false; cancelAnimationFrame(raf); };
    const showStill = (i) => { shown = i; frame(START[i] + D[i] - 0.05); };
    btns.forEach((b) => b.addEventListener("click", () => {
      const i = +b.dataset.ph;
      if (still) showStill(i); else t0 = performance.now() - START[i] * 1000;
    }));
    reduce.addEventListener("change", () => { still = reduce.matches; if (still) { pause(); showStill(shown); } else play(); });
    if (still) showStill(2);
    else if ("IntersectionObserver" in window) new IntersectionObserver((es) => (es[0].isIntersecting ? play() : pause())).observe(sketch);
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
