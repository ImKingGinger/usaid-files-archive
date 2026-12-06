#!/usr/bin/env python3
"""Look things up in the USAID Files and check contributions against them.

Standard library only. Reads the site's public data (https://usaidfiles.net/data/),
cached in ~/.cache/usaidfiles for 6 hours, or a local copy with --data DIR
(e.g. site/public/data in the repo). Every command prints JSON.

  search  QUERY [--person P] [--org O] [--limit N]   full text; same syntax as the site:
            words ANDed, "exact phrase", OR between alternatives, -word excludes
  doc     ID [--find TEXT] [--offset N] [--max N]    metadata + text (paged), or matches of TEXT
  quote   ID "TEXT"                                  is TEXT verbatim in the document?
  person  NAME_OR_ID                                 titles, org, documents, top contacts
  org     NAME_OR_ID                                 people, documents, what the site knows
  between A B                                        documents two people share
  findings [QUERY] [--url POST_URL]                  existing checked claims (duplicate check)
  resolve URL [URL ...]                              what usaidfiles.net links point at
  issue   --post-url U --author @h ...               title/labels/body for the from-x issue
"""
import argparse
import difflib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request

BASE = "https://usaidfiles.net"
FILES = {
    "docs": "docs.json",
    "entities": "entities.json",
    "texts": "texts.json",
    "slugs": "slugs.json",
    "findings": "enriched/findings.json",
    "orgs_enriched": "enriched/orgs.json",
    "people_enriched": "enriched/people.json",
}
CACHE = os.path.join(os.path.expanduser("~"), ".cache", "usaidfiles")
MAX_AGE = 6 * 3600


# ---------- data ----------

class Data:
    def __init__(self, local=None, refresh=False):
        self.local, self.refresh, self._c = local, refresh, {}

    def get(self, key):
        if key not in self._c:
            self._c[key] = json.load(open(self._path(FILES[key]), encoding="utf-8"))
        return self._c[key]

    def _path(self, rel):
        if self.local:
            return os.path.join(self.local, rel)
        p = os.path.join(CACHE, rel)
        if self.refresh or not os.path.exists(p) or time.time() - os.path.getmtime(p) > MAX_AGE:
            os.makedirs(os.path.dirname(p), exist_ok=True)
            req = urllib.request.Request(f"{BASE}/data/{rel}", headers={"User-Agent": "usaidfiles-review"})
            with urllib.request.urlopen(req, timeout=120) as r, open(p + ".tmp", "wb") as f:
                f.write(r.read())
            os.replace(p + ".tmp", p)
        return p

    @property
    def docs(self):
        if "_docs" not in self._c:
            self._c["_docs"] = {d["id"]: d for d in self.get("docs")}
        return self._c["_docs"]

    @property
    def people(self):
        if "_people" not in self._c:
            self._c["_people"] = {p["id"]: p for p in self.get("entities")["people"]}
        return self._c["_people"]

    @property
    def orgs(self):
        if "_orgs" not in self._c:
            self._c["_orgs"] = {o["id"]: o for o in self.get("entities")["orgs"]}
        return self._c["_orgs"]

    def text(self, doc_id):
        return self.get("texts").get(doc_id, "")


# ---------- urls (same as the site) ----------

def seg(s):
    return urllib.request.quote(s, safe=":")


def url_doc(d, i):
    return f"{BASE}/doc/{seg(i)}/"


def url_person(d, pid):
    s = d.get("slugs")["people"].get(pid)
    return f"{BASE}/person/{s}/" if s else f"{BASE}/people/{seg(pid)}/"


def url_org(d, oid):
    s = d.get("slugs")["orgs"].get(oid)
    return f"{BASE}/org/{s}/" if s else f"{BASE}/orgs/{seg(oid)}/"


def url_between(a, b):
    a, b = sorted([a, b])
    return f"{BASE}/between/{seg(a)}/{seg(b)}/"


def url_network(d, a, b):
    so = d.get("slugs")["orgs"]
    a, b = sorted([so.get(a, a), so.get(b, b)])
    return f"{BASE}/network/{seg(a)}/{seg(b)}/"


# ---------- search (mirrors site/public/webmcp.js) ----------

