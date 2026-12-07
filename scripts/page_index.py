#!/usr/bin/env python3
"""Page metadata for the elm-pages build: slugs, titles, descriptions, JSON-LD, sitemap.

Run after scripts/analyze.py (site/build.sh does). The HTML itself is rendered
by elm-pages from the explorer's Elm views (site/app/Route/*). This script
decides which pages exist and what their head tags say, with the same rules
the old Python pre-renderer used, so URLs and metadata do not change:

  site/gen/pages.json          build-only: each page's title, description,
                               canonical URL, og:type and JSON-LD, plus the
                               /docs/ index lists. The elm-pages routes read it.
  site/gen/views.json          build-only: the explorer's other pre-rendered
                               pages (app/Route/SPLAT__.elm), keyed by path:
                               the views (/graph/, /matrix/, …), the org pairs
                               that co-occur in documents (/network/<a>/<b>/),
                               the person pairs that share a header
                               (/between/<a>/<b>/), people and orgs without a
                               profile (/people/<id>/, /orgs/<id>/), and /404/
                               (copied to 404.html by site/build.sh).
  site/public/data/slugs.json  person id / org id -> page slug. The explorer
                               uses it to link to the static pages.
  site/public/sitemap.xml      home, llms.txt, /docs/, and every page.

Enriched people (data/enriched/people.json) and orgs (orgs.json) get a page
at /person/<slug>/ and /org/<slug>/. Other people are at /people/<id>/.
Pairs are unordered; their URLs list the two ids sorted (as Types.pairHref
and Types.betweenHref do).
"""
import json
import re
import sys
import unicodedata
import xml.etree.ElementTree as ET
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBLIC = ROOT / "site" / "public"
DATA = PUBLIC / "data"
GEN = ROOT / "site" / "gen"

SITE = "https://usaidfiles.net"
DATASET_NAME = "The USAID Files (Batches 1–2)"
DATASET_URL = SITE + "/"
# Google's Dataset rich-result rules: every Dataset node, including the one
# each page names in isPartOf, needs a description (critical), a license and a
# creator. Keep this in step with the Dataset on the home page
# (site/app/Route/Index.elm).
DATASET_DESCRIPTION = (
    "Full-text, OCR'd archive of the internal USAID emails, memos, chat logs, briefings and "
    "other records released on usaid.gov in November\u2013December 2026, with the people and "
    "organizations named in them."
)
# The records are works of the U.S. government, which are not subject to copyright in the US.
DATASET_LICENSE = "https://www.usa.gov/government-works"
SITEMAP_LIMIT = 50000
BUILD_DAY = datetime.now(timezone.utc).date().isoformat()

PAGE_MARK = re.compile(r"-{3,}\s*page \d+ \([^)]*\)\s*-{3,}")
WHISPER_TS = re.compile(r"\[\d\d:\d\d:\d\d(?:\.\d+)? --> \d\d:\d\d:\d\d(?:\.\d+)?\]")
SAFE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,180}$")


def squash(text):
    """One line of prose for a meta description. The page body keeps the raw text."""
    text = PAGE_MARK.sub(" ", text or "")
    text = WHISPER_TS.sub(" ", text)
    text = text.replace("\u200b", "").replace("\ufeff", "")
    return re.sub(r"\s+", " ", text).strip()


def clip(text, limit):
    text = squash(text)
    if len(text) <= limit:
        return text
    cut = text[: limit + 1].rsplit(" ", 1)[0].rstrip(".,;:")
    if len(cut) < limit // 2:
        cut = text[:limit].rstrip(".,;:")
    return cut + "…"


def slugify(value):
    value = unicodedata.normalize("NFKD", value or "")
    value = "".join(ch for ch in value if not unicodedata.combining(ch))
    value = re.sub(r"[^a-z0-9]+", "-", value.lower()).strip("-")
    return value


def assign_slugs(keys):
    """Stable, unique URL slugs. Keys are sorted so regeneration doesn't churn."""
    used = set()
    out = {}
    for key in sorted(keys, key=lambda s: s.lower()):
        base = slugify(key) or "item"
        slug = base
        n = 2
        while slug in used:
            slug = f"{base}-{n}"
            n += 1
        used.add(slug)
        out[key] = slug
    return out


