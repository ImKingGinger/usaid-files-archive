// Browser side of the elm-pages app: ports, notes in localStorage, analytics,
// the hash-link redirect, and the small DOM helpers the explorer relies on.

type ElmApp = { ports: Record<string, any> };

type ElmPagesInit = {
  load: (elmLoaded: Promise<unknown>) => Promise<void>;
  flags: unknown;
};

declare global {
  interface Window {
    __usaidApp?: ElmApp;
    gtag?: (...args: unknown[]) => void;
  }
}

const NOTES_KEY = "usaid-explorer-notes";

function readNotes(): unknown {
  try {
    return JSON.parse(localStorage.getItem(NOTES_KEY) || "{}");
  } catch (e) {
    return {};
  }
}

// Old explorer links put the page in the hash (#/doc/x, #/graph?…). The
// explorer lives on / now, so a hash route on any other path goes there; /
// itself sends #/doc/x and profiled people/orgs on to their own pages.
function hashToRoot(): boolean {
  if (location.pathname !== "/" && location.hash.startsWith("#/")) {
    location.replace("/" + location.hash);
    return true;
  }
  return false;
}
hashToRoot();

let webmcpLoaded = false;
function loadWebmcp() {
  // webmcp.js fetches data/… relative to the page, so it runs on / only.
  if (webmcpLoaded || location.pathname !== "/") return;
  webmcpLoaded = true;
  const s = document.createElement("script");
  s.src = "/webmcp.js";
  document.body.appendChild(s);
}

// Graph pan/zoom (pinch, drag, double-tap). Event delegation, so it is
// harmless on pages without a graph; load it once for every page.
function loadGraphZoom() {
  const s = document.createElement("script");
  s.src = "/graphzoom.js";
  document.body.appendChild(s);
}

const config: ElmPagesInit = {
  load: async function (elmLoaded) {
    const app = (await elmLoaded) as ElmApp;
    window.__usaidApp = app;
    loadGraphZoom();

    app.ports.saveNotes?.subscribe((v: unknown) => {
      localStorage.setItem(NOTES_KEY, JSON.stringify(v));
      // the explorer kept in Shared has its own copy of the notes
      app.ports.notesChanged?.send(v);
    });

    // One GA4 page_view per page; Elm decides what counts as a new page.
    app.ports.pageView?.subscribe((p: { path: string; title: string }) => {
      if (typeof window.gtag === "function")
        window.gtag("event", "page_view", {
          page_path: p.path,
          page_title: p.title,
          page_location: location.href,
        });
      loadWebmcp();
    });

    // Hash-only changes (link clicks, back/forward, webmcp setting
    // location.hash) are the same elm-pages page; tell the explorer.
    window.addEventListener("hashchange", () => {
      if (hashToRoot()) return;
      app.ports.hashChanged?.send(location.href);
    });

    loadWebmcp();
  },
  flags: function () {
    return readNotes();
  },
};

// Keep "/" and ":" (command-bar hotkeys) from being typed into the bar as it
// gains focus. Elm still receives the keydown.
document.addEventListener(
  "keydown",
  (e) => {
    const t = e.target as HTMLElement | null;
    const tag = (t && t.tagName) || "";
    const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || (t && t.isContentEditable);
    if (!typing && !e.ctrlKey && !e.metaKey && !e.altKey && (e.key === "/" || e.key === ":")) e.preventDefault();
  },
  true
);

// Phones: a table too wide for the screen becomes stacked rows (data-stack);
// each cell gets its column name as a label (data-l) for CSS to show. Elm
// never sets these attributes, so this only adds them and leaves Elm's DOM
// otherwise alone.
(function () {
  const mq = matchMedia("(max-width: 760px)");
  const run = () => {
    if (!mq.matches) {
      for (const t of document.querySelectorAll("table.t[data-stack]")) t.removeAttribute("data-stack");
      return;
    }
    for (const t of document.querySelectorAll<HTMLTableElement>("table.t")) {
      const head = t.tHead && t.tHead.rows[0];
      const hs = head ? Array.from(head.cells, (th) => (th.textContent || "").trim()) : [];
      for (const body of Array.from(t.tBodies))
        for (const tr of Array.from(body.rows)) {
          const cells = tr.cells;
          for (let i = 0; i < cells.length; i++) {
            const l = hs[i] || "";
            const c = cells[i];
            if (c.getAttribute("data-l") !== l) c.setAttribute("data-l", l);
            const blank = !(c.textContent || "").trim() && !c.querySelector("svg, .sw, .meter, img");
            if (blank !== c.hasAttribute("data-e")) blank ? c.setAttribute("data-e", "") : c.removeAttribute("data-e");
          }
        }
      const sig = location.pathname + location.hash.split("?")[0] + "|" + hs.join("|");
      if (t.getAttribute("data-sig") === sig) continue;
      const box = (t.closest(".tw") as HTMLElement | null) || t.parentElement;
      if (!box || box.clientWidth === 0) continue;
      t.removeAttribute("data-stack");
      t.setAttribute("data-sig", sig);
      if (!t.classList.contains("qterms") && t.getBoundingClientRect().width > box.clientWidth + 1)
        t.setAttribute("data-stack", "");
    }
  };
  const start = () => {
    new MutationObserver(run).observe(document.body, { childList: true, subtree: true, characterData: true });
    document.addEventListener("toggle", run, true);
    mq.addEventListener("change", () => {
      for (const t of document.querySelectorAll("table.t[data-sig]")) t.removeAttribute("data-sig");
      run();
    });
    run();
  };
  if (document.body) start();
  else document.addEventListener("DOMContentLoaded", start);
})();

export default config;