def parse_query(q):
    groups, cur = [], {"must": [], "not": []}
    for m in re.finditer(r'(-?)"([^"]+)"|(\S+)', q):
        if not m.group(2) and m.group(3) in ("OR", "|"):
            if cur["must"] or cur["not"]:
                groups.append(cur)
            cur = {"must": [], "not": []}
            continue
        w = m.group(3)
        neg = m.group(1) == "-" or bool(w and w.startswith("-") and len(w) > 1)
        term = (m.group(2) or (w[1:] if neg else w)).lower()
        if term:
            cur["not" if neg else "must"].append(term)
    if cur["must"] or cur["not"]:
        groups.append(cur)
    return groups


_RX = {}


def term_re(t):
    # whole words at the edges ("irc" doesn't match "circle"), simple plurals, phrases span whitespace
    if t not in _RX:
        body = r"\s+".join(re.escape(p) for p in t.split())
        _RX[t] = re.compile(r"(?<![^\W_])" + body + r"(?:s|es|'s|’s)?(?![^\W_])")
    return _RX[t]


def matches(groups, hay):
    has = lambda t: term_re(t).search(hay) is not None
    return any(all(has(t) for t in g["must"]) and not any(has(t) for t in g["not"]) for g in groups)


def snippet(text, term, width=160):
    m = term_re(term).search(text.lower())
    if not m:
        return None
    i, j = m.start(), m.end()
    flat = lambda s: re.sub(r"\s+", " ", s)
    return "…" + flat(text[max(0, i - width):i]) + "[[" + text[i:j] + "]]" + flat(text[j:j + width + 60]) + "…"


def doc_brief(d, doc):
    return {"id": doc["id"], "title": doc["title"], "date": doc.get("date", ""), "type": doc.get("type", ""),
            "url": url_doc(d, doc["id"]), "official_url": doc.get("sourceUrl", "")}


# ---------- lookups ----------

def find_person(d, q):
    q = q.strip()
    if q in d.people:
        return d.people[q], []
    lc = q.lower()
    exact = [p for p in d.people.values() if p["name"].lower() == lc]
    if exact:
        return exact[0], []
    hits = [p for p in d.people.values() if all(t in p["name"].lower() for t in lc.split())]
    hits.sort(key=lambda p: -len(p["headerDocs"]) - len(p["mentionDocs"]))
    return (hits[0] if hits else None), hits[1:6]


def find_org(d, q):
    q = q.strip()
    if q in d.orgs:
        return d.orgs[q], []
    slug_to_id = {v: k for k, v in d.get("slugs")["orgs"].items()}
    if q in slug_to_id:
        return d.orgs[slug_to_id[q]], []
    lc = q.lower()
    hits = [o for o in d.orgs.values() if lc in o["name"].lower() or o["id"] == lc or any(lc in x for x in o.get("domains", []))]
    hits.sort(key=lambda o: -len(o["docs"]))
    return (hits[0] if hits else None), hits[1:6]


def person_brief(d, p):
    return {"id": p["id"], "name": p["name"], "titles": [r["title"] for r in p.get("roles", [])[:3]],
            "orgs": [d.orgs[o]["name"] if o in d.orgs else o for o in p.get("orgs", [])],
            "documents": len(set(p["headerDocs"]) | set(p["mentionDocs"])), "url": url_person(d, p["id"])}


def norm(s):
    return re.sub(r"\s+", " ", s.replace("​", "")).strip()


# ---------- commands ----------

def cmd_search(d, a):
    groups = parse_query(a.query)
    if not groups:
        return {"error": "empty query"}
    pid = find_person(d, a.person)[0]["id"] if a.person else None
    oid = find_org(d, a.org)[0]["id"] if a.org else None
    out = []
    for doc in sorted(d.docs.values(), key=lambda x: x.get("date") or "9999"):
        if pid and pid not in doc.get("people", []):
            continue
        if oid and oid not in doc.get("orgs", []):
            continue
        text = d.text(doc["id"])
        hay = (doc["title"] + "\n" + text).lower()
        if not matches(groups, hay):
            continue
        term = next((t for g in groups for t in g["must"] if term_re(t).search(hay)), None)
        out.append({**doc_brief(d, doc), "snippet": snippet(text, term) if term else None})
    return {"query": a.query, "total": len(out), "results": out[: a.limit],
            "search_page": f"{BASE}/docs/?q={urllib.request.quote(a.query)}&sort=date-asc"}