def norm_name(name):
    return re.sub(r"[^a-z0-9]+", "", (name or "").lower())


def date_pad(date):
    """YYYY-MM-DD, or YYYY-MM-00 when only the month is known, or ''."""
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", date or ""):
        return date
    if re.fullmatch(r"\d{4}-\d{2}", date or ""):
        return date + "-00"
    return ""


def newest_first(docs):
    def key(d):
        pad = date_pad(d["date"])
        if not pad:
            return (1, "", d["title"].lower(), d["id"])
        # Digit-wise 9's complement so an ascending sort is newest first,
        # while the title stays A-Z when two documents share a date.
        inv = "".join(str(9 - int(c)) if c.isdigit() else c for c in pad)
        return (0, inv, d["title"].lower(), d["id"])

    return sorted(docs, key=key)


def lastmod_for(dates):
    """Sitemap lastmod. Month-only dates use the 1st, which sitemaps require a day for."""
    best = ""
    for date in dates:
        pad = date_pad(date)
        if pad > best:
            best = pad
    if not best:
        return BUILD_DAY
    if best.endswith("-00"):
        return best[:7] + "-01"
    return best


def xml_escape(text):
    return (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace('"', "&quot;"))


def load_json(path):
    if not path.is_file():
        sys.exit(f"prerender: missing {path}. Run scripts/build_data.py first.")
    return json.loads(path.read_text(encoding="utf-8"))


def load_optional(path):
    if not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def dataset_ref():
    return {
        "@type": "Dataset",
        "name": DATASET_NAME,
        "description": DATASET_DESCRIPTION,
        "url": DATASET_URL,
        "license": DATASET_LICENSE,
        "isAccessibleForFree": True,
        "creator": {"@type": "Organization", "name": "U.S. Agency for International Development (USAID)", "url": "https://www.usaid.gov"},
        "publisher": {"@type": "Organization", "name": "The USAID Files", "url": SITE + "/"},
    }


def http_url(url):
    return isinstance(url, str) and url.startswith(("http://", "https://"))



def levenshtein_le1(a, b):
    """True when two strings differ by at most one insert, delete, or substitution."""
    if a == b:
        return True
    if abs(len(a) - len(b)) > 1:
        return False
    if len(a) > len(b):
        a, b = b, a
    i = j = skips = 0
    while i < len(a) and j < len(b):
        if a[i] == b[j]:
            i += 1
            j += 1
            continue
        skips += 1
        if skips > 1:
            return False
        if len(a) == len(b):
            i += 1
        j += 1
    return True


def match_people(profiles, entity_people):
    """Map an enriched display name to the extracted person.

    Exact name, then the same letters, then a longer extracted name that starts
    with the same words ("Amalia Prado" → "Amalia Prado Meza"), then one
    character in the surname ("Choikier" → "Chojkier"). A fuzzy candidate is
    used only when it is the only unused person that fits.
    """
    by_exact = {}
    by_norm = {}
    for person in entity_people:
        by_exact.setdefault(person["name"], []).append(person)
        by_norm.setdefault(norm_name(person["name"]), []).append(person)

    def best(cands):
        return max(cands, key=lambda p: len(p.get("headerDocs") or []) + len(p.get("mentionDocs") or []))

    def take(name, cands):
        cands = [p for p in cands if p["id"] not in used]
        if not cands:
            return False
        person = best(cands)
        matched[name] = person
        used.add(person["id"])
        return True

    used = set()
    matched = {}
    for name in profiles:
        take(name, by_exact.get(name, []))
    for name in profiles:
        if name not in matched:
            take(name, by_norm.get(norm_name(name), []))

    fuzzy = []
    for name in profiles:
        if name in matched:
            continue
        pool = [p for p in entity_people if p["id"] not in used]
        tokens = [t for t in re.split(r"\s+", name.strip()) if t]
        hits = []
        if len(tokens) >= 2:
            low = [t.lower() for t in tokens]
            for person in pool:
                pt = [t for t in person["name"].split() if t]
                plow = [t.lower() for t in pt]
                if len(plow) > len(low) and plow[:len(low)] == low:
                    hits.append(person)
                elif len(low) > len(plow) >= 2 and low[:len(plow)] == plow:
                    hits.append(person)
        if len(hits) == 1:
            if take(name, hits):
                fuzzy.append(f"{name} -> {hits[0]['name']} (longer name)")
            else:
                matched[name] = None
            continue
        hits = []
        if len(tokens) >= 2 and len(tokens[-1]) >= 6:
            first, last = tokens[0].lower(), tokens[-1].lower()
            for person in pool:
                pt = person["name"].split()
                if len(pt) < 2 or pt[0].lower() != first:
                    continue
                other = pt[-1].lower()
                if other != last and len(other) >= 6 and levenshtein_le1(last, other):
                    hits.append(person)
        if len(hits) == 1 and take(name, hits):
            fuzzy.append(f"{name} -> {hits[0]['name']} (surname)")
            continue
        matched[name] = None
    return matched, fuzzy


