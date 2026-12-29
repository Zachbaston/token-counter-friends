// The value dashboard: Claude Code use over time, priced at Claude API list prices.
//
// `DashboardWindow` in App.swift shows it. It reads `/<key>/history`, which `DashboardServer`
// builds from the saved `UsageLedger`.

enum Dashboard {
    static let page = #"""
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Claude Value</title>
    <style>
      :root { --accent: #d97857; --bg: #161616; --row: #202020; --line: #2c2c2c; --dim: #8d8d8d; }
      * { box-sizing: border-box; }
      html, body { margin: 0; background: var(--bg); color: #f2f2f2;
        font: 15px/1.35 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
      main { max-width: 1080px; margin: 0 auto; padding: 22px 24px 32px; }
    {{DASH_CSS}}
    </style>
    </head>
    <body>
    <main>{{DASH_MARKUP}}</main>
    <script>
    const base = "/{{KEY}}/";
    {{DASH_SCRIPT}}
    ValueDashboard.show();
    </script>
    </body>
    </html>
    """#

    static let css = #"""
      #dash { --s1: #338ced; --s2: #e76624; --s3: #00a888; --s4: #d28e05; --s5: #e24d8b;
        --grid: #303030; --axis: #474747; --ink2: #9c9c9c; }
      #dash .head { display: flex; justify-content: space-between; align-items: baseline; gap: 12px; flex-wrap: wrap; }
      #dash h1 { font-size: 22px; margin: 0; font-weight: 700; }
      #dash .sub { color: var(--dim); font-size: 13px; }
      #dash .hero { margin: 14px 0 4px; }
      #dash [data-flip] { cursor: pointer; -webkit-user-select: none; user-select: none; -webkit-tap-highlight-color: transparent; }
      #dash [data-flip]:focus { outline: none; }
      #dash [data-flip]:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
      #dash .hero { width: fit-content; }
      @media (hover: hover) { #dash .tile[data-flip]:hover { background: #2b2b2b; } }
      #dash .hero .value { font: 600 56px/1.05 -apple-system, sans-serif; letter-spacing: -0.02em; font-variant-numeric: tabular-nums; }
      #dash .hero .label { color: var(--dim); font-size: 13px; font-weight: 600; }
      #dash .tiles { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px; margin: 16px 0; }
      #dash #d-token-tiles { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      @media (max-width: 600px) { #dash .tiles { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
      #dash .tile { background: var(--row); border-radius: 14px; padding: 12px 14px; min-width: 0; }
      #dash .tile .label { color: var(--dim); font-size: 12px; font-weight: 600; }
      #dash .tile .value { font-size: 24px; font-weight: 600; margin-top: 4px; white-space: nowrap; }
      #dash .tile .note { color: var(--dim); font-size: 12px; margin-top: 2px; white-space: pre-line; }
      #dash .tile .note:empty { display: none; }
      #dash .tile button { margin-top: 6px; }
      #dash .plan label { display: block; color: var(--dim); font-size: 12px; margin-top: 8px; }
      #dash .plan input { width: 100%; margin-top: 6px; padding: 4px 8px; border-radius: 8px; border: 1px solid #474747;
        background: #161616; color: #f2f2f2; font: 16px -apple-system, sans-serif; }
      #dash .plan input:focus { outline: none; border-color: var(--accent); }
      #dash .plan input.bad { border-color: #e5484d; }
      #dash .plan .quiet { color: var(--dim); margin-left: 8px; }
      #dash .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(320px, 1fr)); gap: 12px; }
      #dash .panel { background: var(--row); border-radius: 18px; padding: 16px; margin-bottom: 12px; min-width: 0; }
      #dash .grid .panel { margin-bottom: 0; }
      #dash .grid { margin-bottom: 12px; }
      #dash .panel-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; margin-bottom: 10px; }
      #dash h2 { font-size: 15px; margin: 0; font-weight: 600; }
      #dash .segs { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 6px; }
      #dash .group { display: flex; justify-content: space-between; align-items: baseline; margin: 20px 2px -6px; }
      #dash .seg { display: inline-flex; background: #161616; border-radius: 9px; padding: 2px; }
      #dash .seg button, #dash .link { border: 0; background: none; color: var(--dim); font: 600 12px -apple-system, sans-serif;
        padding: 5px 9px; border-radius: 7px; cursor: pointer; }
      #dash .seg[hidden] { display: none; }
      #dash .seg button.on { background: #333; color: #f2f2f2; }
      #dash .link { color: var(--accent); padding: 0; }
      #dash .chart { position: relative; }
      #dash svg { display: block; width: 100%; overflow: visible; }
      #dash svg text { fill: var(--ink2); font: 11px -apple-system, sans-serif; font-variant-numeric: tabular-nums; }
      #dash svg text.cap { fill: #f2f2f2; font-weight: 600; }
      #dash .tip { position: absolute; pointer-events: none; background: #2b2b2b; border: 1px solid rgba(255,255,255,0.1);
        border-radius: 10px; padding: 7px 10px; font-size: 12px; white-space: nowrap; display: none; z-index: 2;
        box-shadow: 0 6px 20px rgba(0,0,0,0.4); }
      #dash .tip b { display: block; font-size: 13px; }
      #dash .tip span { color: var(--dim); }
      #dash table { width: 100%; border-collapse: collapse; font-size: 13px; font-variant-numeric: tabular-nums; }
      #dash td, #dash th { padding: 5px 4px; text-align: right; border-top: 1px solid var(--line); }
      #dash th { color: var(--dim); font-weight: 600; border-top: 0; }
      #dash td:first-child, #dash th:first-child { text-align: left; }
      #dash .tablewrap { max-height: 260px; overflow: auto; }
      #dash .stack { display: flex; gap: 2px; height: 28px; }
      #dash .stack div { border-radius: 4px; min-width: 0; color: #fff; font-size: 12px; font-weight: 600;
        padding: 0 6px; display: flex; align-items: center; overflow: hidden; white-space: nowrap; }
      #dash .keys { margin-top: 12px; }
      #dash .key { display: flex; align-items: center; gap: 8px; padding: 6px 0; font-size: 13px; }
      #dash .key + .key { border-top: 1px solid var(--line); }
      #dash .key i { flex: none; width: 10px; height: 10px; border-radius: 3px; }
      #dash .key .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      #dash .key .num { font-variant-numeric: tabular-nums; }
      #dash .key .num.dim { color: var(--dim); width: 44px; text-align: right; }
      #dash .hbar { display: grid; grid-template-columns: minmax(90px, 34%) 1fr; align-items: center; gap: 10px; padding: 5px 0; font-size: 13px; }
      #dash .hbar .name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      #dash .hbar .track { display: flex; align-items: center; gap: 8px; min-width: 0; }
      #dash .hbar .fill { height: 14px; border-radius: 0 4px 4px 0; background: var(--accent); flex: none; }
      #dash .hbar .num { color: #f2f2f2; font-variant-numeric: tabular-nums; white-space: nowrap; }
      #dash .empty { color: var(--dim); padding: 18px 0; }
      #dash .foot { color: var(--dim); font-size: 12px; margin: 14px 2px 0; }
    """#

    static let markup = #"""
    <div id="dash">
      <div class="head">
        <h1>Claude Value</h1>
        <span class="sub" id="d-updated"></span>
      </div>
      <div class="hero" id="d-hero-box" data-flip role="button" tabindex="0">
        <div class="label"><span id="d-hero-label">All-time value at API prices</span> <span aria-hidden="true">⇆</span></div>
        <div class="value" id="d-hero">…</div>
      </div>
      <div class="tiles" id="d-tiles"></div>
      <section class="panel">
        <div class="panel-head">
          <h2 id="d-daily-title">Value per day</h2>
          <div class="segs">
          <div class="seg" id="d-unit">
            <button type="button" data-unit="value" class="on">Dollars</button>
            <button type="button" data-unit="tokens">Tokens</button>
          </div>
          <div class="seg" id="d-range">
            <button type="button" data-range="30" class="on">30D</button>
            <button type="button" data-range="90">90D</button>
            <button type="button" data-range="all">All</button>
            <button type="button" data-range="table">Table</button>
          </div>
          </div>
        </div>
        <div class="chart" id="d-daily"></div>
      </section>
      <div class="group"><h2>Tokens</h2><span class="sub" id="d-tokens-sub"></span></div>
      <div class="tiles" id="d-token-tiles"></div>
      <div class="grid">
        <section class="panel">
          <div class="panel-head"><h2>Where the value goes</h2><span class="sub" id="d-split-sub"></span></div>
          <div id="d-split"></div>
        </section>
        <section class="panel">
          <div class="panel-head"><h2>By model</h2></div>
          <div id="d-models"></div>
        </section>
      </div>
      <div class="grid">
        <section class="panel">
          <div class="panel-head"><h2 id="d-months-title">By month</h2></div>
          <div class="chart" id="d-months"></div>
        </section>
        <section class="panel">
          <div class="panel-head"><h2>Time of day</h2><span class="sub">all-time value by hour</span></div>
          <div class="chart" id="d-hours"></div>
        </section>
      </div>
      <p class="foot">Priced per call at Claude API list prices by model: input, output, cache writes, cache reads and web searches. A comparison, not a bill. Counts Claude Code on this Mac only.</p>
    </div>
    """#

    static let script = #"""
    const ValueDashboard = (() => {
      let data = null;
      let range = "30";
      // What the big number, the money tiles and the daily chart show: "value" or "tokens".
      let unit = "value";
      try { if (localStorage.getItem("dashUnit") === "tokens") unit = "tokens"; } catch (e) {}
      let timer = null;

      const $ = id => document.getElementById(id);
      const esc = s => String(s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
      function money(v) {
        if (v >= 999.5) return "$" + Math.round(v).toLocaleString("en-US");
        if (v >= 99.95) return "$" + v.toFixed(0);
        return "$" + v.toFixed(2);
      }
      // With cents, for the numbers that move while you watch.
      const cents = v => "$" + v.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
      const tileMoney = v => v >= 999.5 ? money(v) : cents(v);

      // Replaces an element's contents only when they changed, so a refresh every 2 seconds
      // doesn't disturb what's being read.
      function put(el, html) {
        if (el._html === html) return;
        el._html = html;
        el.innerHTML = html;
      }

      // Counts an element's number up from what it shows now to `value`.
      const still = window.matchMedia("(prefers-reduced-motion: reduce)");
      function countTo(el, value, format) {
        if (el._target === value) return;
        const from = el._shown;
        el._target = value;
        cancelAnimationFrame(el._frame);
        const set = v => { el._shown = v; el.textContent = format(v); };
        if (from === undefined || still.matches || document.hidden) { set(value); return; }
        const start = performance.now();
        const step = now => {
          const t = Math.min(1, Math.max(0, (now - start) / 900));
          set(t < 1 ? from + (value - from) * (1 - Math.pow(1 - t, 3)) : value);
          if (t < 1) el._frame = requestAnimationFrame(step);
        };
        el._frame = requestAnimationFrame(step);
      }

      function moneyTick(v) {
        if (v >= 1000) return "$" + (v / 1000).toFixed(v % 1000 ? 1 : 0) + "K";
        return "$" + (v < 10 && v % 1 ? v.toFixed(1) : v.toFixed(0));
      }
      function tokens(n) {
        if (n >= 999.95e6) return (n / 1e9).toFixed(2) + "B";
        if (n >= 999.95e3) return (n / 1e6).toFixed(1) + "M";
        if (n >= 1000) return (n / 1e3).toFixed(1) + "K";
        return String(Math.round(n));
      }
      function tokenTick(n) {
        for (const [size, letter] of [[1e9, "B"], [1e6, "M"], [1e3, "K"]]) {
          if (n >= size) return Number((n / size).toFixed(2)) + letter;
        }
        return String(n);
      }
      const totalTokens = t => t.input + t.output + t.cacheWrite + t.cacheRead;
      const costTotal = c => c.input + c.output + c.cacheWrite + c.cacheRead + c.webSearch;
      function parseDay(key) { const [y, m, d] = key.split("-").map(Number); return new Date(y, m - 1, d); }
      function dayKey(date) {
        return date.getFullYear() + "-" + String(date.getMonth() + 1).padStart(2, "0") + "-" + String(date.getDate()).padStart(2, "0");
      }
      const shortDate = key => parseDay(key).toLocaleDateString([], { month: "short", day: "numeric" });
      const longDate = key => parseDay(key).toLocaleDateString([], { weekday: "short", month: "short", day: "numeric", year: "numeric" });
      // The month a day belongs to, named by the month it starts in ("2026-12"). With a renewal
      // day set, months run from one renewal to the next, so "2026-12" can end in January.
      // A plan that renews on the 31st renews on the last day of a shorter month.
      function monthStart(key) {
        const [y, m] = key.split("-").map(Number);
        return new Date(y, m - 1, Math.min(data.renewalDay || 1, new Date(y, m, 0).getDate()));
      }
      function monthOf(day) {
        const key = day.slice(0, 7);
        if (parseDay(day) >= monthStart(key)) return key;
        const [y, m] = key.split("-").map(Number);
        return dayKey(new Date(y, m - 2, 1)).slice(0, 7);
      }
      const nextMonth = key => { const [y, m] = key.split("-").map(Number); return dayKey(new Date(y, m, 1)).slice(0, 7); };
      function niceMax(max, steps) {
        if (max <= 0) return { top: 1, step: 1 / steps };
        const raw = max / steps, mag = Math.pow(10, Math.floor(Math.log10(raw)));
        const step = [1, 2, 2.5, 5, 10].map(m => m * mag).find(s => s >= raw);
        return { top: step * steps, step };
      }

      // A column chart: one series, 4px rounded tops, hover and tap tooltips. A point with `mark`
      // gets a dashed line where it starts, with that text on top when there's room.
      function columns(el, points, { height = 200, labelEvery = 1, capLabels = false, tick = moneyTick, tip }) {
        const width = Math.max(240, el.clientWidth);
        const left = 44, bottom = 22, top = capLabels || points.some(p => p.mark) ? 18 : 8;
        const plotW = width - left, plotH = height - top - bottom;
        const { top: yMax, step } = niceMax(Math.max(0, ...points.map(p => p.value)), 4);
        const band = plotW / Math.max(1, points.length);
        const barW = Math.max(1, Math.min(24, band - 2));
        const y = v => top + plotH - (v / yMax) * plotH;
        let svg = `<svg viewBox="0 0 ${width} ${height}" height="${height}" role="img">`;
        for (let v = 0; v <= yMax + step / 2; v += step) {
          svg += `<line x1="${left}" x2="${width}" y1="${y(v)}" y2="${y(v)}" stroke="${v ? "var(--grid)" : "var(--axis)"}" stroke-width="1"/>`;
          svg += `<text x="${left - 8}" y="${y(v) + 4}" text-anchor="end">${tick(v)}</text>`;
        }
        let markEnd = -Infinity;
        points.forEach((p, i) => {
          if (p.mark) {
            const mx = left + i * band, flip = mx > width - 60;
            svg += `<line x1="${mx}" x2="${mx}" y1="${top - 12}" y2="${top + plotH}" stroke="var(--ink2)" stroke-width="1" stroke-dasharray="3 3"/>`;
            if (mx - (flip ? 60 : 0) > markEnd) {
              svg += `<text x="${mx + (flip ? -5 : 5)}" y="${top - 5}" text-anchor="${flip ? "end" : "start"}">${esc(p.mark)}</text>`;
              markEnd = mx + (flip ? 0 : 60);
            }
          }
          const x = left + i * band + (band - barW) / 2;
          const h = (p.value / yMax) * plotH;
          if (h > 0) {
            const r = Math.min(4, barW / 2, h);
            const b = top + plotH;
            svg += `<path fill="var(--accent)" d="M${x},${b} V${b - h + r} Q${x},${b - h} ${x + r},${b - h} H${x + barW - r} Q${x + barW},${b - h} ${x + barW},${b - h + r} V${b} Z"/>`;
            if (capLabels) svg += `<text class="cap" x="${x + barW / 2}" y="${b - h - 5}" text-anchor="middle">${money(p.value)}</text>`;
          }
          if (p.label && i % labelEvery === 0) {
            svg += `<text x="${left + i * band + band / 2}" y="${height - 5}" text-anchor="middle">${esc(p.label)}</text>`;
          }
          svg += `<rect data-i="${i}" x="${left + i * band}" y="${top}" width="${band}" height="${plotH}" fill="transparent"/>`;
        });
        svg += "</svg>";
        put(el, svg + '<div class="tip"></div>');
        const tipEl = el.querySelector(".tip");
        const hideTip = () => { el._tip = null; tipEl.style.display = "none"; };
        const showTip = i => {
          el._tip = i;
          tipEl.innerHTML = tip(points[i]);
          tipEl.style.display = "block";
          const box = el.getBoundingClientRect();
          const scale = box.width / width;
          const cx = (left + i * band + band / 2) * scale;
          const tw = tipEl.offsetWidth;
          tipEl.style.left = Math.max(0, Math.min(box.width - tw, cx - tw / 2)) + "px";
          tipEl.style.top = Math.max(0, y(points[i].value) * scale - tipEl.offsetHeight - 8) + "px";
        };
        const point = event => {
          const target = event.target.closest("rect[data-i]");
          if (target) showTip(Number(target.dataset.i)); else hideTip();
        };
        el.onmousemove = point;
        el.onclick = point;
        el.onmouseleave = hideTip;
        // A refresh redraws the chart, so put back the tip that was open.
        if (el._tip != null && points[el._tip]) showTip(el._tip); else hideTip();
      }

      function renderDaily() {
        const el = $("d-daily");
        const inTokens = unit === "tokens";
        $("d-daily-title").textContent = range === "table" ? "Every day" : inTokens ? "Tokens per day" : "Value per day";
        // The table has both columns, so there's nothing to switch.
        $("d-unit").hidden = range === "table";
        const days = data.days;
        if (!days.length) { put(el, '<div class="empty">No usage yet.</div>'); return; }
        const byKey = Object.fromEntries(days.map(d => [d.day, d]));
        if (range === "table") {
          const rows = days.slice().reverse().map(d =>
            `<tr><td>${longDate(d.day)}</td><td>${tokens(totalTokens(d.tokens))}</td><td>${d.calls.toLocaleString()}</td><td>${money(costTotal(d.cost))}</td></tr>`).join("");
          const scrolled = el.querySelector(".tablewrap")?.scrollTop || 0;
          put(el, `<div class="tablewrap"><table><thead><tr><th>Day</th><th>Tokens</th><th>Calls</th><th>Value</th></tr></thead><tbody>${rows}</tbody></table></div>`);
          el.querySelector(".tablewrap").scrollTop = scrolled;
          el.onmousemove = el.onclick = el.onmouseleave = null;
          return;
        }
        const end = parseDay(data.today);
        const start = range === "all" ? parseDay(days[0].day) : new Date(end.getFullYear(), end.getMonth(), end.getDate() - Number(range) + 1);
        const points = [];
        for (let d = new Date(start); d <= end; d.setDate(d.getDate() + 1)) {
          const key = dayKey(d), day = byKey[key];
          points.push({ key, day, value: !day ? 0 : inTokens ? totalTokens(day.tokens) : costTotal(day.cost), label: shortDate(key),
            mark: data.renewalDay && dayKey(monthStart(monthOf(key))) === key ? "Renewed" : "" });
        }
        const labelSlots = Math.max(2, Math.floor(el.clientWidth / 70));
        columns(el, points, {
          height: 220, labelEvery: Math.max(1, Math.ceil(points.length / labelSlots)), tick: inTokens ? tokenTick : moneyTick,
          tip: p => `<b>${inTokens ? tokens(p.value) : money(p.value)}</b><span>${longDate(p.key)}</span>` +
            (p.day ? `<br><span>${inTokens ? money(costTotal(p.day.cost)) : tokens(totalTokens(p.day.tokens)) + " tokens"} · ${p.day.calls.toLocaleString()} calls</span>` : "") +
            (p.mark ? "<br><span>Plan renewed</span>" : ""),
        });
      }

      function renderMonths() {
        const months = {};
        for (const d of data.days) {
          const m = monthOf(d.day);
          months[m] = months[m] || { value: 0, tokens: 0, days: 0 };
          months[m].value += costTotal(d.cost);
          months[m].tokens += totalTokens(d.tokens);
          months[m].days += 1;
        }
        // Every month from the first with use to this one, so a quiet month shows as a gap.
        const keys = [];
        const first = Object.keys(months).sort()[0];
        if (first) {
          const last = monthOf(data.today);
          for (let k = first; ; k = nextMonth(k)) {
            keys.push(k);
            months[k] = months[k] || { value: 0, tokens: 0, days: 0 };
            if (k >= last) break;
          }
        }
        keys.splice(0, Math.max(0, keys.length - 12));
        const el = $("d-months");
        $("d-months-title").textContent = data.renewalDay ? "By plan month" : "By month";
        if (!keys.length) { put(el, '<div class="empty">No usage yet.</div>'); return; }
        const name = k => monthStart(k).toLocaleDateString([], data.renewalDay ? { month: "short", day: "numeric" } : { month: "short" });
        const fullName = k => {
          if (!data.renewalDay) return monthStart(k).toLocaleDateString([], { month: "long", year: "numeric" });
          const end = monthStart(nextMonth(k));
          end.setDate(end.getDate() - 1);
          return `${shortDate(dayKey(monthStart(k)))} to ${shortDate(dayKey(end))}`;
        };
        columns(el, keys.map(k => ({ key: k, value: months[k].value, label: name(k), m: months[k] })), {
          height: 200, capLabels: true,
          tip: p => `<b>${money(p.value)}</b><span>${fullName(p.key)}</span><br><span>${tokens(p.m.tokens)} tokens · ${p.m.days} active days</span>`,
        });
      }

      function renderHours() {
        const hours = new Array(24).fill(0);
        for (const d of data.days) d.hours.forEach((v, h) => { hours[h] += v; });
        const label = h => h === 0 ? "12a" : h < 12 ? h + "a" : h === 12 ? "12p" : (h - 12) + "p";
        const el = $("d-hours");
        columns(el, hours.map((v, h) => ({ value: v, label: label(h), h })), {
          height: 200, labelEvery: el.clientWidth < 420 ? 6 : 3,
          tip: p => `<b>${money(p.value)}</b><span>${label(p.h)} to ${label((p.h + 1) % 24)}</span>`,
        });
      }

      function renderSplit(all) {
        const parts = [
          ["Cache reads", all.cacheRead, "var(--s1)"],
          ["Cache writes", all.cacheWrite, "var(--s2)"],
          ["Output", all.output, "var(--s3)"],
          ["Input", all.input, "var(--s4)"],
          ["Web searches", all.webSearch, "var(--s5)"],
        ].filter(p => p[1] > 0.005);
        const total = parts.reduce((s, p) => s + p[1], 0);
        if (!total) { put($("d-split"), '<div class="empty">No usage yet.</div>'); return; }
        const pct = v => Math.round(v / total * 100) + "%";
        // A label goes inside its block only when the block is wide enough for it.
        const stack = parts.map(([name, v, color]) =>
          `<div style="flex:${v} 1 0; background:${color}" title="${name}: ${money(v)} (${pct(v)})">${v / total >= 0.12 ? pct(v) : ""}</div>`).join("");
        const keys = parts.map(([name, v, color]) =>
          `<div class="key"><i style="background:${color}"></i><span class="name">${name}</span><span class="num">${money(v)}</span><span class="num dim">${pct(v)}</span></div>`).join("");
        put($("d-split"), `<div class="stack" role="img" aria-label="${parts.map(p => p[0] + " " + pct(p[1])).join(", ")}">${stack}</div><div class="keys">${keys}</div>`);
        $("d-split-sub").textContent = "all time";
      }

      function renderModels() {
        const models = {};
        for (const d of data.days) for (const [name, m] of Object.entries(d.models)) {
          models[name] = models[name] || { cost: 0, tokens: 0, calls: 0 };
          models[name].cost += m.cost; models[name].tokens += m.tokens; models[name].calls += m.calls;
        }
        const rows = Object.entries(models).filter(([, m]) => m.tokens > 0).sort((a, b) => b[1].cost - a[1].cost).slice(0, 8);
        const max = Math.max(...rows.map(([, m]) => m.cost), 0.0001);
        const pretty = id => id.replace(/^claude-/, "").replace(/-(\d+)-(\d+)$/, " $1.$2").replace(/-(\d+)$/, " $1")
          .replace(/^\w/, c => c.toUpperCase());
        put($("d-models"), rows.length ? rows.map(([name, m]) =>
          `<div class="hbar" title="${esc(name)}: ${tokens(m.tokens)} tokens, ${m.calls.toLocaleString()} calls"><span class="name">${esc(pretty(name))}</span>` +
          `<span class="track"><span class="fill" style="width:calc(${(m.cost / max * 100).toFixed(1)}% - 60px)"></span><span class="num">${m.cost > 0 ? money(m.cost) : "unpriced"}</span></span></div>`).join("")
          : '<div class="empty">No usage yet.</div>');
      }

      // `value` is a number to count up to, or text to show as is.
      function tile(label, value, note, { extra = "", format = tileMoney, flip = false } = {}) {
        return { label, value, note, extra, format, flip };
      }

      // The tiles' frames are built once and then only their text changes, so a number can
      // count up and the plan button doesn't vanish mid-click.
      function renderTiles(id, tiles) {
        const box = $(id);
        put(box, tiles.map(t => `<div class="tile"${t.flip ? ' data-flip role="button" tabindex="0"' : ""}><div class="label"></div><div class="value"></div><div class="note"></div>${t.extra}</div>`).join(""));
        tiles.forEach((t, i) => {
          box.children[i].querySelector(".label").textContent = t.label;
          const value = box.children[i].querySelector(".value");
          if (typeof t.value === "number") countTo(value, t.value, t.format); else value.textContent = t.value;
          box.children[i].querySelector(".note").textContent = t.note;
        });
      }

      function render() {
        const days = data.days;
        const all = { input: 0, output: 0, cacheWrite: 0, cacheRead: 0, webSearch: 0, withoutCache: 0 };
        let allTokens = 0;
        for (const d of days) { for (const k in all) all[k] += d.cost[k]; allTokens += totalTokens(d.tokens); }
        const allValue = costTotal(all);
        const inTokens = unit === "tokens";
        countTo($("d-hero"), inTokens ? allTokens : allValue, inTokens ? tokens : cents);
        $("d-hero-label").textContent = inTokens ? "All-time tokens" : "All-time value at API prices";
        for (const b of $("d-unit").querySelectorAll("button")) b.classList.toggle("on", b.dataset.unit === unit);

        const today = days.find(d => d.day === data.today);
        const month = monthOf(data.today);
        const monthDays = days.filter(d => monthOf(d.day) === month);
        const monthValue = monthDays.reduce((s, d) => s + costTotal(d.cost), 0);
        const amount = d => inTokens ? totalTokens(d.tokens) : costTotal(d.cost);
        const best = days.reduce((b, d) => (!b || amount(d) > amount(b) ? d : b), null);
        // The streak of days in a row with use, ending today or yesterday.
        let streak = 0;
        const have = new Set(days.map(d => d.day));
        const cursor = parseDay(data.today);
        if (!have.has(data.today)) cursor.setDate(cursor.getDate() - 1);
        while (have.has(dayKey(cursor))) { streak++; cursor.setDate(cursor.getDate() - 1); }
        // The longest streak ever, for the streak tile's note.
        let longest = 0, run = 0, previous = null;
        for (const d of days) {
          const before = parseDay(d.day);
          before.setDate(before.getDate() - 1);
          run = previous === dayKey(before) ? run + 1 : 1;
          longest = Math.max(longest, run);
          previous = d.day;
        }
        const dayCount = n => `${Math.round(n)} ${Math.round(n) === 1 ? "day" : "days"}`;
        const saved = all.withoutCache - allValue;
        const plan = data.planMonthly;
        const planButton = `<button type="button" class="link" id="d-plan">${!plan ? "Set plan price" : data.renewalDay ? "Change" : "Add renewal day"}</button>`;
        // Each tile says when it starts counting: right after a reset, a week is shorter than a day.
        // Each account's week resets at its own time, so show the minutes when it isn't on the hour.
        const began = data.live.weekStart && new Date(Math.round(data.live.weekStart / 60000) * 60000);
        const weekSince = !began ? "" : !data.live.weekKnown
          ? "since " + began.toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" })
          : "since " + began.toLocaleString([], { weekday: "short", hour: "numeric", minute: began.getMinutes() ? "2-digit" : undefined });

        const flips = (format = tileMoney) => ({ flip: true, format: inTokens ? tokens : format });
        renderTiles("d-tiles", [
          tile("Today", today ? amount(today) : 0, "since midnight", flips()),
          tile(data.live.weekKnown ? "This Claude week" : "This week", inTokens ? data.live.weekTokens : data.live.week, weekSince, flips()),
          tile(data.renewalDay ? "This plan month" : "This month", inTokens ? monthDays.reduce((s, d) => s + amount(d), 0) : monthValue,
            `since ${shortDate(dayKey(monthStart(month)))}`, flips()),
          plan
            ? tile("Vs your plan", (monthValue / plan).toFixed(1) + "×", `${money(plan)}/mo plan\n${data.renewalDay ? "renews " + shortDate(dayKey(monthStart(nextMonth(month)))) : "this month"}`, { extra: planButton })
            : tile("Vs your plan", "–", "", { extra: planButton }),
          tile("Average active day", days.length ? (inTokens ? allTokens : allValue) / days.length : 0, `${days.length} active days`, flips(money)),
          tile("Most in a day", best ? amount(best) : 0, best ? longDate(best.day) : "", flips(money)),
          tile("Streak", streak, streak && streak === longest ? "your longest yet" : `longest ${dayCount(longest)}`, { format: dayCount }),
          inTokens
            ? tile("From cache", days.reduce((s, d) => s + d.tokens.cacheRead, 0), "tokens Claude re-read", flips())
            : tile("Cache saved", Math.max(0, saved), `${money(all.withoutCache)} without it`, flips(money)),
        ]);
        $("d-plan").onclick = editPlan;

        const sum = { input: 0, output: 0, cacheWrite: 0, cacheRead: 0 };
        for (const d of days) for (const k in sum) sum[k] += d.tokens[k];
        const read = sum.input + sum.cacheWrite + sum.cacheRead;
        $("d-tokens-sub").textContent = `${tokens(allTokens)} all time`;
        renderTiles("d-token-tiles", [
          tile("Written by Claude", sum.output, `${tokens(days.length ? sum.output / days.length : 0)} per active day`, { format: tokens }),
          tile("Read from cache", read ? sum.cacheRead / read * 100 : 0, `of ${tokens(read)} Claude read`, { format: v => v.toFixed(1) + "%" }),
        ]);

        const updated = new Date(data.updated);
        $("d-updated").textContent = "Updated " + updated.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
        renderDaily();
        renderMonths();
        renderHours();
        renderSplit(all);
        renderModels();
      }

      // Edits the price and renewal day in the tile itself. The Mac's window shows no `prompt()` boxes.
      function editPlan() {
        const button = $("d-plan"), tileEl = button.parentElement;
        const form = document.createElement("form");
        form.className = "plan";
        form.innerHTML = `<label>Price a month<input name="price" type="text" inputmode="decimal" placeholder="$"></label>` +
          `<label>Renews on day<input name="day" type="text" inputmode="numeric" placeholder="1 to 31"></label>` +
          `<button type="submit" class="link">Save</button> <button type="button" class="link quiet">Cancel</button>`;
        const input = form.elements.price, dayInput = form.elements.day;
        const close = () => { form.remove(); button.hidden = false; };
        input.value = data.planMonthly || "";
        dayInput.value = data.renewalDay || "";
        form.querySelector(".quiet").onclick = close;
        form.onkeydown = event => { if (event.key === "Escape") close(); };
        form.onsubmit = async event => {
          event.preventDefault();
          input.classList.remove("bad");
          dayInput.classList.remove("bad");
          // Empty or 0 clears the price. An empty day goes back to calendar months.
          const text = input.value.replace(/[$,\s]/g, "");
          if (!/^(\d+\.?\d*|\.\d+)?$/.test(text)) { input.classList.add("bad"); input.select(); return; }
          const amount = Number(text);
          const dayText = dayInput.value.trim(), day = Number(dayText);
          if (dayText && !(/^\d+$/.test(dayText) && day >= 1 && day <= 31)) { dayInput.classList.add("bad"); dayInput.select(); return; }
          try {
            const response = await fetch(`${base}plan/${amount}/${day}`, { method: "POST" });
            if (!response.ok) throw new Error(response.status);
          } catch (e) { input.classList.add("bad"); return; }
          close();
          data.planMonthly = amount || null;
          data.renewalDay = day || null;
          render();
        };
        button.hidden = true;
        tileEl.append(form);
        const start = data.planMonthly && !data.renewalDay ? dayInput : input;
        start.focus();
        start.select();
      }

      let loading = false;
      async function load() {
        if (loading) return;
        loading = true;
        try {
          const response = await fetch(base + "history", { cache: "no-store" });
          if (!response.ok) throw new Error(response.status);
          data = await response.json();
          render();
        } catch (e) {
          if (!data) $("d-hero").textContent = "Can't reach the Mac";
        } finally {
          loading = false;
        }
      }

      $("d-range").addEventListener("click", event => {
        const button = event.target.closest("button[data-range]");
        if (!button) return;
        range = button.dataset.range;
        for (const b of $("d-range").querySelectorAll("button")) b.classList.toggle("on", b === button);
        $("d-daily")._tip = null;
        if (data) renderDaily();
      });
      function setUnit(next) {
        if (next === unit) return;
        unit = next;
        try { localStorage.setItem("dashUnit", unit); } catch (e) {}
        // Swap straight over: counting from dollars up to tokens would show nonsense on the way.
        for (const el of document.querySelectorAll("#d-hero, #d-tiles .value")) el._target = el._shown = undefined;
        $("d-daily")._tip = null;
        if (data) render();
      }
      $("d-unit").addEventListener("click", event => {
        const button = event.target.closest("button[data-unit]");
        if (!button) return;
        setUnit(button.dataset.unit);
      });
      const flipped = event => event.target.closest("[data-flip]");
      $("dash").addEventListener("click", event => {
        if (flipped(event)) setUnit(unit === "tokens" ? "value" : "tokens");
      });
      $("dash").addEventListener("keydown", event => {
        if ((event.key !== "Enter" && event.key !== " ") || !flipped(event)) return;
        event.preventDefault();
        setUnit(unit === "tokens" ? "value" : "tokens");
      });
      let resizeTimer = null;
      window.addEventListener("resize", () => {
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(() => { if (data && $("dash").offsetParent) render(); }, 150);
      });

      return {
        // Loads now and every 2 seconds while shown, the same pace as the widget's scan.
        // `DashboardServer.dashboardOpen` counts on this being well under 10 seconds.
        show() {
          load();
          clearInterval(timer);
          timer = setInterval(() => { if (!document.hidden) load(); }, 2000);
        },
        hide() { clearInterval(timer); timer = null; },
      };
    })();
    """#
}