def cmd_doc(d, a):
    doc = d.docs.get(a.id)
    if not doc:
        return {"error": f"no document {a.id!r}", "hint": "ids look like publication-063 or batch-2-020; use search"}
    text = d.text(a.id)
    names = lambda ids: [d.people[i]["name"] for i in ids if i in d.people]
    res = {**doc_brief(d, doc), "pages": doc.get("pages"), "method": doc.get("method"),
           "from": names(doc.get("from", [])), "to": names(doc.get("to", [])), "named": names(doc.get("people", [])),
           "organizations": [{"id": o, "name": d.orgs[o]["name"]} for o in doc.get("orgs", []) if o in d.orgs],
           "length": len(text)}
    if doc.get("method") not in (None, "pdftotext"):
        res["warning"] = f"text via {doc['method']}: expect recognition errors; check the official file before quoting"
    if a.find:
        rx = term_re(a.find.lower())
        res["matches"] = [{"offset": m.start(), "context": norm(text[max(0, m.start() - 150): m.end() + 150])}
                          for m in rx.finditer(text.lower())][:50]
    else:
        res["offset"], res["text"] = a.offset, text[a.offset: a.offset + a.max]
        if a.offset + a.max < len(text):
            res["next_offset"] = a.offset + a.max
    return res


def cmd_quote(d, a):
    doc = d.docs.get(a.id)
    if not doc:
        return {"error": f"no document {a.id!r}"}
    text, q = norm(d.text(a.id)), norm(a.text)
    if not q:
        return {"error": "empty quote"}
    i = text.find(q)
    if i >= 0:
        return {"doc": a.id, "verbatim": True, "context": text[max(0, i - 120): i + len(q) + 120], "url": url_doc(d, a.id)}
    res = {"doc": a.id, "verbatim": False, "url": url_doc(d, a.id)}
    j = text.lower().find(q.lower())
    if j >= 0:
        res["case_insensitive_match"] = text[j: j + len(q)]
    else:
        # closest passage, to show what the document actually says
        sm = difflib.SequenceMatcher(None, text, q, autojunk=False)
        m = sm.find_longest_match(0, len(text), 0, len(q))
        if m.size:
            start = max(0, m.a - m.b)
            window = text[start: start + len(q)]
            res["closest"] = {"text": window, "similarity": round(difflib.SequenceMatcher(None, window, q).ratio(), 2)}
        others = [k for k, v in d.get("texts").items() if k != a.id and q in norm(v)]
        if others:
            res["found_verbatim_in_other_docs"] = others[:10]
    if doc.get("method") not in (None, "pdftotext"):
        res["note"] = f"this document's text is {doc['method']}: small differences may be recognition errors; check {doc.get('sourceUrl')}"
    return res


def cmd_person(d, a):
    p, others = find_person(d, a.name)
    if not p:
        return {"error": f"no person matching {a.name!r}"}
    edges = [e for e in d.get("entities")["edges"] if p["id"] in (e["a"], e["b"])]
    edges.sort(key=lambda e: -len(e["docs"]))
    contacts = []
    for e in edges[:15]:
        o = e["b"] if e["a"] == p["id"] else e["a"]
        if o in d.people:
            contacts.append({"id": o, "name": d.people[o]["name"], "shared_docs": len(e["docs"]), "between_url": url_between(p["id"], o)})
    bio = d.get("people_enriched").get("people", {}).get(p["name"])
    docs = sorted(set(p["headerDocs"]) | set(p["mentionDocs"]), key=lambda i: d.docs.get(i, {}).get("date") or "9999")
    return {**person_brief(d, p), "roles": p.get("roles", [])[:8], "sent": len(p.get("sent", [])),
            "received": len(p.get("received", [])), "first_doc": docs[0] if docs else None, "last_doc": docs[-1] if docs else None,
            "top_contacts": contacts, "public_background": bio, "other_matches": [person_brief(d, x) for x in others]}