def person_doc_ids(person):
    if not person:
        return []
    return list(set(person.get("headerDocs") or []) | set(person.get("mentionDocs") or []))


def span_dates(start, end):
    start = start or ""
    end = end or ""
    if start and end:
        return f"{start}–{end}"
    if start:
        return f"{start}–"
    if end:
        return f"until {end}"
    return ""


def external_links(records):
    out = []
    for rec in records or []:
        if not isinstance(rec, dict):
            continue
        url = rec.get("url") or ""
        label = (rec.get("label") or url).strip()
        if http_url(url) and label:
            out.append((url, label))
    return out


def prepare_docs(raw_docs, texts):
    docs = []
    for d in raw_docs:
        doc_id = d.get("id") or ""
        if not SAFE_ID.match(doc_id) or ".." in doc_id:
            sys.exit(f"prerender: refusing unsafe document id {doc_id!r}")
        title = (d.get("title") or "").strip() or doc_id
        docs.append({
            "id": doc_id,
            "title": title,
            "type": d.get("type") or "",
            "date": d.get("date") or "",
            "dateLast": d.get("dateLast") or "",
            "batch": d.get("batch") if d.get("batch") is not None else "",
            "pages": int(d.get("pages") or 0),
            "words": int(d.get("words") or 0),
            "method": d.get("method") or "",
            "sourceUrl": d.get("sourceUrl") or "",
            "text": texts.get(doc_id) or "",
            "people": list(d.get("people") or []),
            "from": list(d.get("from") or []),
            "to": list(d.get("to") or []),
            "orgs": list(d.get("orgs") or []),
        })
    return docs


def unique_strings(pairs):
    """pairs: (key, text). If a text repeats, append the key so titles and descriptions differ."""
    texts = [text for _, text in pairs]
    counts = Counter(texts)
    out = {}
    for key, text in pairs:
        if counts[text] > 1:
            text = f"{text} [{key}]"
        out[key] = text
    return out


def doc_titles(docs):
    counts = Counter(d["title"] for d in docs)
    bases = []
    for d in docs:
        base = d["title"]
        if counts[base] > 1:
            base = f"{base} ({d['date'] or d['id']})"
        bases.append((d["id"], base))
    unique = unique_strings(bases)
    return {i: f"{unique[i]} · The USAID Files" for i in unique}


def doc_descriptions(docs):
    drafts = []
    for d in docs:
        bits = [b for b in (d["type"], d["date"]) if b]
        lead = f"{' · '.join(bits)}. {d['title']}." if bits else f"{d['title']}."
        body = squash(d["text"])
        if body:
            lead = f"{lead} {body}"
        else:
            lead = lead + " No extracted text; the original file could not be retrieved."
        drafts.append((d["id"], clip(lead, 300)))
    return unique_strings(drafts)




