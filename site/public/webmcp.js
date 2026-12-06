// WebMCP tools for the USAID Files explorer.
//
// Registers read-only research tools (plus one note-taking tool) with the
// browser's model context so an agent pointed at this page can query the
// archive directly. Spec: https://webmachinelearning.github.io/webmcp/
//
//   document.modelContext.registerTool(...)   current draft
//   navigator.modelContext.registerTool(...)  older builds / polyfills
//   navigator.modelContext.provideContext()   oldest drafts
//
// The same tools are always available as window.usaidExplorer.call(name, args)
// for testing from the console or from browser-automation agents.
(() => {
  "use strict";

  const NOTES_KEY = "usaid-explorer-notes";
  const enc = encodeURIComponent;
  const link = (path) => location.origin + path;

  // Explorer URLs (the same as site/src/Types.elm builds). People and orgs
  // with a researched profile have a page under /person/<slug>/ and
  // /org/<slug>/ (data/slugs.json); pairs list their two ids sorted (org pairs by slug).
  const seg = (id) => enc(id).replace(/%3A/g, ":");
  const sorted2 = (a, b) => (a < b ? [a, b] : [b, a]);
  const paths = {
    doc: (id) => `/doc/${seg(id)}/`,
    person: (id) => (D.slugs.people[id] ? `/person/${D.slugs.people[id]}/` : `/people/${seg(id)}/`),
    org: (id) => (D.slugs.orgs[id] ? `/org/${D.slugs.orgs[id]}/` : `/orgs/${seg(id)}/`),
    between: (a, b) => sorted2(a, b).reduce((acc, id) => acc + seg(id) + "/", "/between/"),
    network: (a, b) => sorted2(D.slugs.orgs[a] || a, D.slugs.orgs[b] || b).reduce((acc, s) => acc + seg(s) + "/", "/network/"),
    search: (q) => `/docs/?q=${enc(q || "")}&sort=date-asc`,
  };

  // ---------- data ----------
  let loading = null;
  const D = {};

  function load() {
    if (!loading) {
      loading = Promise.all(
        ["docs", "entities", "contexts", "texts"]
          .map((n) =>
            fetch(`/data/${n}.json`).then((r) => {
              if (!r.ok) throw new Error(`data/${n}.json: HTTP ${r.status}`);
              return r.json();
            })
          )
          .concat([
            fetch("/data/slugs.json")
              .then((r) => (r.ok ? r.json() : null))
              .catch(() => null),
          ])
      ).then(([docs, ents, contexts, texts, slugs]) => {
        D.slugs = { people: (slugs && slugs.people) || {}, orgs: (slugs && slugs.orgs) || {} };
        D.docs = docs;
        D.doc = new Map(docs.map((d) => [d.id, d]));
        D.people = ents.people;
        D.person = new Map(ents.people.map((p) => [p.id, p]));
        D.orgs = ents.orgs;
        D.org = new Map(ents.orgs.map((o) => [o.id, o]));
        D.edges = ents.edges;
        D.contexts = contexts;
        D.texts = texts;
        D.lower = new Map(Object.entries(texts).map(([k, v]) => [k, v.toLowerCase()]));
        D.neighbors = new Map();
        for (const e of ents.edges) {
          for (const [x, y] of [[e.a, e.b], [e.b, e.a]]) {
            if (!D.neighbors.has(x)) D.neighbors.set(x, []);
            D.neighbors.get(x).push({ id: y, docs: e.docs });
          }
        }
        return D;
      });
    }
    return loading;
  }

  // Optional enrichment files: may be missing or still growing. Re-fetched at most every 30 s.
  const X = { at: 0, orgs: null, people: null, findings: null, analysis: null };
  async function extra() {
    if (Date.now() - X.at < 30000) return X;
    const get = (u) => fetch(u, { cache: "no-cache" }).then((r) => (r.ok ? r.json() : null)).catch(() => null);
    const [orgs, people, findings, analysis] = await Promise.all([
      get("/data/enriched/orgs.json"),
      get("/data/enriched/people.json"),
      get("/data/enriched/findings.json"),
      get("/data/analysis.json"),
    ]);
    Object.assign(X, { at: Date.now(), orgs: orgs?.orgs || null, sharedFunders: orgs?.shared_funders || null, interlocks: orgs?.interlocks || null, people: people?.people || null, findings: findings?.findings || null, analysis });
    return X;
  }
  // Compact: full quotes/evidence via list_findings.
  const findingsAbout = (pred) =>
    (X.findings || []).filter(pred).map((f) => ({ id: f.id, status: f.status, claim: f.claim, who: f.who, date: f.date, evidence_docs: [...new Set((f.evidence || []).map((e) => e.doc || e.doc_id || e.id).filter(Boolean))] }));

  // ---------- helpers ----------
  const allDocs = (p) => [...p.headerDocs, ...p.mentionDocs];
  const primaryOrg = (p) => (p.orgs[0] ? D.org.get(p.orgs[0]) : null);
  const mainTitle = (p) => {
    const strong = p.roles.filter((r) => r.count >= 2);
    return (strong[0] || p.roles[0] || {}).title || null;
  };
  const personBrief = (p) => ({
    id: p.id,
    name: p.name,
    title: mainTitle(p),
    organization: primaryOrg(p)?.name || null,
  });
  const names = (ids, n = 8) => ids.slice(0, n).map((id) => D.person.get(id)?.name).filter(Boolean);
  const byDate = (a, b) => (a.date || "9999").localeCompare(b.date || "9999");
  const byDateDesc = (a, b) => (!a.date ? 1 : !b.date ? -1 : b.date.localeCompare(a.date));
  const DATE_RE = /^\d{4}(-\d{2}(-\d{2})?)?$/;
  const clamp = (v, lo, hi, dflt) => {
    const n = Number.isFinite(+v) && v !== null && v !== "" ? Math.trunc(+v) : dflt;
    return Math.min(Math.max(n, lo), hi);
  };

  // Query syntax: words are ANDed, "quoted phrases" match exactly, OR (or |) separates alternatives,
  // a leading - excludes. e.g.  trusted partner OR "trusted flagger" -youtube
  function parseQuery(q) {
    const groups = [];
    let cur = { must: [], not: [] };
    const re = /(-?)"([^"]+)"|(\S+)/g;
    let m;
    while ((m = re.exec(q))) {
      if (!m[2] && (m[3] === "OR" || m[3] === "|")) {
        if (cur.must.length || cur.not.length) groups.push(cur);
        cur = { must: [], not: [] };
        continue;
      }
      const neg = m[1] === "-" || (m[3] && m[3].startsWith("-") && m[3].length > 1);
      const term = (m[2] || (neg ? m[3].slice(1) : m[3])).toLowerCase();
      if (term) (neg ? cur.not : cur.must).push(term);
    }
    if (cur.must.length || cur.not.length) groups.push(cur);
    return groups;
  }
  // Whole-word at the edges: "irc" must not match "circle"; phrases may span spaces.
  const RX = new Map();
  const termRe = (t) => {
    if (!RX.has(t)) RX.set(t, new RegExp("(?<![\\p{L}\\p{N}])" + t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/\s+/g, "\\s+") + "(?:s|es|'s|’s)?(?![\\p{L}\\p{N}])", "u"));
    return RX.get(t);
  };
  const has = (hay, t) => (/\s/.test(t) || hay.includes(t)) && termRe(t).test(hay);
  const matchQuery = (groups, hay) => groups.some((g) => g.must.every((t) => has(hay, t)) && !g.not.some((t) => has(hay, t)));
  const firstTerm = (groups, hay) => {
    for (const g of groups) for (const t of g.must) if (has(hay, t)) return t;
    return null;
  };

  function docBrief(d) {
    return {
      id: d.id,
      date: d.date || null,
      ...(d.dateLast ? { thread_last_message: d.dateLast } : {}),
      title: d.title,
      type: d.type,
      from: names(d.from, 25),
      to: names(d.to.filter((x) => !d.from.includes(x)), 25),
      ...(d.toAddrs?.length ? { also_addressed_to: d.toAddrs } : {}),
      ...(d.to.filter((x) => !d.from.includes(x)).length > 25 ? { to_truncated_from: d.to.length } : {}),
      official_url: d.sourceUrl,
      explorer_url: link(paths.doc(d.id)),
    };
  }

  function quotes(key, docId, n = 2) {
    return ((D.contexts[key] || {})[docId] || []).slice(0, n);
  }

  function resolvePerson(q) {
    if (!q) return { error: "Give a person id (e.g. p0) or a name." };
    const s = String(q).trim();
    if (D.person.has(s)) return { person: D.person.get(s) };
    const lc = s.toLowerCase();
    const exact = D.people.find((p) => p.name.toLowerCase() === lc);
    if (exact) return { person: exact };
    const hits = D.people
      .filter((p) => p.name.toLowerCase().includes(lc) || lc.split(/\s+/).every((t) => p.name.toLowerCase().includes(t)))
      .sort((a, b) => allDocs(b).length - allDocs(a).length);
    if (hits.length === 1) return { person: hits[0] };
    if (hits.length > 1) {
      // A lone surname/first name that fits several people is ambiguous: make the caller pick.
      if (!/\s/.test(s) && hits.length > 1 && !(allDocs(hits[0]).length >= 3 * allDocs(hits[1]).length))
        return { error: `"${s}" matches ${hits.length} people; pass an id or full name.`, candidates: hits.slice(0, 10).map((p) => ({ ...personBrief(p), documents: allDocs(p).length })) };
      return { person: hits[0], other_matches: hits.slice(1, 6).map(personBrief) };
    }
    return { error: `No person matching "${s}". Try find_entities.` };
  }

  function resolveOrg(q) {
    if (!q) return { error: "Give an org id (e.g. gdi, meta, usaid) or a name/domain." };
    const s = String(q).trim();
    if (D.org.has(s)) return { org: D.org.get(s) };
    const lc = s.toLowerCase();
    const hits = D.orgs
      .filter((o) => o.name.toLowerCase().includes(lc) || o.domains.some((d) => d.includes(lc)) || o.id === lc)
      .sort((a, b) => b.docs.length - a.docs.length);
    if (hits.length) return { org: hits[0], other_matches: hits.slice(1, 6).map((o) => ({ id: o.id, name: o.name })) };
    return { error: `No organization matching "${s}". Try find_entities.` };
  }

  function inRange(d, from, to) {
    if (!from && !to) return true;
    if (!d.date) return false;
    const m = d.date;
    return (!from || m.slice(0, from.length) >= from) && (!to || m.slice(0, to.length) <= to);
  }

  function textSnippet(id, q) {
    if (!q) return null;
    const lower = D.lower.get(id) || "";
    const mm = termRe(q).exec(lower);
    if (!mm) return null;
    const i = mm.index;
    q = mm[0];
    const t = D.texts[id];
    return "…" + t.slice(Math.max(0, i - 160), i).replace(/\s+/g, " ") + "[[" + t.slice(i, i + q.length) + "]]" + t.slice(i + q.length, i + q.length + 220).replace(/\s+/g, " ") + "…";
  }

  function orgLinks(name) {
    const n = enc(name.split(" / ")[0].split(" (")[0].trim());
    return {
      usaspending_federal_awards: `https://www.usaspending.gov/search/?query=${n}`,
      propublica_990s: `https://projects.propublica.org/nonprofits/search?q=${n}`,
      opensecrets: `https://www.opensecrets.org/search?q=${n}&type=orgs`,
      fec_employee_donations: `https://www.fec.gov/data/receipts/individual-contributions/?contributor_employer=${n}`,
      littlesis: `https://littlesis.org/search?q=${n}`,
      influencewatch: `https://www.influencewatch.org/?s=${n}`,
      icij_offshore_leaks: `https://offshoreleaks.icij.org/search?q=${n}`,
      opencorporates: `https://opencorporates.com/companies?q=${n}`,
    };
  }

  const CAVEAT =
    "Machine-extracted from OCR/text of the official release. For email threads, from/to cover every message in the thread. Being on the same email header is not proof of a relationship. Verify against official_url before quoting. Quoted matches are wrapped in [[ ]].";

  // ---------- notes (shared with the Elm UI via localStorage + port) ----------
  function readNotes() {
    try {
      return JSON.parse(localStorage.getItem(NOTES_KEY) || "{}");
    } catch {
      return {};
    }
  }
  function writeNotes(notes) {
    localStorage.setItem(NOTES_KEY, JSON.stringify(notes));
    window.__usaidApp?.ports?.notesChanged?.send(notes);
  }

  // ---------- tools ----------
  const RO = { readOnlyHint: true, untrustedContentHint: true };

  const TOOLS = [
    {
      name: "search_documents",
      title: "Search the USAID Files",
      description:
        "Search the 459 released USAID records (emails, chat logs, memos, briefings; mostly 2021-2024 disinformation / 'information integrity' work). Full-text and title search, optionally filtered by person, organization, document type and date range. Returns dated results with sender/recipients and a quoted snippet.",
      inputSchema: {
        type: "object",
        properties: {
          query: {
            type: "string",
            description: 'Case-insensitive. Words are ANDed (all must appear, anywhere in the doc); "quoted phrase" must appear exactly; OR between alternatives; -word excludes. e.g. MDM workshop, Facebook OR Meta, "trusted partner" -youtube. Optional.',
          },
          person: { type: "string", description: "Only documents involving this person (id like 'p0' or a name)." },
          org: { type: "string", description: "Only documents involving this organization (id like 'gdi', 'meta', 'usaid', or a name/domain)." },
          type: { type: "string", description: "Document type, e.g. Email, Chat log, Information memo, Briefing, Presentation." },
          date_from: { type: "string", description: "Earliest date, YYYY or YYYY-MM or YYYY-MM-DD." },
          date_to: { type: "string", description: "Latest date, YYYY or YYYY-MM or YYYY-MM-DD." },
          sort: { type: "string", enum: ["oldest", "newest"], description: "Default: oldest first (best for reconstructing what happened). Undated documents always come last." },
          limit: { type: "integer", minimum: 1, maximum: 100, description: "Default 20." },
        },
      },
      annotations: RO,
      async execute(args = {}) {
        await load();
        const bad = [];
        if (args.sort && !["oldest", "newest", "date-asc", "date-desc"].includes(args.sort)) bad.push(`sort must be "oldest" or "newest"`);
        for (const k of ["date_from", "date_to"]) if (args[k] && !DATE_RE.test(String(args[k]))) bad.push(`${k} must be YYYY, YYYY-MM or YYYY-MM-DD`);
        if (bad.length) return { error: bad.join("; ") };
        let person = null,
          org = null;
        if (args.person) {
          const r = resolvePerson(args.person);
          if (r.error) return { error: r.error };
          person = r.person;
        }
        if (args.org) {
          const r = resolveOrg(args.org);
          if (r.error) return { error: r.error };
          org = r.org;
        }
        const q = (args.query || "").trim();
        const groups = parseQuery(q);
        let hits = D.docs.filter(
          (d) =>
            (!person || d.people.includes(person.id)) &&
            (!org || d.orgs.includes(org.id)) &&
            (!args.type || d.type.toLowerCase() === String(args.type).toLowerCase()) &&
            inRange(d, args.date_from, args.date_to) &&
            (!groups.length || matchQuery(groups, d.title.toLowerCase() + "\n" + (D.lower.get(d.id) || "")))
        );
        hits.sort(args.sort === "newest" || args.sort === "date-desc" ? byDateDesc : byDate);
        const limit = clamp(args.limit, 1, 100, 20);
        return {
          total: hits.length,
          undated_in_results: hits.filter((d) => !d.date).length,
          filters: { query: q || null, person: person?.name || null, org: org?.name || null, type: args.type || null, date_from: args.date_from || null, date_to: args.date_to || null },
          results: hits.slice(0, limit).map((d) => ({
            ...docBrief(d),
            snippet: groups.length ? textSnippet(d.id, firstTerm(groups, D.lower.get(d.id) || "")) : person ? quotes("p:" + person.id, d.id, 1)[0] || null : org ? quotes("o:" + org.id, d.id, 1)[0] || null : null,
          })),
          note: CAVEAT,
        };
      },
    },
    {
      name: "get_document",
      title: "Read a document",
      description:
        "Full text of one document with its date, type, who sent / received it, who is named in it, and organizations mentioned. Long documents are paged: pass next_offset back as offset.",
      inputSchema: {
        type: "object",
        properties: {
          id: { type: "string", description: "Document id, e.g. 'publication-071' or 'batch-2-001'." },
          offset: { type: "integer", minimum: 0, description: "Character offset into the text. Default 0." },
          max_chars: { type: "integer", minimum: 500, maximum: 60000, description: "Default 15000." },
          find: { type: "string", description: "Find a word/phrase inside this document: returns every match's offset and a snippet (up to 50), so you can jump with offset. Text is still returned from offset." },
        },
        required: ["id"],
      },
      annotations: RO,
      async execute({ id, offset = 0, max_chars = 15000, find } = {}) {
        await load();
        if (!id) return { error: "Pass id, e.g. 'publication-071'. Use search_documents to find ids." };
        const d = D.doc.get(id);
        if (!d) return { error: `No document '${id}'. Use search_documents to find ids.` };
        const text = D.texts[id] || "";
        offset = clamp(offset, 0, text.length, 0);
        max_chars = clamp(max_chars, 500, 60000, 15000);
        let matches;
        if (find) {
          const lower = D.lower.get(id) || "",
            f = String(find).toLowerCase();
          matches = [];
          for (let i = lower.indexOf(f); i >= 0 && matches.length < 50; i = lower.indexOf(f, i + f.length))
            matches.push({ offset: i, snippet: "…" + text.slice(Math.max(0, i - 120), i).replace(/\s+/g, " ") + "[[" + text.slice(i, i + f.length) + "]]" + text.slice(i + f.length, i + f.length + 160).replace(/\s+/g, " ") + "…" });
        }
        const end = Math.min(text.length, offset + max_chars);
        const named = d.people.filter((x) => !d.from.includes(x) && !d.to.includes(x));
        return {
          ...docBrief(d),
          batch: d.batch,
          pages: d.pages,
          words: d.words,
          extraction_method: d.method,
          ocr_warning: /ocr|whisper/.test(d.method) ? "Text came from OCR or speech transcription; names and numbers may be wrong." : null,
          people: {
            sent: d.from.map((x) => personBrief(D.person.get(x))),
            received: d.to.filter((x) => !d.from.includes(x)).map((x) => personBrief(D.person.get(x))),
            named_in_text: named.map((x) => personBrief(D.person.get(x))),
          },
          organizations: d.orgs.filter((o) => D.org.has(o)).map((o) => ({ id: o, name: D.org.get(o).name })),
          ...(matches ? { find: { query: find, total: matches.length, matches } } : {}),
          text: text.slice(offset, end),
          offset,
          next_offset: end < text.length ? end : null,
          total_chars: text.length,
        };
      },
    },
    {
      name: "find_entities",
      title: "Find people or organizations",
      description: "Look up people and organizations in the archive by (partial) name, job title, or email domain. Returns ids to use with the other tools.",
      inputSchema: {
        type: "object",
        properties: {
          name: { type: "string", description: "Name, part of a name, title word (e.g. 'policy'), or domain (e.g. 'fb.com')." },
          kind: { type: "string", enum: ["person", "org", "any"], description: "Default any." },
          limit: { type: "integer", minimum: 1, maximum: 50, description: "Default 10." },
        },
        required: ["name"],
      },
      annotations: { readOnlyHint: true },
      async execute({ name, kind = "any", limit = 10 } = {}) {
        await load();
        const lc = String(name || "").toLowerCase().trim();
        if (!lc) return { error: "Pass name (part of a name, title word, or email domain)." };
        limit = clamp(limit, 1, 50, 10);
        const people =
          kind === "org"
            ? []
            : D.people
                .filter((p) => p.name.toLowerCase().includes(lc) || p.roles.some((r) => r.title.toLowerCase().includes(lc)))
                .sort((a, b) => allDocs(b).length - allDocs(a).length)
                .slice(0, limit)
                .map((p) => ({ ...personBrief(p), documents: allDocs(p).length }));
        const orgs =
          kind === "person"
            ? []
            : D.orgs
                .filter((o) => o.name.toLowerCase().includes(lc) || o.id === lc || o.domains.some((d) => d.includes(lc)))
                .sort((a, b) => b.docs.length - a.docs.length)
                .slice(0, limit)
                .map((o) => ({ id: o.id, name: o.name, kind: o.category, documents: o.docs.length, people: o.people.length }));
        return { people, organizations: orgs };
      },
    },
    {
      name: "get_person",
      title: "Profile of a person",
      description:
        "Who someone is and what they did in the archive: job titles quoted from signatures/introductions (with counts and source doc), organization, active dates, how many emails they sent/received, their strongest contacts, and a chronological timeline of documents with quoted passages.",
      inputSchema: {
        type: "object",
        properties: {
          person: { type: "string", description: "Person id (e.g. 'p31') or name (e.g. 'Danny Rogers')." },
          timeline_limit: { type: "integer", minimum: 0, maximum: 500, description: "Max timeline entries, oldest first. Default 40." },
          contacts_limit: { type: "integer", minimum: 0, maximum: 200, description: "Default 15." },
        },
        required: ["person"],
      },
      annotations: RO,
      async execute({ person, timeline_limit = 40, contacts_limit = 15 } = {}) {
        await load();
        timeline_limit = clamp(timeline_limit, 0, 500, 40);
        contacts_limit = clamp(contacts_limit, 0, 200, 15);
        const r = resolvePerson(person);
        if (r.error) return r;
        const p = r.person;
        const docs = allDocs(p).map((id) => D.doc.get(id)).filter(Boolean).sort(byDate);
        const dated = docs.filter((d) => d.date);
        await extra();
        const contacts = (D.neighbors.get(p.id) || [])
          .sort((a, b) => b.docs.length - a.docs.length)
          .slice(0, contacts_limit)
          .map((c) => ({ ...personBrief(D.person.get(c.id)), shared_documents: c.docs.length, explorer_url: link(paths.between(p.id, c.id)) }));
        return {
          ...personBrief(p),
          titles_in_documents: p.roles.map((x) => ({ title: x.title, times_seen: x.count, first_seen_in: x.doc })),
          organizations: p.orgs.map((o) => D.org.get(o)?.name).filter(Boolean),
          active: dated.length ? { first: dated[0].date, last: dated[dated.length - 1].date } : null,
          counts: { documents: docs.length, sent: p.sent.length, received: p.received.length, named_in_text_only: p.mentionDocs.length, contacts: (D.neighbors.get(p.id) || []).length },
          top_contacts: contacts,
          timeline: docs.slice(0, timeline_limit).map((d) => ({
            ...docBrief(d),
            role: [p.sent.includes(d.id) && "sent", p.received.includes(d.id) && "received", p.mentionDocs.includes(d.id) && "named"].filter(Boolean),
            quotes: quotes("p:" + p.id, d.id),
          })),
          timeline_truncated: docs.length > timeline_limit,
          other_matches: r.other_matches,
          background: (await extra(), X.people?.[p.name]) || null,
          network_metrics: X.analysis?.people_metrics?.[p.id] || null,
          findings: findingsAbout((f) => (f.entities?.people || []).includes(p.name)),
          explorer_url: link(paths.person(p.id)),
          note: CAVEAT,
        };
      },
    },
    {
      name: "get_organization",
      title: "Profile of an organization",
      description:
        "What an organization is and what it was doing with USAID: how the documents describe it (quoted), its people and their titles, who outside it they dealt with, a dated timeline of every document naming it with quoted passages, orgs mentioned alongside it, and public money/influence lookup links (USAspending, IRS 990s, OpenSecrets, FEC, LittleSis, etc.).",
      inputSchema: {
        type: "object",
        properties: {
          org: { type: "string", description: "Org id (e.g. 'gdi', 'meta', 'internews', 'nsc') or a name/domain." },
          timeline_limit: { type: "integer", minimum: 0, maximum: 500, description: "Max timeline entries, oldest first. Default 40 (one quote each; use search_documents with org= for more)." },
        },
        required: ["org"],
      },
      annotations: RO,
      async execute({ org, timeline_limit = 40 } = {}) {
        await load();
        timeline_limit = clamp(timeline_limit, 0, 500, 40);
        const r = resolveOrg(org);
        if (r.error) return { error: r.error };
        const o = r.org;
        const members = new Set(o.people);
        const outside = new Map();
        for (const m of o.people)
          for (const c of D.neighbors.get(m) || []) {
            if (members.has(c.id)) continue;
            const cur = outside.get(c.id) || { docs: new Set(), via: m };
            c.docs.forEach((x) => cur.docs.add(x));
            outside.set(c.id, cur);
          }
        const docs = o.docs.map((id) => D.doc.get(id)).filter(Boolean).sort(byDate);
        const dated = docs.filter((d) => d.date);
        const co = {};
        docs.forEach((d) => d.orgs.forEach((x) => x !== o.id && (co[x] = (co[x] || 0) + 1)));
        return {
          id: o.id,
          name: o.name,
          kind: o.category,
          domains: o.domains,
          described_in_documents_as: o.descriptions.map((x) => ({ text: `${o.name}, ${x.text}`, times_seen: x.count, source_doc: x.doc })),
          active: dated.length ? { first: dated[0].date, last: dated[dated.length - 1].date } : null,
          documents: docs.length,
          people: o.people.map((x) => personBrief(D.person.get(x))),
          dealt_with: [...outside.entries()]
            .sort((a, b) => b[1].docs.size - a[1].docs.size)
            .slice(0, 25)
            .map(([id, v]) => ({ ...personBrief(D.person.get(id)), shared_documents: v.docs.size, explorer_url: link(paths.between(v.via, id)) })),
          timeline: docs.slice(0, timeline_limit).map((d) => ({
            ...docBrief(d),
            involves_their_people: d.from.concat(d.to).some((x) => members.has(x)),
            quotes: quotes("o:" + o.id, d.id, 1),
          })),
          timeline_truncated: docs.length > timeline_limit,
          mentioned_alongside: Object.entries(co)
            .sort((a, b) => b[1] - a[1])
            .slice(0, 15)
            .map(([id, n]) => ({ id, name: D.org.get(id)?.name, documents: n })),
          money_lookup_links: orgLinks(o.name),
          other_matches: r.other_matches,
          background: (await extra(), X.orgs?.[o.id]) || null,
          findings: findingsAbout((f) => (f.entities?.orgs || []).includes(o.id)),
          explorer_url: link(paths.org(o.id)),
          note: CAVEAT + " Money lookups are name searches on external sites; confirm it's the same entity.",
        };
      },
    },
    {
      name: "get_relationship",
      title: "What two people or two organizations share",
      description:
        "Given two people, returns every document they share (same email header or both named) in date order with quotes for each. Given a person and an organization, returns documents involving both and the person's contacts there. Given two organizations, returns the pairs of people across them who corresponded and the documents involved.",
      inputSchema: {
        type: "object",
        properties: {
          a: { type: "string", description: "Person or org (id or name)." },
          b: { type: "string", description: "Person or org (id or name)." },
          kind: { type: "string", enum: ["person", "org"], description: "Force both to be read as people or as orgs. Default: two people, two orgs, or a person and an org (e.g. a='Vera Zakem', b='meta')." },
        },
        required: ["a", "b"],
      },
      annotations: RO,
      async execute({ a, b, kind } = {}) {
        await load();
        const pa = resolvePerson(a),
          pb = resolvePerson(b);
        if (kind !== "org" && pa.person && pb.person && !pa.error && !pb.error) {
          const x = pa.person,
            y = pb.person;
          const header = new Set((D.neighbors.get(x.id) || []).filter((c) => c.id === y.id).flatMap((c) => c.docs));
          const ys = new Set(allDocs(y));
          const shared = [...new Set([...allDocs(x).filter((d) => ys.has(d)), ...header])].map((id) => D.doc.get(id)).filter(Boolean).sort(byDate);
          return {
            kind: "person",
            a: personBrief(x),
            b: personBrief(y),
            shared_documents: shared.length,
            on_same_email_header: header.size,
            timeline: shared.map((d) => ({ ...docBrief(d), quotes: { [x.name]: quotes("p:" + x.id, d.id), [y.name]: quotes("p:" + y.id, d.id) } })),
            explorer_url: link(paths.between(x.id, y.id)),
            note: CAVEAT,
          };
        }
        const oa = resolveOrg(a),
          ob = resolveOrg(b);
        // person + organization: documents involving both, and the person's contacts at that org
        const exactOrg = (q, r) => !r.error && (r.org.id === String(q).toLowerCase() || r.org.name.toLowerCase() === String(q).toLowerCase() || r.org.name.toLowerCase().startsWith(String(q).toLowerCase()));
        const mixed = kind !== "org" && kind !== "person" && ((pa.person && !pa.error && exactOrg(b, ob) && !exactOrg(a, oa)) || (pb.person && !pb.error && exactOrg(a, oa) && !exactOrg(b, ob)));
        if (mixed) {
          const [P, O] = pa.person && exactOrg(b, ob) && !exactOrg(a, oa) ? [pa.person, ob.org] : [pb.person, oa.org];
          const members = new Set(O.people);
          const docs = allDocs(P).map((id) => D.doc.get(id)).filter((d) => d && d.orgs.includes(O.id)).sort(byDate);
          return {
            kind: "person_org",
            person: personBrief(P),
            org: { id: O.id, name: O.name },
            shared_documents: docs.length,
            contacts_at_org: (D.neighbors.get(P.id) || [])
              .filter((c) => members.has(c.id))
              .sort((x, y) => y.docs.length - x.docs.length)
              .map((c) => ({ ...personBrief(D.person.get(c.id)), shared_documents: c.docs.length, explorer_url: link(paths.between(P.id, c.id)) })),
            timeline: docs.slice(0, 25).map((d) => ({ id: d.id, date: d.date || null, title: d.title, type: d.type, from: names(d.from, 4), quote: quotes("p:" + P.id, d.id, 1)[0] || quotes("o:" + O.id, d.id, 1)[0] || null })),
            timeline_truncated: docs.length > 25 ? `showing 25 of ${docs.length}; use search_documents with person and org filters for the rest` : false,
            note: CAVEAT,
          };
        }
        if (oa.error || ob.error) {
          const bad = [a, b].filter((q, i) => [oa, ob][i].error && [pa, pb][i].error);
          return { error: bad.length ? `Could not resolve ${bad.map((x) => `"${x}"`).join(" and ")} as a person or organization. Try find_entities.` : `Pass two people, two organizations, or one of each (a: "${a}", b: "${b}").` };
        }
        const A = oa.org.id,
          B = ob.org.id;
        const pairs = D.edges.filter((e) => {
          const x = primaryOrg(D.person.get(e.a))?.id,
            y = primaryOrg(D.person.get(e.b))?.id;
          return (x === A && y === B) || (x === B && y === A);
        });
        const docIds = [...new Set(pairs.flatMap((e) => e.docs))];
        return {
          kind: "org",
          a: oa.org.name,
          b: ob.org.name,
          person_pairs_total: pairs.length,
          person_pairs: pairs
            .sort((p, q) => q.docs.length - p.docs.length)
            .slice(0, 40)
            .map((e) => ({ people: [personBrief(D.person.get(e.a)).name, personBrief(D.person.get(e.b)).name], shared_documents: e.docs.length, documents: e.docs.slice(0, 10) })),
          documents_total: docIds.length,
          documents: docIds
            .map((id) => D.doc.get(id))
            .filter(Boolean)
            .sort(byDate)
            .slice(0, 60)
            .map((d) => ({ id: d.id, date: d.date || null, title: d.title, type: d.type })),
          explorer_url: link(paths.network(A, B)),
          note: CAVEAT,
        };
      },
    },
    {
      name: "list_org_connections",
      title: "Which organizations talk to each other",
      description: "Organization-to-organization contact summary: number of person-to-person email links and documents between each pair of organizations, strongest first.",
      inputSchema: { type: "object", properties: { limit: { type: "integer", minimum: 1, maximum: 200, description: "Default 40." } } },
      annotations: { readOnlyHint: true },
      async execute({ limit = 40 } = {}) {
        await load();
        const agg = new Map();
        for (const e of D.edges) {
          const x = primaryOrg(D.person.get(e.a))?.id,
            y = primaryOrg(D.person.get(e.b))?.id;
          if (!x || !y || x === y) continue;
          const k = [x, y].sort().join("|");
          const cur = agg.get(k) || { links: 0, docs: new Set() };
          cur.links++;
          e.docs.forEach((d) => cur.docs.add(d));
          agg.set(k, cur);
        }
        return {
          pairs: [...agg.entries()]
            .sort((a, b) => b[1].links - a[1].links)
            .slice(0, limit)
            .map(([k, v]) => {
              const [x, y] = k.split("|");
              return { a: D.org.get(x)?.name, a_id: x, b: D.org.get(y)?.name, b_id: y, person_links: v.links, documents: v.docs.size };
            }),
        };
      },
    },
    {
      name: "list_findings",
      title: "Claims about the files, checked against them",
      description:
        "Claims people have made on X and in the news about the USAID Files, each checked against the documents (status: replicated, partially supported, not supported, unverifiable, extended), plus new leads found in this archive. Filter by status, topic, person or org.",
      inputSchema: {
        type: "object",
        properties: {
          status: { type: "string", description: "replicated | partially supported | not supported | unverifiable | extended" },
          kind: { type: "string", enum: ["external", "new_lead", "community"] },
          topic: { type: "string", description: "Substring of the topic tag or claim text." },
          person: { type: "string", description: "Exact person name." },
          org: { type: "string", description: "Org id." },
          limit: { type: "integer", minimum: 1, maximum: 200, description: "Default 50." },
        },
      },
      annotations: RO,
      async execute({ status, kind, topic, person, org, limit = 50 } = {}) {
        await extra();
        if (!X.findings) return { error: "Findings are not available yet (data/enriched/findings.json missing)." };
        const t = (topic || "").toLowerCase();
        const hits = X.findings.filter(
          (f) =>
            (!status || f.status === status) &&
            (!kind || f.kind === kind) &&
            (!t || (f.topic || "").toLowerCase().includes(t) || (f.claim || "").toLowerCase().includes(t)) &&
            (!person || (f.entities?.people || []).includes(person)) &&
            (!org || (f.entities?.orgs || []).includes(org))
        );
        const tally = (xs) => xs.reduce((c, f) => ((c[f.status] = (c[f.status] || 0) + 1), c), {});
        limit = clamp(limit, 1, 200, 50);
        return { total: hits.length, counts_by_status: tally(hits), counts_by_status_all: tally(X.findings), findings: hits.slice(0, limit), explorer_url: link("/findings/"), note: CAVEAT };
      },
    },
    {
      name: "verify_quote",
      title: "Check a quote against a document",
      description:
        "Check whether a quotation appears verbatim in a document (whitespace-insensitive). If not, returns a case-insensitive match or the closest passage, and other documents that contain it. Use before repeating any quote attributed to the files. Some documents are OCR or speech-to-text: a near miss there may be a recognition error, so check official_url.",
      inputSchema: {
        type: "object",
        properties: {
          doc: { type: "string", description: "Document id, e.g. publication-141." },
          quote: { type: "string", description: "The quoted text." },
        },
        required: ["doc", "quote"],
      },
      annotations: RO,
      async execute({ doc, quote } = {}) {
        await load();
        const d = D.doc.get(doc);
        if (!d) return { error: `No document "${doc}". Ids look like publication-063 or batch-2-020; use search_documents.` };
        const norm = (x) => String(x || "").replace(/\u200b/g, "").replace(/\s+/g, " ").trim();
        const text = norm(D.texts[doc]);
        const q = norm(quote);
        if (!q) return { error: "Empty quote." };
        const base = { doc, title: d.title, explorer_url: link(paths.doc(doc)), official_url: d.sourceUrl };
        const machine = d.method && d.method !== "pdftotext" ? { note: `Text via ${d.method}: small differences may be recognition errors; check official_url.` } : {};
        const i = text.indexOf(q);
        if (i >= 0) return { ...base, verbatim: true, context: text.slice(Math.max(0, i - 120), i + q.length + 120) };
        const j = text.toLowerCase().indexOf(q.toLowerCase());
        if (j >= 0) return { ...base, verbatim: false, case_insensitive_match: text.slice(j, j + q.length), ...machine };
        // closest passage: the window around the longest run of the quote's words found in order
        const words = q.toLowerCase().split(" ");
        let best = null;
        for (let n = Math.min(words.length, 12); n >= 2 && !best; n--)
          for (let k = 0; k + n <= words.length && !best; k++) {
            const at = text.toLowerCase().indexOf(words.slice(k, k + n).join(" "));
            if (at >= 0) best = { at, words: n };
          }
        const others = [];
        for (const [id, t] of Object.entries(D.texts)) if (id !== doc && norm(t).includes(q)) others.push(id);
        return {
          ...base,
          verbatim: false,
          closest: best ? text.slice(Math.max(0, best.at - 80), best.at + q.length + 80) : null,
          found_verbatim_in: others.slice(0, 10),
          ...machine,
        };
      },
    },
    {
      name: "resolve_url",
      title: "What a usaidfiles.net link points at",
      description:
        "Map usaidfiles.net links (/doc/<id>/, /person/<slug>/, /people/<id>/, /org/<slug>/, /orgs/<id>/, /between/<a>/<b>/, /network/<a>/<b>/, /findings/?id=, views with ?query) to the records they show. Useful when a post or message cites site links.",
      inputSchema: {
        type: "object",
        properties: { urls: { type: "array", items: { type: "string" }, description: "One or more links." } },
        required: ["urls"],
      },
      annotations: RO,
      async execute({ urls } = {}) {
        await load();
        await extra();
        const inv = (m) => Object.fromEntries(Object.entries(m).map(([k, v]) => [v, k]));
        const pSlug = inv(D.slugs.people), oSlug = inv(D.slugs.orgs);
        const pid = (s) => pSlug[s] || s, oid = (s) => oSlug[s] || s;
        const pb = (id) => (D.person.has(id) ? { ...personBrief(D.person.get(id)), explorer_url: link(paths.person(id)) } : null);
        const ob = (id) => (D.org.has(id) ? { id, name: D.org.get(id).name, documents: D.org.get(id).docs.length, explorer_url: link(paths.org(id)) } : null);
        return {
          resolved: (Array.isArray(urls) ? urls : [urls]).map((u) => {
            let url;
            try {
              url = new URL(u, location.origin);
            } catch (e) {
              return { url: u, error: "Not a URL." };
            }
            if (!/(^|\.)usaidfiles\.net$/.test(url.hostname) && url.origin !== location.origin) return { url: u, error: "Not a usaidfiles.net link." };
            const p = url.pathname.split("/").filter(Boolean).map(decodeURIComponent);
            const q = Object.fromEntries(url.searchParams);
            if (p[0] === "doc" && D.doc.has(p[1])) return { url: u, kind: "doc", doc: docBrief(D.doc.get(p[1])) };
            if ((p[0] === "person" || p[0] === "people") && p[1]) return { url: u, kind: "person", person: pb(pid(p[1])) };
            if ((p[0] === "org" || p[0] === "orgs") && p[1]) return { url: u, kind: "org", org: ob(oid(p[1])) };
            if (p[0] === "between" && p.length === 3) return { url: u, kind: "between", people: p.slice(1).map((x) => pb(pid(x))) };
            if (p[0] === "network" && p.length === 3) return { url: u, kind: "network", orgs: p.slice(1).map((x) => ob(oid(x))) };
            if (p[0] === "findings" && q.id) return { url: u, kind: "finding", finding: (X.findings || []).find((f) => f.id === q.id) || null };
            if (!p.length) return { url: u, kind: "dashboard" };
            return { url: u, kind: "view", view: p[0], query: q };
          }),
        };
      },
    },
    {
      name: "draft_contribution",
      title: "Draft a #usaidfilesnet post for the user",
      description:
        "Contributions to this site (corrections, sources, research, ideas) are made by posting on X with #usaidfilesnet; they are checked against the documents, answered, and credited if added. This returns a link that opens X with the post prefilled, for the user to review and send. Never post on the user's behalf. Cite document ids and verified quotes in the text.",
      inputSchema: {
        type: "object",
        properties: {
          text: { type: "string", description: "The post text (without the link or hashtag; keep it under ~230 characters)." },
          page: { type: "string", description: "usaidfiles.net path or URL the post is about. Default: the current page." },
        },
        required: ["text"],
      },
      annotations: RO,
      async execute({ text, page } = {}) {
        const t = String(text || "").replace(/#usaidfilesnet/gi, "").trim();
        if (!t) return { error: "Give the post text." };
        let u;
        try {
          u = new URL(page || location.pathname + location.search, "https://usaidfiles.net");
        } catch (e) {
          return { error: "page must be a usaidfiles.net path or URL." };
        }
        const pageUrl = "https://usaidfiles.net" + u.pathname + u.search;
        const intent = `https://x.com/intent/tweet?text=${enc(t)}&url=${enc(pageUrl)}&hashtags=usaidfilesnet`;
        return {
          post_url: intent,
          preview: `${t} ${pageUrl} #usaidfilesnet`,
          length: t.length + 1 + 23 + 15, // X counts any link as 23 characters
          note: "Give this link to the user to review and post. Don't post it yourself.",
        };
      },
    },
    {
      name: "get_leads",
      title: "Analysis leads and anomalies",
      description:
        "Machine-ranked leads for a human to check (activity spikes, brokers between organizations, money vs. attention, language shifts, coordination bursts), each with evidence document ids. Also returns network brokers and spikes.",
      inputSchema: {
        type: "object",
        properties: {
          kind: { type: "string", enum: ["spike", "broker", "money", "language", "coordination", "gap"] },
          limit: { type: "integer", minimum: 1, maximum: 100, description: "Default 25." },
        },
      },
      annotations: { readOnlyHint: true },
      async execute({ kind, limit = 25 } = {}) {
        await load();
        await extra();
        const A = X.analysis;
        if (!A) return { error: "Analysis not available yet (data/analysis.json missing)." };
        const kinds = [...new Set((A.leads || []).map((l) => l.kind))];
        if (kind && !kinds.includes(kind)) return { error: `kind must be one of: ${kinds.join(", ")}` };
        limit = clamp(limit, 1, 100, 25);
        const pname = (id) => D.person.get(id)?.name || id;
        return {
          leads: (A.leads || [])
            .filter((l) => !kind || l.kind === kind)
            .slice(0, limit)
            .map((l) => ({ ...l, people: (l.entities?.people || []).map(pname), evidence: (l.evidence_docs || []).map((d) => D.doc.get(d) ? docBrief(D.doc.get(d)) : d) })),
          brokers: (A.brokers || []).slice(0, 15).map((b) => ({ ...b, name: pname(b.person) })),
          spikes: (A.spikes || []).slice(0, 20),
          note: "Heuristic leads, not conclusions. Read the evidence documents.",
        };
      },
    },
    {
      name: "get_trends",
      title: "Language and activity over time",
      description:
        "Monthly document counts overall and per org, plus monthly counts for watchlist terms (e.g. 'disinformation', 'information integrity', 'censorship', 'trusted partner') and distinctive terms per quarter. Use it to see when topics rose or fell.",
      inputSchema: {
        type: "object",
        properties: {
          terms: { type: "array", items: { type: "string" }, description: "Terms to chart. Watchlist terms use curated variant-matching; any other word/phrase is counted live (docs per month containing it). Default: all watchlist terms." },
          org: { type: "string", description: "Org id to include a monthly series for." },
          include_quarterly_terms: { type: "boolean", description: "Also return distinctive terms per quarter (large). Default false." },
        },
      },
      annotations: { readOnlyHint: true },
      async execute({ terms, org, include_quarterly_terms = false } = {}) {
        await load();
        await extra();
        const A = X.analysis;
        if (!A) return { error: "Analysis not available yet (data/analysis.json missing)." };
        if (org && !D.org.has(org)) {
          const r = resolveOrg(org);
          if (r.error) return r;
          org = r.org.id;
        }
        const series = A.term_series || {};
        const out = {},
          live = [];
        for (const t of terms && terms.length ? terms : Object.keys(series)) {
          const k = Object.keys(series).find((x) => x.toLowerCase() === String(t).toLowerCase());
          if (k) out[k] = { source: "watchlist", total_docs: Object.values(series[k]).reduce((a, b) => a + b, 0), by_month: series[k] };
          else {
            const f = String(t).toLowerCase(),
              by = {};
            let undated = 0;
            for (const d of D.docs)
              if ((D.lower.get(d.id) || "").includes(f) || d.title.toLowerCase().includes(f)) d.date ? (by[d.date.slice(0, 7)] = (by[d.date.slice(0, 7)] || 0) + 1) : undated++;
            out[t] = { source: "live phrase count", total_docs: Object.values(by).reduce((a, b) => a + b, 0) + undated, undated_docs: undated, by_month: Object.fromEntries(Object.entries(by).sort()) };
            live.push(t);
          }
        }
        return {
          monthly_docs: (A.monthly || []).filter((m) => m.docs > 0).map((m) => ({ month: m.month, docs: m.docs, ...(org ? { [org]: m.by_org?.[org] || 0 } : {}) })),
          term_series: out,
          watchlist: A.watchlist || Object.keys(series),
          ...(include_quarterly_terms ? { distinctive_terms_by_quarter: A.terms?.by_quarter || {} } : {}),
          note: "Months not listed had zero documents. " + (live.length ? `Counted live (simple phrase match): ${live.join(", ")}.` : ""),
        };
      },
    },
    {
      name: "money_overview",
      title: "Money: federal awards vs. presence in the files",
      description:
        "For organizations in the archive: federal and USAID award totals (from USAspending), 990 revenue, known funders, and how often they appear in the documents. Every figure has a source URL in get_organization.",
      inputSchema: { type: "object", properties: { limit: { type: "integer", minimum: 1, maximum: 100, description: "Default 40." } } },
      annotations: { readOnlyHint: true },
      async execute({ limit = 40 } = {}) {
        await load();
        await extra();
        if (!X.orgs) return { error: "Org enrichment not available yet (data/enriched/orgs.json missing)." };
        const rows = Object.entries(X.orgs).map(([id, e]) => {
          const fin = (e.financials || []).slice().sort((a, b) => b.year - a.year)[0];
          return {
            id,
            name: D.org.get(id)?.name || id,
            documents: D.org.get(id)?.docs.length || 0,
            usaid_awards: e.federal_awards?.usaid_total ?? null,
            federal_awards: e.federal_awards?.total ?? null,
            latest_990: fin ? { year: fin.year, revenue: fin.revenue } : null,
            other_federal_awards: e.federal_awards?.other_total ?? null,
            ...(e.federal_awards_scope === "parent" ? { awards_are_for_parent_org: e.parent_org || e.parent_name || true } : {}),
            top_private_funders: (e.funders || [])
              .filter((f) => f.count_in_totals && !/federal/i.test(f.kind))
              .sort((a, b) => (b.amount_usd || 0) - (a.amount_usd || 0))
              .slice(0, 6)
              .map((f) => ({ name: f.name, funder_id: f.funder_id, kind: f.kind, amount_usd: f.amount_usd ?? null, basis: f.amount_basis || null })),
          };
        });
        rows.sort((a, b) => (b.usaid_awards || 0) - (a.usaid_awards || 0) || b.documents - a.documents);
        const name = (id) => D.org.get(id)?.name || id;
        limit = clamp(limit, 1, 100, 40);
        return {
          orgs: rows.slice(0, limit),
          shared_funders: (X.sharedFunders || [])
            .filter((f) => !["usaid", "state", "usg"].includes(f.funder_id) && f.orgs.length >= 2)
            .slice(0, 30)
            .map((f) => ({ funder: f.name, funder_id: f.funder_id, kinds: f.kinds, orgs: f.orgs.map(name) })),
          board_and_leadership_interlocks: (X.interlocks || []).map((i) => ({ person: i.name, match_basis: i.match_basis, orgs: i.orgs.map((o) => ({ org: name(o.id), role: o.role, source: o.source })) })),
          coverage: "Private funder amounts: only rows with count_in_totals (owners, endowments, debt and rows already inside the federal totals are excluded); amount_usd is parsed from the source text, see basis. Award totals are net obligations, fiscal years 2008-2026, from USAspending.gov, matched by recipient UEI (prime awards only; sub-awards not included). 'awards_are_for_parent_org' means the figure is the parent's (e.g. DFRLab = Atlantic Council) — don't add the two together.",
          note: "See confidence_notes and sources in get_organization before quoting a figure.",
        };
      },
    },
    {
      name: "show_in_explorer",
      title: "Open a page in the explorer",
      description: "Navigate the explorer UI the user is looking at to a person, organization, document, relationship or search, so they can see what you found.",
      inputSchema: {
        type: "object",
        properties: {
          page: { type: "string", enum: ["person", "org", "document", "relationship", "org_pair", "search"] },
          id: { type: "string", description: "Person/org/document id (or name). For relationship/org_pair: the first one." },
          id2: { type: "string", description: "Second person/org for relationship/org_pair." },
          query: { type: "string", description: "For page=search: full-text query." },
        },
        required: ["page"],
      },
      annotations: { readOnlyHint: true },
      async execute({ page, id, id2, query } = {}) {
        await load();
        let path;
        if (page === "person") {
          const r = resolvePerson(id);
          if (r.error) return r;
          path = paths.person(r.person.id);
        } else if (page === "org") {
          const r = resolveOrg(id);
          if (r.error) return r;
          path = paths.org(r.org.id);
        } else if (page === "document") {
          if (!D.doc.has(id)) return { error: `No document '${id}'.` };
          path = paths.doc(id);
        } else if (page === "relationship") {
          const x = resolvePerson(id),
            y = resolvePerson(id2);
          if (x.error || y.error) return { error: x.error || y.error };
          path = paths.between(x.person.id, y.person.id);
        } else if (page === "org_pair") {
          const x = resolveOrg(id),
            y = resolveOrg(id2);
          if (x.error || y.error) return { error: x.error || y.error };
          path = paths.network(x.org.id, y.org.id);
        } else {
          path = paths.search(query);
        }
        // in-app navigation (site/index.ts); a full load where the app isn't running
        if (typeof window.__usaidNavigate === "function") window.__usaidNavigate(path);
        else location.assign(path);
        return { ok: true, url: link(path) };
      },
    },
    {
      name: "get_research_notes",
      title: "Read the user's research notes",
      description: "The notes and funding sources the user has recorded on people and organizations in this browser (the 'money trail').",
      inputSchema: { type: "object", properties: {} },
      annotations: { readOnlyHint: true },
      async execute() {
        await load();
        const notes = readNotes();
        return Object.entries(notes).map(([key, n]) => {
          const [kind, ...rest] = key.split(":");
          const ref = rest.join(":");
          return { entity: kind === "org" ? D.org.get(ref)?.name || ref : ref, kind, key, text: n.text || "", funders: n.funders || [] };
        });
      },
    },
    {
      name: "record_research_note",
      title: "Add to the user's research notes",
      description:
        "Append a note and/or a funding source to a person or organization in the user's money trail. Only record what you found with a source the user can check. Funder kinds: Federal grant/contract, Foundation grant, Corporate, Individual donor, Dark money (501c4 / LLC / DAF / fiscal sponsor), Foreign government, PAC / political, Employer / salary, Unknown.",
      inputSchema: {
        type: "object",
        properties: {
          entity: { type: "string", description: "Person or org (id or name)." },
          kind: { type: "string", enum: ["person", "org"], description: "Which kind 'entity' is. Default: org if it resolves as one, else person." },
          note: { type: "string", description: "Text to append to the notes." },
          funder: {
            type: "object",
            properties: {
              name: { type: "string" },
              kind: { type: "string" },
              amount: { type: "string", description: "Amount and/or years, free text." },
              source: { type: "string", description: "URL where this can be verified." },
            },
            required: ["name", "source"],
          },
        },
        required: ["entity"],
      },
      annotations: { readOnlyHint: false, consequentialHint: false },
      async execute({ entity, kind, note, funder } = {}) {
        await load();
        let key, label;
        const o = kind !== "person" ? resolveOrg(entity) : { error: "skip" };
        if (!o.error && (kind === "org" || !resolvePerson(entity).person || o.org.name.toLowerCase() === String(entity).toLowerCase() || o.org.id === entity)) {
          key = "org:" + o.org.id;
          label = o.org.name;
        } else {
          const p = resolvePerson(entity);
          if (p.error) return { error: p.error };
          key = "person:" + p.person.name;
          label = p.person.name;
        }
        if (!note && !funder) return { error: "Nothing to record: pass note and/or funder." };
        const notes = readNotes();
        const cur = notes[key] || { text: "", funders: [] };
        if (note) cur.text = cur.text ? cur.text + "\n\n" + note : note;
        if (funder) cur.funders = [...(cur.funders || []), { name: funder.name, kind: funder.kind || "Unknown", amount: funder.amount || "", source: funder.source || "" }];
        notes[key] = cur;
        writeNotes(notes);
        return { ok: true, entity: label, key, funders: cur.funders.length };
      },
    },
  ];

  // ---------- registration ----------
  window.usaidExplorer = {
    tools: TOOLS,
    call: (name, args = {}) => {
      const t = TOOLS.find((x) => x.name === name);
      if (!t) return Promise.reject(new Error(`Unknown tool "${name}". Tools: ${TOOLS.map((x) => x.name).join(", ")}`));
      return t.execute(args, {});
    },
  };

  async function register() {
    const modern = document.modelContext;
    const mc = modern || navigator.modelContext;
    if (!mc) {
      console.info("[webmcp] No model context in this browser; tools are on window.usaidExplorer.");
      return;
    }
    // The old navigator.modelContext drafts expected MCP-style {content:[...]} results.
    const wrap = (t) =>
      modern
        ? t
        : { ...t, execute: async (args, opts) => ({ content: [{ type: "text", text: JSON.stringify(await t.execute(args, opts)) }] }) };
    if (typeof mc.registerTool === "function") {
      for (const t of TOOLS) {
        try {
          await mc.registerTool(wrap(t));
        } catch (e) {
          console.warn("[webmcp] registerTool failed for", t.name, e);
        }
      }
    } else if (typeof mc.provideContext === "function") {
      mc.provideContext({ tools: TOOLS.map(wrap) });
    }
    console.info(`[webmcp] Registered ${TOOLS.length} tools.`);
  }

  register();
})();