def cmd_org(d, a):
    o, others = find_org(d, a.name)
    if not o:
        return {"error": f"no organization matching {a.name!r}"}
    ppl = sorted((d.people[i] for i in o.get("people", []) if i in d.people), key=lambda p: -len(p["headerDocs"]))
    enr = d.get("orgs_enriched").get("orgs", {}).get(o["id"])
    return {"id": o["id"], "name": o["name"], "category": o.get("category"), "domains": o.get("domains", []),
            "url": url_org(d, o["id"]), "documents": len(o["docs"]), "described_as": o.get("descriptions", [])[:5],
            "people": [person_brief(d, p) for p in ppl[:20]],
            "background": {k: enr[k] for k in ("summary", "website", "type", "hq", "founded") if enr and k in enr} or None,
            "other_matches": [{"id": x["id"], "name": x["name"]} for x in others]}


def cmd_between(d, a):
    pa, pb = find_person(d, a.a)[0], find_person(d, a.b)[0]
    if not pa or not pb:
        return {"error": "person not found: " + (a.a if not pa else a.b)}
    edge = next((e for e in d.get("entities")["edges"] if {e["a"], e["b"]} == {pa["id"], pb["id"]}), None)
    header = edge["docs"] if edge else []
    both = sorted((set(pa["headerDocs"]) | set(pa["mentionDocs"])) & (set(pb["headerDocs"]) | set(pb["mentionDocs"])))
    return {"a": person_brief(d, pa), "b": person_brief(d, pb), "url": url_between(pa["id"], pb["id"]),
            "on_same_header": [doc_brief(d, d.docs[i]) for i in header if i in d.docs],
            "named_together": [doc_brief(d, d.docs[i]) for i in both if i in d.docs and i not in header],
            "note": "Being on the same header is co-presence, not proof of a relationship."}


def cmd_findings(d, a):
    fs = d.get("findings")["findings"]
    if a.url:
        fs = [f for f in fs if f.get("url") and f["url"].split("?")[0].rstrip("/") == a.url.split("?")[0].rstrip("/")]
    if a.query:
        groups = parse_query(a.query)
        fs = [f for f in fs if matches(groups, " ".join([f["claim"], f["our_analysis"], f["topic"], f["who"]]).lower())]
    return {"total": len(fs), "findings": [{"id": f["id"], "status": f["status"], "kind": f["kind"], "who": f["who"],
                                             "claim": f["claim"], "url": f"{BASE}/findings/?id={f['id']}"} for f in fs[: a.limit]]}


def cmd_resolve(d, a):
    slug_p = {v: k for k, v in d.get("slugs")["people"].items()}
    slug_o = {v: k for k, v in d.get("slugs")["orgs"].items()}
    pid = lambda s: slug_p.get(s, s)
    oid = lambda s: slug_o.get(s, s)
    out = []
    for u in a.urls:
        m = re.match(r"(?:https?://)?(?:www\.)?usaidfiles\.net(/[^?#]*)?(\?[^#]*)?", u)
        if not m:
            out.append({"url": u, "error": "not a usaidfiles.net link"})
            continue
        path = [urllib.request.unquote(x) for x in (m.group(1) or "/").strip("/").split("/") if x]
        q = urllib.parse.parse_qs((m.group(2) or "?")[1:])
        r = {"url": u}
        if len(path) == 2 and path[0] == "doc" and path[1] in d.docs:
            r.update(kind="doc", doc=doc_brief(d, d.docs[path[1]]))
        elif len(path) == 2 and path[0] in ("person", "people") and pid(path[1]) in d.people:
            r.update(kind="person", person=person_brief(d, d.people[pid(path[1])]))
        elif len(path) == 2 and path[0] in ("org", "orgs") and oid(path[1]) in d.orgs:
            o = d.orgs[oid(path[1])]
            r.update(kind="org", org={"id": o["id"], "name": o["name"], "documents": len(o["docs"])})
        elif len(path) == 3 and path[0] == "between":
            r.update(kind="between", people=[person_brief(d, d.people[pid(x)]) for x in path[1:] if pid(x) in d.people])
        elif len(path) == 3 and path[0] == "network":
            r.update(kind="network", orgs=[{"id": oid(x), "name": d.orgs[oid(x)]["name"]} for x in path[1:] if oid(x) in d.orgs])
        elif path[:1] == ["findings"] and q.get("id"):
            r.update(kind="finding", findings=cmd_findings(d, argparse.Namespace(url=None, query=None, limit=999))["findings"])
            r["findings"] = [f for f in r["findings"] if f["id"] in q["id"]]
        elif not path:
            r.update(kind="dashboard")
        else:
            r.update(kind="view", view=path[0], query={k: v[0] for k, v in q.items()})
        out.append(r)
    return {"resolved": out}