def write_urlset(path, entries):
    lines = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    ]
    for loc, lastmod, extra in entries:
        lines.append("  <url>")
        lines.append(f"    <loc>{xml_escape(loc)}</loc>")
        lines.append(f"    <lastmod>{xml_escape(lastmod)}</lastmod>")
        for key, value in extra.items():
            lines.append(f"    <{key}>{xml_escape(value)}</{key}>")
        lines.append("  </url>")
    lines.append("</urlset>")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_sitemap(entries):
    """One urlset, or a sitemap index if a build ever passes 50,000 URLs."""
    if len(entries) <= SITEMAP_LIMIT:
        write_urlset(PUBLIC / "sitemap.xml", entries)
        return
    parts = []
    for i in range(0, len(entries), SITEMAP_LIMIT):
        name = f"sitemap-{i // SITEMAP_LIMIT + 1}.xml"
        write_urlset(PUBLIC / name, entries[i:i + SITEMAP_LIMIT])
        parts.append(name)
    lines = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    ]
    for name in parts:
        lines.append("  <sitemap>")
        lines.append(f"    <loc>{xml_escape(SITE + '/' + name)}</loc>")
        lines.append(f"    <lastmod>{BUILD_DAY}</lastmod>")
        lines.append("  </sitemap>")
    lines.append("</sitemapindex>")
    (PUBLIC / "sitemap.xml").write_text("\n".join(lines) + "\n", encoding="utf-8")


def check_sitemap(path, expected_locs):
    problems = []
    try:
        tree = ET.parse(path)
    except ET.ParseError as exc:
        return [f"sitemap.xml: {exc}"]
    root = tree.getroot()
    ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
    locs = [el.text or "" for el in root.findall("sm:url/sm:loc", ns)]
    lastmods = [el.text or "" for el in root.findall("sm:url/sm:lastmod", ns)]
    if root.tag != "{http://www.sitemaps.org/schemas/sitemap/0.9}urlset":
        problems.append(f"sitemap.xml: unexpected root {root.tag}")
    if locs != expected_locs:
        missing = [u for u in expected_locs if u not in locs]
        extra = [u for u in locs if u not in expected_locs]
        problems.append(
            f"sitemap.xml: {len(locs)} urls, expected {len(expected_locs)}"
            f" (missing {len(missing)}, extra {len(extra)})"
        )
    if len(locs) != len(set(locs)):
        problems.append("sitemap.xml: duplicate loc")
    if len(lastmods) != len(locs):
        problems.append("sitemap.xml: a url is missing lastmod")
    for value in lastmods:
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value or ""):
            problems.append(f"sitemap.xml: bad lastmod {value!r}")
            break
    if any(not loc.startswith(SITE + "/") and loc != SITE + "/" for loc in locs):
        problems.append("sitemap.xml: a loc is off-site")
    if len(locs) > SITEMAP_LIMIT:
        problems.append("sitemap.xml: urlset exceeds 50,000 without a sitemap index")
    return problems


# The explorer's views. Titles match Explorer.pageTitle.
VIEWS = [
    ("people", "People",
     "Everyone named in the released USAID records: email senders and recipients and the people mentioned in the text, with their organizations, titles and documents."),
    ("orgs", "Organizations",
     "Every organization named in the released USAID records, by category, with its people, documents, federal awards and private funders."),
    ("graph", "Network graph",
     "Force-directed network of the people who share email headers in the released USAID records, colored by community or organization. Filter by organization or community."),
    ("matrix", "Org × org matrix",
     "Heatmap of the organizations in the released USAID records: how often each pair is named in the same document, lift over chance, and email links between their people."),
    ("timeline", "Timeline lanes",
     "Swimlanes by month across the released USAID records, by organization, person, document type or community."),
    ("flow", "Money flow",
     "Sankey of private funders to the organizations in the USAID records, and the federal prime awards (USAID, State, other agencies) they received."),
    ("findings", "Findings",
     "Claims made on X and in the news about the released USAID records, each checked against the documents: replicated, partially supported, not supported or unverifiable, plus new leads."),
    ("leads", "Leads",
     "Machine-ranked leads in the released USAID records: activity spikes, brokers between organizations, term trends and communities, each with its evidence documents."),
    ("money", "Money trail",
     "Funders shared across the organizations in the USAID records, board and leadership interlocks, and a money-trail notebook kept in your browser."),
    ("contribute", "Contribute",
     "How to add to the USAID Files explorer: post on X with #usaidfilesnet. Every tagged post is checked against the released documents and answered; research that holds up is credited on the site."),
    ("network", "Who talks to whom",
     "Which organizations corresponded in the released USAID records: every pair of organizations whose people shared email headers, and the busiest person-to-person pairs."),
]


