// Pan / zoom for the network graph (#/graph), mouse and touch.
//
// Elm renders <svg id="gcanvas" data-key="…"><rect class="gbg"/><g class="gvp">…</g></svg>
// and never sets a transform on g.gvp, so this script owns that attribute and
// Elm re-renders leave it alone. A new data-key (another filter) resets the view.
//
//   touch: one finger drags, two fingers pinch, double-tap zooms in
//   mouse: drag pans, ctrl/cmd + wheel (and trackpad pinch) zooms, double-click zooms in
//   buttons: [data-zoom=in|out|fit]
//
// A gesture that moved more than a few pixels swallows the click that follows,
// so panning never selects or opens a node.
(() => {
  "use strict";

  const MIN = 1,
    MAX = 8,
    DRAG_PX = 6;
  const views = new Map(); // data-key -> {x, y, k}; restored when you switch back
  let svg = null,
    key = "",
    v = { x: 0, y: 0, k: 1 };
  const ptrs = new Map(); // pointerId -> {x, y} in client px
  let start = null; // gesture start state
  let moved = false,
    suppressClick = false,
    lastTap = { t: 0, x: 0, y: 0 };

  const canvas = () => document.getElementById("gcanvas");
  const layer = () => svg && svg.querySelector("g.gvp");

  // client px -> svg user units (viewBox space)
  function toSvg(cx, cy) {
    const m = svg.getScreenCTM();
    if (!m) return { x: 0, y: 0 };
    const p = new DOMPoint(cx, cy).matrixTransform(m.inverse());
    return { x: p.x, y: p.y };
  }
  const box = () => svg.viewBox.baseVal;

  function clamp() {
    const b = box();
    v.k = Math.min(MAX, Math.max(MIN, v.k));
    // keep at least a third of the canvas covered by the graph
    const minX = b.width * (1 / 3) - b.width * v.k,
      maxX = b.width * (2 / 3),
      minY = b.height * (1 / 3) - b.height * v.k,
      maxY = b.height * (2 / 3);
    v.x = Math.min(maxX, Math.max(minX, v.x));
    v.y = Math.min(maxY, Math.max(minY, v.y));
    if (v.k === 1 && !start) v.x = v.y = 0;
  }

  function apply() {
    const g = layer();
    if (!g) return;
    clamp();
    g.setAttribute("transform", `translate(${v.x.toFixed(2)} ${v.y.toFixed(2)}) scale(${v.k.toFixed(4)})`);
    svg.classList.toggle("zoomed", v.k > 1.001);
    svg.classList.toggle("zk2", v.k >= 2.4); // show every name once there is room
    // keep strokes and labels from growing without bound as you zoom
    svg.style.setProperty("--gk", v.k.toFixed(3));
    views.set(key, { ...v });
  }

  // zoom by factor f keeping svg point p fixed on screen
  function zoomAt(p, f) {
    const k2 = Math.min(MAX, Math.max(MIN, v.k * f));
    const r = k2 / v.k;
    v.x = p.x - (p.x - v.x) * r;
    v.y = p.y - (p.y - v.y) * r;
    v.k = k2;
    apply();
  }

  function center() {
    const b = box();
    return { x: b.x + b.width / 2, y: b.y + b.height / 2 };
  }

  function animateTo(target, ms = 180) {
    const from = { ...v },
      t0 = performance.now();
    const step = (t) => {
      const a = Math.min(1, (t - t0) / ms),
        e = 1 - Math.pow(1 - a, 3);
      v = { x: from.x + (target.x - from.x) * e, y: from.y + (target.y - from.y) * e, k: from.k + (target.k - from.k) * e };
      apply();
      if (a < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }
  function zoomAnimated(p, f) {
    const k2 = Math.min(MAX, Math.max(MIN, v.k * f)),
      r = k2 / v.k;
    animateTo({ x: p.x - (p.x - v.x) * r, y: p.y - (p.y - v.y) * r, k: k2 });
  }

  // (Re)attach when Elm swaps the canvas or the layout key changes.
  function sync() {
    const c = canvas();
    if (c !== svg) {
      svg = c;
      ptrs.clear();
      start = null;
    }
    if (!svg) return;
    const k = svg.getAttribute("data-key") || "";
    if (k !== key) {
      key = k;
      v = views.get(k) ? { ...views.get(k) } : { x: 0, y: 0, k: 1 };
    }
    const g = layer();
    if (g && !g.hasAttribute("transform")) apply();
  }
  new MutationObserver(sync).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ["data-key"] });

  // ---- pointer gestures --------------------------------------------------
  function gestureState() {
    const ps = [...ptrs.values()];
    if (ps.length === 1) return { n: 1, p: ps[0], v: { ...v } };
    const [a, b] = ps;
    return {
      n: 2,
      mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 },
      dist: Math.hypot(a.x - b.x, a.y - b.y) || 1,
      v: { ...v },
    };
  }

  document.addEventListener(
    "pointerdown",
    (e) => {
      if (!svg || !svg.contains(e.target)) return;
      if (e.pointerType === "mouse" && e.button !== 0) return;
      ptrs.set(e.pointerId, { x: e.clientX, y: e.clientY });
      if (ptrs.size > 2) return;
      try {
        svg.setPointerCapture(e.pointerId);
      } catch {}
      if (ptrs.size === 1) moved = suppressClick = false; // a stale flag must not eat this tap
      start = gestureState();
    },
    true
  );

  document.addEventListener(
    "pointermove",
    (e) => {
      if (!svg || !ptrs.has(e.pointerId) || !start) return;
      ptrs.set(e.pointerId, { x: e.clientX, y: e.clientY });
      if (ptrs.size === 1 && start.n === 1) {
        const dx = e.clientX - start.p.x,
          dy = e.clientY - start.p.y;
        if (!moved && Math.hypot(dx, dy) < DRAG_PX) return;
        moved = true;
        // unzoomed there is nothing to pan to (and on touch the page scrolls instead)
        if (start.v.k <= 1.001) return;
        const a = toSvg(start.p.x, start.p.y),
          b = toSvg(e.clientX, e.clientY);
        // toSvg uses the root CTM (viewBox only), unaffected by our own transform
        v.x = start.v.x + (b.x - a.x);
        v.y = start.v.y + (b.y - a.y);
        apply();
      } else if (ptrs.size === 2) {
        if (start.n !== 2) start = gestureState();
        moved = true;
        const now = gestureState();
        const f = now.dist / start.dist;
        const k2 = Math.min(MAX, Math.max(MIN, start.v.k * f));
        const m0 = toSvg(start.mid.x, start.mid.y),
          m1 = toSvg(now.mid.x, now.mid.y);
        // content point under the starting midpoint stays under the current midpoint
        const cx = (m0.x - start.v.x) / start.v.k,
          cy = (m0.y - start.v.y) / start.v.k;
        v = { x: m1.x - cx * k2, y: m1.y - cy * k2, k: k2 };
        apply();
      }
      e.preventDefault();
    },
    { capture: true, passive: false }
  );

  function end(e) {
    if (!ptrs.has(e.pointerId)) return;
    ptrs.delete(e.pointerId);
    if (moved) {
      // only the click that the browser fires right after this gesture
      suppressClick = true;
      setTimeout(() => (suppressClick = false), 400);
    }
    if (ptrs.size === 1) start = gestureState(); // pinch -> continue as a drag
    else if (ptrs.size === 0) {
      start = null;
      if (v.k <= 1.001) animateTo({ x: 0, y: 0, k: 1 }, 140);
      // double-tap / double-click zooms in around the tap
      if (!moved && e.type === "pointerup") {
        const t = performance.now();
        if (t - lastTap.t < 300 && Math.hypot(e.clientX - lastTap.x, e.clientY - lastTap.y) < 30) {
          zoomAnimated(toSvg(e.clientX, e.clientY), 2);
          lastTap.t = 0;
        } else lastTap = { t, x: e.clientX, y: e.clientY };
      }
    }
  }
  document.addEventListener("pointerup", end, true);
  document.addEventListener("pointercancel", end, true);

  // swallow the click after a drag/pinch so it doesn't select, deselect or open
  document.addEventListener(
    "click",
    (e) => {
      if (suppressClick && svg && svg.contains(e.target)) {
        e.stopPropagation();
        e.preventDefault();
      }
      suppressClick = false;
    },
    true
  );

  // ctrl/cmd + wheel, and trackpad pinch (which arrives as ctrl+wheel), zoom
  document.addEventListener(
    "wheel",
    (e) => {
      if (!svg || !svg.contains(e.target) || !(e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      zoomAt(toSvg(e.clientX, e.clientY), Math.exp(-e.deltaY * (e.deltaMode === 1 ? 0.05 : 0.0025)));
    },
    { capture: true, passive: false }
  );

  // Safari's own pinch events would zoom the whole page
  for (const t of ["gesturestart", "gesturechange"])
    document.addEventListener(t, (e) => svg && svg.contains(e.target) && e.preventDefault(), { capture: true, passive: false });

  // buttons
  document.addEventListener("click", (e) => {
    const b = e.target.closest && e.target.closest("[data-zoom]");
    if (!b) return;
    sync();
    if (!svg) return;
    const z = b.getAttribute("data-zoom");
    if (z === "in") zoomAnimated(center(), 1.6);
    else if (z === "out") zoomAnimated(center(), 1 / 1.6);
    else animateTo({ x: 0, y: 0, k: 1 });
  });

  // test hook
  window.__graphView = () => ({ key, ...v });
})();