KINDS = ("ui", "data", "method", "research")
VERDICTS = ("verified", "needs-source", "not-supported", "out-of-scope")


def cmd_issue(d, a):
    post = open(a.text_file, encoding="utf-8").read().strip() if a.text_file else sys.stdin.read().strip()
    review = open(a.review_file, encoding="utf-8").read().strip() if a.review_file else ""
    parts = [p.strip() for p in re.split(r"^\s*---\s*$", post, flags=re.M) if p.strip()]
    quote = "\n\n".join("\n".join("> " + line if line else ">" for line in p.splitlines()) for p in parts)
    links = sorted(set(a.link or []) | set(re.findall(r"https?://usaidfiles\.net/\S*", post)))
    y = [f"post_url: {a.post_url}", f'author: "{a.author}"']
    if a.author_name:
        y.append("author_name: " + json.dumps(a.author_name, ensure_ascii=False))
    y += [f"posted_at: {a.posted_at or ''}", f"reply_url: {a.reply_url or 'none'}"]
    y += ["links:"] + [f"  - {l}" for l in links] if links else ["links: []"]
    y.append(f"media: {a.media or 'none'}")
    body = "```yaml\n" + "\n".join(y) + "\n```\n\n## Post\n\n" + quote + "\n\n## Review\n\n" + (review or "_(no review)_") + "\n"
    first = re.sub(r"\s+", " ", parts[0] if parts else "").replace("#usaidfilesnet", "").strip()
    labels = ["from-x"] + ([f"kind:{a.kind}"] if a.kind else []) + [f"triage:{a.verdict}"] + (["x:replied"] if a.reply_url else [])
    return {"title": f"[X] {a.author}: {first[:60]}{'…' if len(first) > 60 else ''}", "labels": labels, "body": body}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data", default=os.environ.get("USAIDFILES_DATA"), help="local data dir instead of downloading")
    ap.add_argument("--refresh", action="store_true", help="re-download the data now")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("search"); s.add_argument("query"); s.add_argument("--person"); s.add_argument("--org"); s.add_argument("--limit", type=int, default=20)
    s = sub.add_parser("doc"); s.add_argument("id"); s.add_argument("--find"); s.add_argument("--offset", type=int, default=0); s.add_argument("--max", type=int, default=6000)
    s = sub.add_parser("quote"); s.add_argument("id"); s.add_argument("text")
    s = sub.add_parser("person"); s.add_argument("name")
    s = sub.add_parser("org"); s.add_argument("name")
    s = sub.add_parser("between"); s.add_argument("a"); s.add_argument("b")
    s = sub.add_parser("findings"); s.add_argument("query", nargs="?"); s.add_argument("--url"); s.add_argument("--limit", type=int, default=20)
    s = sub.add_parser("resolve"); s.add_argument("urls", nargs="+")
    s = sub.add_parser("issue", help="title, labels and body for the from-x issue (post text on stdin or --text-file; '---' separates thread posts)")
    s.add_argument("--post-url", required=True); s.add_argument("--author", required=True); s.add_argument("--author-name")
    s.add_argument("--posted-at"); s.add_argument("--reply-url"); s.add_argument("--link", action="append"); s.add_argument("--media")
    s.add_argument("--kind", choices=KINDS); s.add_argument("--verdict", choices=VERDICTS, required=True)
    s.add_argument("--text-file"); s.add_argument("--review-file")
    a = ap.parse_args(argv)
    d = Data(a.data, a.refresh)
    res = globals()["cmd_" + a.cmd](d, a)
    json.dump(res, sys.stdout, ensure_ascii=False, indent=1)
    print()
    return 1 if isinstance(res, dict) and "error" in res else 0


if __name__ == "__main__":
    sys.exit(main())