def plural(n, word, words=None):
    return f"{n:,} {word if n == 1 else (words or word + 's')}"


def date_span(dates):
    pads = sorted(p for p in (date_pad(d) for d in dates) if p)
    if not pads:
        return ""
    lo, hi = pads[0][:7], pads[-1][:7]
    return lo if lo == hi else f"{lo} to {hi}"


def web_page(path, name, description, about=None):
    ld = {
        "@context": "https://schema.org",
        "@type": "WebPage",
        "name": name,
        "description": description,
        "url": SITE + path,
        "isPartOf": dataset_ref(),
    }
    if about:
        ld["about"] = about
    return ld


def explorer_pages(docs, docs_by_id, entities, pid_to_slug, oid_to_slug):
    """gen/views.json: {splat key: meta}, in sitemap order, then "404"."""
    people = {p["id"]: p for p in entities.get("people") or []}
    orgs = {o["id"]: o for o in entities.get("orgs") or []}
    edges = entities.get("edges") or []
    all_dates = [d["date"] for d in docs] + [d["dateLast"] for d in docs]
    out = {}

    def add(segs, title, description, ld, lastmod, og_type="website"):
        # elm-pages can't route a path with ":" and the like: orgs are named by
        # slug, so every segment here must already be path-safe
        bad = [seg for seg in segs if not SAFE_ID.match(seg)]
        if bad:
            sys.exit(f"page_index: unsafe explorer path segment {bad[0]!r} in /{'/'.join(segs)}/")
        path = "/" + "/".join(segs) + "/"
        meta = page_meta(path, f"{title} · The USAID Files", description, og_type, ld)
        meta["lastmod"] = lastmod
        out["/".join(segs)] = meta

    for key, title, desc in VIEWS:
        add([key], title, desc, web_page(f"/{key}/", title, desc), lastmod_for(all_dates))

    def org_ref(oid):
        return {"@type": "Organization", "name": orgs[oid]["name"]}

    def person_ref(pid):
        return {"@type": "Person", "name": people[pid]["name"]}

    def primary(pid):
        p = people.get(pid)
        return (p.get("orgs") or [None])[0] if p else None

    def dates_of(ids):
        out_ = []
        for i in ids:
            d = docs_by_id.get(i)
            if d:
                out_ += [d["date"], d["dateLast"]]
        return out_

    # org pairs: named together in a document, or with people who emailed
    co = {}
    for d in docs:
        ids = sorted(set(o for o in d["orgs"] if o in orgs))
        for i, a in enumerate(ids):
            for b in ids[i + 1:]:
                co.setdefault((a, b), set()).add(d["id"])
    mail = {}
    for e in edges:
        oa, ob = primary(e["a"]), primary(e["b"])
        if oa and ob and oa != ob and oa in orgs and ob in orgs:
            mail.setdefault((min(oa, ob), max(oa, ob)), []).append(e)
    def org_slug(oid):
        return oid_to_slug.get(oid, oid)

    # named in the URL by slug ("dom:ogilvy.com" is "dom-ogilvy-com"), the two
    # in slug order: the explorer's pairPath (site/src/Types.elm) builds the same
    pairs = sorted((tuple(sorted((x, y), key=org_slug)) for x, y in set(co) | set(mail)),
                   key=lambda xy: (org_slug(xy[0]), org_slug(xy[1])))
    for a, b in pairs:
        key = (min(a, b), max(a, b))
        named = co.get(key, set())
        es = mail.get(key, [])
        emails = set(i for e in es for i in e["docs"])
        na, nb = orgs[a]["name"], orgs[b]["name"]
        bits = [f"{plural(len(named), 'released USAID record')} name both {na} and {nb}"]
        if emails:
            bits.append(f"{plural(len(emails), 'email')} between their people ({plural(len(es), 'person pair')})")
        span = date_span(dates_of(named | emails))
        desc = clip("; ".join(bits) + (f", {span}" if span else "") + ". Who talked to whom, and the documents they share.", 300)
        title = f"{na} ↔ {nb}"
        sa, sb = org_slug(a), org_slug(b)
        add(["network", sa, sb], title, desc,
            web_page(f"/network/{sa}/{sb}/", title, desc, [org_ref(a), org_ref(b)]),
            lastmod_for(dates_of(named | emails)))

    # person pairs: on the same message header
    def who(pid):
        p = people[pid]
        org = orgs.get(primary(pid) or "")
        return f"{p['name']} ({org['name']})" if org else p["name"]

    for e in sorted(edges, key=lambda e: (min(e["a"], e["b"]), max(e["a"], e["b"]))):
        a, b = min(e["a"], e["b"]), max(e["a"], e["b"])
        if a not in people or b not in people or a == b:
            continue
        span = date_span(dates_of(e["docs"]))
        desc = clip(
            f"{who(a)} and {who(b)} share {plural(len(set(e['docs'])), 'message header')} in the released USAID records"
            + (f", {span}" if span else "")
            + ": the emails and documents they have in common, with quotes.", 300)
        title = f"{people[a]['name']} ↔ {people[b]['name']}"
        add(["between", a, b], title, desc,
            web_page(f"/between/{a}/{b}/", title, desc, [person_ref(a), person_ref(b)]),
            lastmod_for(dates_of(e["docs"])))

    # people and orgs without a researched profile (and so no /person/ page)
    for pid in sorted(people, key=lambda i: (people[i]["name"].lower(), i)):
        if pid in pid_to_slug:
            continue
        p = people[pid]
        ids = set(p.get("headerDocs") or []) | set(p.get("mentionDocs") or [])
        roles = sorted(p.get("roles") or [], key=lambda r: -(r.get("count") or 0))
        org = orgs.get(primary(pid) or "")
        lead = p["name"] + (f", {roles[0]['title']}" if roles else "") + (f" ({org['name']})" if org else "")
        span = date_span(dates_of(ids))
        desc = clip(f"{lead}: named in {plural(len(ids), 'released USAID record')}"
                    + (f", {span}" if span else "") + ". Contacts, documents and quotes.", 300)
        add(["people", pid], p["name"], desc,
            web_page(f"/people/{pid}/", p["name"], desc, [person_ref(pid)]), lastmod_for(dates_of(ids)), "profile")
    for oid in sorted(orgs, key=lambda i: (orgs[i]["name"].lower(), i)):
        if oid in oid_to_slug:
            continue
        o = orgs[oid]
        ids = set(o.get("docs") or [])
        span = date_span(dates_of(ids))
        desc = clip(f"{o['name']}: named in {plural(len(ids), 'released USAID record')}"
                    + (f", {span}" if span else "") + ". Its people, contacts and documents.", 300)
        add(["orgs", oid], o["name"], desc,
            web_page(f"/orgs/{oid}/", o["name"], desc, [org_ref(oid)]), lastmod_for(dates_of(ids)), "profile")

    out["404"] = {
        "path": "/404/",
        "title": "Page not found · The USAID Files",
        "description": "Nothing in the USAID Files archive is published at this address.",
        "canonical": "",
        "ogType": "website",
        "ld": None,
        "robots": "noindex",
    }
    return out


