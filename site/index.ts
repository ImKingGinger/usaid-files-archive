// Browser side of the elm-pages app: ports, notes in localStorage, analytics,
// URL-change reports for the explorer, and the small DOM helpers it relies on.

type ElmApp = { ports: Record<string, any> };

type ElmPagesInit = {
  load: (elmLoaded: Promise<unknown>) => Promise<void>;
  flags: unknown;
};

declare global {
  interface Window {
    __usaidApp?: ElmApp;
    __usaidNavigate?: (href: string) => void;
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

// Old explorer links put the page in the hash (/#/graph?org=meta). The
// explorer's pages move them to their path themselves (replaceUrl); a document,
// person or org page sends them to / first.
function hashToExplorer(): boolean {
  if (/^\/(doc|person|org)\//.test(location.pathname) && location.hash.startsWith("#/")) {
    location.replace("/" + location.hash);
    return true;
  }
  return false;
}
hashToExplorer();

// Every URL change, for the explorer (Shared.LocationChanged): elm-pages only
// starts a new page when the path changes, and the explorer keeps its filters
// in the query string. history.pushState/replaceState are wrapped so changes
// made by Elm, elm-pages or anyone else are seen; back/forward via popstate.
let app: ElmApp | null = null;
let lastHref = location.href;
let pendingHref: string | null = null;
function reportLocation() {
  if (location.href === lastHref) return;
  lastHref = location.href;
  if (app) app.ports.locationChanged?.send(lastHref);
  else pendingHref = lastHref;
}
for (const name of ["pushState", "replaceState"] as const) {
  const original = history[name].bind(history);
  history[name] = function (data: unknown, unused: string, url?: string | URL | null) {
    original(data, unused, url);
    reportLocation();
  };
}
addEventListener("popstate", reportLocation);
addEventListener("hashchange", () => {
  if (!hashToExplorer()) reportLocation();
});

// A page elm-pages has no data for (a pair of people with no shared header,
// a mistyped URL): elm-pages fetches <path>/content.dat, gets 404 and would
// stay on the old page. Load the URL instead; GitHub Pages answers with
// 404.html, which boots the explorer at that URL.
const originalFetch = window.fetch.bind(window);
window.fetch = async function (input: RequestInfo | URL, init?: RequestInit) {
  const res = await originalFetch(input, init);
  if (res.status === 404) {
    const raw = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
    const u = new URL(raw, location.href);
    const here = location.pathname.endsWith("/") ? location.pathname : location.pathname + "/";
    if (u.origin === location.origin && u.pathname === here + "content.dat") location.reload();
  }
  return res;
};

let webmcpLoaded = false;
function loadWebmcp() {
  // Every page: the tools fetch /data/… themselves; show_in_explorer
  // navigates through Elm (window.__usaidNavigate).
  if (webmcpLoaded) return;
  webmcpLoaded = true;
  const s = document.createElement("script");
  s.src = "/webmcp.js";
  document.body.appendChild(s);
}

// GA4's page_location without the explorer's own query parameters (filters
// and search terms change without a new page view); campaign tags stay.
function pageLocation(): string {
  const u = new URL(location.href);
  const keep = new URLSearchParams();
  u.searchParams.forEach((v, k) => {
    if (/^(utm_|gclid$|fbclid$|msclkid$|gbraid$|wbraid$)/.test(k)) keep.append(k, v);
  });
  const q = keep.toString();
  return u.origin + u.pathname + (q ? "?" + q : "");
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
    app = (await elmLoaded) as ElmApp;
    window.__usaidApp = app;
    loadGraphZoom();
    const elm = app;

    elm.ports.saveNotes?.subscribe((v: unknown) => {
      localStorage.setItem(NOTES_KEY, JSON.stringify(v));
      // the explorer kept in Shared has its own copy of the notes
      elm.ports.notesChanged?.send(v);
    });

    // One GA4 page_view per page; Elm decides what counts as a new page (a
    // new path, not a new query string).
    elm.ports.pageView?.subscribe((p: { path: string; title: string }) => {
      if (typeof window.gtag === "function")
        window.gtag("event", "page_view", {
          page_path: p.path || location.pathname,
          page_title: p.title,
          page_location: pageLocation(),
        });
      loadWebmcp();
    });

    // The explorer changing only the query string (typing a search).
    elm.ports.replaceState?.subscribe((href: string) => {
      history.replaceState(history.state, "", href);
    });

    // webmcp.js show_in_explorer
    window.__usaidNavigate = (href: string) => elm.ports.navigate?.send(href);

    if (pendingHref) {
      const h = pendingHref;
      pendingHref = null;
      elm.ports.locationChanged?.send(h);
    }

    loadWebmcp();
  },
  flags: function () {
    return { notes: readNotes(), href: location.href };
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
      const sig = location.pathname + "|" + hs.join("|");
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