def page_meta(path, title, description, og_type, ld):
    return {
        "path": path,
        "title": title,
        "description": description,
        "canonical": SITE + path,
        "ogType": og_type,
        "ld": ld,
    }


def main():
    raw_docs = load_json(DATA / "docs.json")
    texts = load_json(DATA / "texts.json")
    entities = load_json(DATA / "entities.json")
    people_file = load_optional(DATA / "enriched" / "people.json") or {}
    orgs_file = load_optional(DATA / "enriched" / "orgs.json") or {}
    profiles = people_file.get("people") or {}
    org_profiles = orgs_file.get("orgs") or {}
    if not isinstance(profiles, dict) or not isinstance(org_profiles, dict):
        sys.exit("page_index: enriched people.json / orgs.json are not objects")

    docs = prepare_docs(raw_docs, texts)
    docs_by_id = {d["id"]: d for d in docs}
    if len(docs_by_id) != len(docs):
        sys.exit("page_index: duplicate document ids")
    docs_dated = newest_first(docs)
    entity_people = entities.get("people") or []
    entity_orgs = entities.get("orgs") or []
    orgs_by_id = {o["id"]: o for o in entity_orgs}
    matched_people, fuzzy_people = match_people(profiles, entity_people)
    name_to_slug = assign_slugs(profiles)
    oid_to_slug = assign_slugs(org_profiles)
    pid_to_slug = {}
    for name, person in matched_people.items():
        if person:
            pid_to_slug[person["id"]] = name_to_slug[name]

    titles = doc_titles(docs)
    descs = doc_descriptions(docs)
    person_descs = unique_strings([
        (name, clip((profiles[name].get("summary") or name), 300)) for name in profiles
    ])
    org_descs = unique_strings([
        (oid, clip((org_profiles[oid].get("summary") or (orgs_by_id.get(oid) or {}).get("name") or oid), 300))
        for oid in org_profiles
    ])
    org_label = {oid: (orgs_by_id.get(oid) or {}).get("name") or oid for oid in org_profiles}

    # ---- documents
    doc_pages = []
    for doc in docs:
        path = f"/doc/{doc['id']}/"
        ld = {
            "@context": "https://schema.org",
            "@type": "DigitalDocument",
            "name": doc["title"],
            "description": descs[doc["id"]],
            "url": SITE + path,
            "identifier": doc["id"],
            "inLanguage": "en",
            "isAccessibleForFree": True,
            "isPartOf": dataset_ref(),
        }
        if date_pad(doc["date"]):
            ld["datePublished"] = doc["date"]
        if http_url(doc["sourceUrl"]):
            ld["sameAs"] = doc["sourceUrl"]
        if doc["type"]:
            ld["genre"] = doc["type"]
        meta = page_meta(path, titles[doc["id"]], descs[doc["id"]], "article", ld)
        meta["id"] = doc["id"]
        meta["lastmod"] = lastmod_for([doc["date"], doc["dateLast"]])
        doc_pages.append(meta)

    # ---- people (enriched profiles), A-Z like the old pages
    person_pages = []
    for name in sorted(profiles, key=lambda s: s.lower()):
        profile = profiles[name]
        person = matched_people.get(name)
        slug = name_to_slug[name]
        path = f"/person/{slug}/"
        summary = (profile.get("summary") or "").strip()
        links = external_links(profile.get("links")) or external_links(profile.get("sources"))
        current = (profile.get("current") or "").strip()
        ld = {
            "@context": "https://schema.org",
            "@type": "Person",
            "name": name,
            "description": clip(summary or name, 500),
            "url": SITE + path,
            "isPartOf": dataset_ref(),
        }
        same = [url for url, _label in links]
        if same:
            ld["sameAs"] = same[:8]
        if current:
            ld["jobTitle"] = current
        dates = [docs_by_id[i]["date"] for i in person_doc_ids(person) if i in docs_by_id]
        meta = page_meta(path, f"{name} · The USAID Files", person_descs[name], "profile", ld)
        meta.update({"slug": slug, "name": name, "pid": person["id"] if person else None,
                     "lastmod": lastmod_for(dates)})
        person_pages.append(meta)

    # ---- organizations
    org_pages = []
    for oid in sorted(org_profiles, key=lambda i: (org_label[i].lower(), i)):
        profile = org_profiles[oid]
        org = orgs_by_id.get(oid)
        name = org["name"] if org else oid
        slug = oid_to_slug[oid]
        path = f"/org/{slug}/"
        summary = (profile.get("summary") or "").strip()
        website = profile.get("website") or ""
        ld = {
            "@context": "https://schema.org",
            "@type": "Organization",
            "name": name,
            "description": clip(summary or name, 500),
            "url": SITE + path,
            "isPartOf": dataset_ref(),
        }
        if http_url(website):
            ld["sameAs"] = website
        dates = [docs_by_id[i]["date"] for i in ((org or {}).get("docs") or []) if i in docs_by_id]
        meta = page_meta(path, f"{name} · The USAID Files", org_descs[oid], "profile", ld)
        meta.update({"slug": slug, "oid": oid, "name": name, "lastmod": lastmod_for(dates)})
        org_pages.append(meta)

    # ---- /docs/ index
    n = len(docs)
    n_pages = sum(d["pages"] for d in docs)
    n_words = sum(d["words"] for d in docs)
    index_desc = clip(
        f"All {n} released USAID records in this archive ({n_pages:,} pages, {n_words:,} words), "
        "newest first, with the extracted text on each page. People and organizations follow.",
        300,
    )
    index = page_meta("/docs/", "All documents · The USAID Files", index_desc, "website", {
        "@context": "https://schema.org",
        "@type": "CollectionPage",
        "name": "All documents",
        "description": index_desc,
        "url": SITE + "/docs/",
        "isPartOf": dataset_ref(),
    })
    index.update({
        "docCount": n,
        "pageCount": n_pages,
        "wordCount": n_words,
        "docOrder": [d["id"] for d in docs_dated],
        "people": [
            {"name": name, "slug": name_to_slug[name], "blurb": clip(profiles[name].get("summary") or "", 160)}
            for name in sorted(profiles, key=lambda s: s.lower())
        ],
        "orgs": [
            {"name": org_label[oid], "slug": oid_to_slug[oid], "blurb": clip(org_profiles[oid].get("summary") or "", 160)}
            for oid in sorted(org_profiles, key=lambda i: (org_label[i].lower(), i))
        ],
    })

    not_found = {
        "title": "Page not found · The USAID Files",
        "description": "Nothing in the USAID Files archive is published at this address.",
    }

    GEN.mkdir(parents=True, exist_ok=True)
    out = {"docs": doc_pages, "people": person_pages, "orgs": org_pages, "index": index, "notFound": not_found}
    (GEN / "pages.json").write_text(json.dumps(out, ensure_ascii=False), encoding="utf-8")
    views = explorer_pages(docs, docs_by_id, entities, pid_to_slug, oid_to_slug)
    (GEN / "views.json").write_text(json.dumps(views, ensure_ascii=False), encoding="utf-8")
    (DATA / "slugs.json").write_text(
        json.dumps({"people": pid_to_slug, "orgs": oid_to_slug}, ensure_ascii=False, sort_keys=True),
        encoding="utf-8",
    )

    # ---- sitemap: home, llms.txt, the index, then documents, people, orgs,
    # then the explorer's pages (views, pairs, people without a profile)
    all_doc_dates = [d["date"] for d in docs] + [d["dateLast"] for d in docs]
    entries = [
        (SITE + "/", BUILD_DAY, {"changefreq": "weekly", "priority": "1.0"}),
        (SITE + "/llms.txt", BUILD_DAY, {"changefreq": "weekly"}),
        (index["canonical"], lastmod_for(all_doc_dates), {}),
    ]
    for p in doc_pages + person_pages + org_pages:
        entries.append((p["canonical"], p["lastmod"], {}))
    for key, p in views.items():
        if key != "404":
            entries.append((p["canonical"], p["lastmod"], {}))
    write_sitemap(entries)
    problems = check_sitemap(PUBLIC / "sitemap.xml", [loc for loc, _last, _extra in entries])

    if fuzzy_people:
        print("page_index: linked enriched names to longer or near extracted names: " + "; ".join(fuzzy_people), file=sys.stderr)
    unmatched = sorted(name for name, person in matched_people.items() if person is None)
    print(
        f"page_index: documents={len(doc_pages)} people={len(person_pages)} orgs={len(org_pages)} "
        f"explorer={len(views) - 1} (org pairs={sum(k.startswith('network/') for k in views)}, "
        f"person pairs={sum(k.startswith('between/') for k in views)}) "
        f"sitemap_urls={len(entries)} unmatched_people={len(unmatched)}"
    )
    if unmatched:
        print("page_index: enriched people with no extracted person: " + "; ".join(unmatched[:20]), file=sys.stderr)
    if problems:
        print("page_index: failed checks:", file=sys.stderr)
        for msg in problems[:20]:
            print("  " + msg, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
