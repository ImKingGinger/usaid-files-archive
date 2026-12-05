#!/usr/bin/env python3
"""Write crawlable HTML for every released document, plus person and org pages.

Run after scripts/build_data.py (site/build.sh does). Reads the JSON the
explorer already publishes and writes, under site/public/:

  doc/<id>/index.html     one page per document, full extracted text
  person/<slug>/index.html  enriched people, with the documents they appear in
  org/<slug>/index.html     enriched organizations, with their documents
  docs/index.html         every document, newest first, plus people and orgs
  sitemap.xml             homepage, llms.txt, the index, and every page
  404.html                same visual shell as the other static pages

Pages link to each other with ordinary <a href>s, so a crawler that only
follows links can reach every URL from /docs/ (the homepage links there).
No JavaScript is required to read them. Google Analytics is the standard
gtag.js snippet; these pages are full loads, so the config hit is enough.
"""
import html
import json
import re
import shutil
import sys
import unicodedata
import xml.etree.ElementTree as ET
from collections import Counter
from datetime import datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parent.parent
PUBLIC = ROOT / "site" / "public"
DATA = PUBLIC / "data"

SITE = "https://usaidfiles.net"
DATASET_NAME = "The USAID Files (Batches 1–2)"
DATASET_URL = SITE + "/"
OG_IMAGE = SITE + "/og-image.png"
GA_ID = "G-31612W4W8F"
SITEMAP_LIMIT = 50000
BUILD_DAY = datetime.now(timezone.utc).date().isoformat()

# Exact snippet requested for every page. Hash-route page_view events live
# only on the Elm shell (site/public/index.html); these URLs are real loads.
GTAG = """<script async src="https://www.googletagmanager.com/gtag/js?id=G-31612W4W8F"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());
  gtag('config', 'G-31612W4W8F');
</script>
"""

VOID_TAGS = {
    "area", "base", "br", "col", "embed", "hr", "img", "input",
    "link", "meta", "source", "track", "wbr",
}
PAGE_MARK = re.compile(r"-{3,}\s*page \d+ \([^)]*\)\s*-{3,}")
WHISPER_TS = re.compile(r"\[\d\d:\d\d:\d\d(?:\.\d+)? --> \d\d:\d\d:\d\d(?:\.\d+)?\]")
SAFE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,180}$")


def esc(text):
    return html.escape("" if text is None else str(text), quote=False)


def esc_attr(text):
    return html.escape("" if text is None else str(text), quote=True)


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


def json_for_script(obj):
    raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
    return raw.replace("&", "\\u0026").replace("<", "\\u003c").replace(">", "\\u003e")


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


def header():
    return """<header class="top">
  <a class="brand" href="/"><span class="stamp">USAID//FILES</span><span class="brand-sub">research terminal</span></a>
  <a class="crawl-link" href="/docs/">All documents</a>
</header>"""


def footer():
    return """<footer class="statusbar">
  <a href="/">Explorer</a>
  <a href="/docs/">Documents</a>
  <a href="/docs/#people">People</a>
  <a href="/docs/#organizations">Organizations</a>
  <a href="/llms.txt">llms.txt</a>
  <span class="sb-grow"></span>
  <span class="sb-hint">Extracted text. Verify quotes against the official file.</span>
</footer>"""


def crumbs(parts):
    bits = []
    for i, (href, label) in enumerate(parts):
        if i:
            bits.append('<span class="sep">/</span>')
        if href:
            bits.append(f'<a href="{esc_attr(href)}">{esc(label)}</a>')
        else:
            bits.append(f'<span class="here">{esc(label)}</span>')
    return '<div class="crumbs">' + " ".join(bits) + "</div>"


def page(*, title, description, canonical, og_type, body, jsonld=None, robots="index,follow"):
    ld = ""
    if jsonld:
        ld = '<script type="application/ld+json">' + json_for_script(jsonld) + "</script>\n"
    canon = ""
    if canonical:
        canon = f'<link rel="canonical" href="{esc_attr(canonical)}">\n'
    og_url = canonical or (SITE + "/")
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{esc(title)}</title>
<meta name="description" content="{esc_attr(description)}">
{canon}<meta name="robots" content="{esc_attr(robots)}">
<meta name="theme-color" content="#07090b">
<meta property="og:type" content="{esc_attr(og_type)}">
<meta property="og:site_name" content="USAID Files Explorer">
<meta property="og:title" content="{esc_attr(title)}">
<meta property="og:description" content="{esc_attr(description)}">
<meta property="og:url" content="{esc_attr(og_url)}">
<meta property="og:image" content="{esc_attr(OG_IMAGE)}">
<meta property="og:image:type" content="image/png">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="{esc_attr(title)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="{esc_attr(title)}">
<meta name="twitter:description" content="{esc_attr(description)}">
<meta name="twitter:image" content="{esc_attr(OG_IMAGE)}">
<meta name="twitter:image:alt" content="{esc_attr(title)}">
{ld}{GTAG}<link rel="icon" href="data:,">
<link rel="stylesheet" href="/style.css">
</head>
<body>
{header()}
<main>
<div class="page static">
{body}
</div>
</main>
{footer()}
</body>
</html>
"""


def dataset_ref():
    return {"@type": "Dataset", "name": DATASET_NAME, "url": DATASET_URL}


def explorer_hash(kind, ident):
    return f"/#/{kind}/{quote(ident, safe='')}"


def http_url(url):
    return isinstance(url, str) and url.startswith(("http://", "https://"))


def link_list(items):
    """items: (href, label) or (href, label, extra_html)."""
    if not items:
        return ""
    lis = []
    for item in items:
        href, label = item[0], item[1]
        extra = item[2] if len(item) > 2 else ""
        if http_url(href) or (isinstance(href, str) and href.startswith("/")):
            inner = f'<a href="{esc_attr(href)}">{esc(label)}</a>'
            if href.startswith("http"):
                inner = f'<a href="{esc_attr(href)}" rel="noopener noreferrer">{esc(label)}</a>'
        else:
            inner = esc(label)
        lis.append(f"<li>{inner}{extra}</li>")
    return '<ul class="lookups">' + "".join(lis) + "</ul>"


def panel(code, title, body):
    if not body:
        return ""
    return (
        '<div class="pnl"><div class="pnl-h">'
        f'<span class="pnl-code">{esc(code)}</span><h3>{esc(title)}</h3>'
        f'</div><div class="pnl-b">{body}</div></div>'
    )


def doc_table(docs, role_of=None):
    if not docs:
        return '<p class="empty">No documents in the archive are linked to this page.</p>'
    role_th = "<th>In the file</th>" if role_of else ""
    rows = []
    for d in docs:
        role_td = f"<td>{role_of(d['id'])}</td>" if role_of else ""
        rows.append(
            "<tr>"
            f'<td class="date">{esc(d["date"] or "—")}</td>'
            f"<td>{esc(d['type'])}</td>"
            f'<td class="ttl"><a class="title" href="/doc/{esc_attr(d["id"])}/">{esc(d["title"])}</a>'
            f'<div class="snippet">{esc(d["id"])}</div></td>'
            f"{role_td}"
            f'<td class="n">{int(d["pages"])}</td>'
            "</tr>"
        )
    return (
        '<div class="tw"><table class="t docs"><thead><tr>'
        f"<th>Date</th><th>Type</th><th>Title</th>{role_th}<th class=\"n\">Pages</th>"
        "</tr></thead><tbody>"
        + "".join(rows)
        + "</tbody></table></div>"
    )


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


def role_badges(doc_id, person):
    if not person:
        return ""
    sent = set(person.get("sent") or [])
    received = set(person.get("received") or [])
    bits = []
    if doc_id in sent:
        bits.append('<span class="badge badge-sent">sent</span>')
    if doc_id in received:
        bits.append('<span class="badge badge-received">received</span>')
    if not bits:
        bits.append('<span class="badge badge-named">named</span>')
    return " ".join(bits)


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


def machine_note(method):
    m = (method or "").lower()
    if "ocr" in m or m == "whisper":
        return f"Text via {method}: expect recognition errors, and check the original before quoting."
    if m == "missing_original":
        return "The original file could not be retrieved, so there is no extracted text."
    return ""


def person_chip(pid, ctx):
    person = ctx["people_by_id"].get(pid)
    name = person["name"] if person else pid
    slug = ctx["pid_to_slug"].get(pid)
    href = f"/person/{slug}/" if slug else explorer_hash("person", pid)
    return f'<a class="chip" href="{esc_attr(href)}">{esc(name)}</a>'


def org_chip(oid, ctx):
    org = ctx["orgs_by_id"].get(oid)
    name = org["name"] if org else oid
    slug = ctx["oid_to_slug"].get(oid)
    href = f"/org/{slug}/" if slug else explorer_hash("org", oid)
    return f'<a class="chip" href="{esc_attr(href)}">{esc(name)}</a>'


def sorted_ids(ids, label_of):
    return sorted(ids, key=lambda i: (label_of(i).lower(), i))


def render_document(doc, ctx):
    people_by_id = ctx["people_by_id"]
    orgs_by_id = ctx["orgs_by_id"]
    title = ctx["doc_titles"][doc["id"]]
    description = ctx["doc_descs"][doc["id"]]
    canonical = f"{SITE}/doc/{doc['id']}/"

    def person_name(pid):
        person = people_by_id.get(pid)
        return person["name"] if person else pid

    def org_name(oid):
        org = orgs_by_id.get(oid)
        return org["name"] if org else oid

    from_ids = sorted_ids(doc["from"], person_name)
    from_set = set(from_ids)
    to_ids = sorted_ids([i for i in doc["to"] if i not in from_set], person_name)
    named_ids = sorted_ids(
        [i for i in doc["people"] if i not in from_set and i not in set(to_ids)],
        person_name,
    )
    org_ids = sorted_ids(doc["orgs"], org_name)

    def chips(ids, fn):
        return '<div class="chips">' + " ".join(fn(i) for i in ids) + "</div>"

    def group(title, ids, fn):
        if not ids:
            return ""
        return f'<div class="group"><h4>{esc(title)}</h4>{chips(ids, fn)}</div>'

    people_body = "".join([
        group("Sent", from_ids, lambda i: person_chip(i, ctx)),
        group("Received / cc", to_ids, lambda i: person_chip(i, ctx)),
        group("Named in the text", named_ids, lambda i: person_chip(i, ctx)),
    ]) or '<p class="empty">None extracted.</p>'
    orgs_body = chips(org_ids, lambda i: org_chip(i, ctx)) if org_ids else '<p class="empty">None extracted.</p>'

    meta = []
    if doc["type"]:
        meta.append(f'<span class="ty">{esc(doc["type"])}</span>')
    meta.append(f'<span>{esc(doc["date"] or "undated")}</span>')
    if doc["dateLast"] and doc["dateLast"] != doc["date"]:
        meta.append(f'<span>thread runs to {esc(doc["dateLast"])}</span>')
    if doc["batch"] != "":
        meta.append(f'<span>Batch {esc(doc["batch"])}</span>')
    meta.append(f'<span>{int(doc["pages"])} pp</span>')
    meta.append(f'<span>{doc["words"]:,} words</span>')
    if doc["method"]:
        meta.append(f'<span>text: {esc(doc["method"])}</span>')
    if http_url(doc["sourceUrl"]):
        host = "USAID.gov" if "usaid.gov" in doc["sourceUrl"].lower() else "source"
        meta.append(
            f'<a class="source" href="{esc_attr(doc["sourceUrl"])}" rel="noopener noreferrer">'
            f'Official file at {esc(host)}</a>'
        )

    note = machine_note(doc["method"])
    note_html = f'<p class="warn">{esc(note)}</p>' if note else ""
    if doc["text"].strip():
        text_html = (
            '<p class="muted small">Full extracted text, including extraction page markers. '
            "It can differ from the official file.</p>"
            f'<pre class="doctext">{esc(doc["text"])}</pre>'
        )
    else:
        text_html = '<p class="warn">No extracted text for this document. The original file could not be retrieved.</p>'

    ld = {
        "@context": "https://schema.org",
        "@type": "DigitalDocument",
        "name": doc["title"],
        "description": description,
        "url": canonical,
        "identifier": doc["id"],
        "inLanguage": "en",
        "isAccessibleForFree": True,
        "isPartOf": dataset_ref(),
    }
    published = doc["date"] if date_pad(doc["date"]) else ""
    if published:
        ld["datePublished"] = published
    if http_url(doc["sourceUrl"]):
        ld["sameAs"] = doc["sourceUrl"]
    if doc["type"]:
        ld["genre"] = doc["type"]

    body = "\n".join([
        crumbs([("/", "Explorer"), ("/docs/", "Documents"), (None, doc["id"])]),
        '<div class="pagehead"><h1>' + esc(doc["title"]) + "</h1></div>",
        '<div class="metaline">' + "".join(meta) + "</div>",
        note_html,
        '<p><a class="btn primary" href="' + esc_attr(explorer_hash("doc", doc["id"])) + '">Open in the explorer</a></p>',
        '<div class="grid">',
        '<div class="s4 stack">',
        panel("PPL", "People", people_body),
        panel("ORGS", "Organizations", orgs_body),
        "</div>",
        '<div class="s8">',
        panel("TXT", "Full text", text_html),
        "</div>",
        "</div>",
    ])
    return page(title=title, description=description, canonical=canonical, og_type="article", body=body, jsonld=ld), canonical


def render_person(name, profile, slug, ctx):
    person = ctx["matched_people"].get(name)
    canonical = f"{SITE}/person/{slug}/"
    summary = (profile.get("summary") or "").strip()
    description = ctx["person_descs"][name]
    docs = newest_first(
        [ctx["docs_by_id"][i] for i in person_doc_ids(person) if i in ctx["docs_by_id"]]
    )
    title = f"{name} · The USAID Files"

    current = (profile.get("current") or "").strip()
    bits = []
    if current:
        bits.append(f'<div class="kv"><span class="k">Current</span><span>{esc(current)}</span></div>')
    if docs:
        dated = [d["date"] for d in docs if date_pad(d["date"])]
        span = ""
        if dated:
            span = f'{min(dated, key=date_pad)} – {max(dated, key=date_pad)}'
        bits.append(
            f'<div class="kv"><span class="k">In the files</span><span>{len(docs)} documents'
            + (f" · {esc(span)}" if span else "")
            + "</span></div>"
        )
    if person:
        org_names = []
        for oid in person.get("orgs") or []:
            org = ctx["orgs_by_id"].get(oid)
            label = org["name"] if org else oid
            slug_o = ctx["oid_to_slug"].get(oid)
            if slug_o:
                org_names.append(f'<a href="/org/{esc_attr(slug_o)}/">{esc(label)}</a>')
            else:
                org_names.append(f'<a href="{esc_attr(explorer_hash("org", oid))}">{esc(label)}</a>')
        if org_names:
            bits.append('<div class="kv"><span class="k">Orgs</span><span>' + ", ".join(org_names) + "</span></div>")

    positions = []
    for pos in profile.get("positions") or []:
        if not isinstance(pos, dict):
            continue
        label = ", ".join(p for p in (pos.get("title"), pos.get("org")) if p)
        when = span_dates(pos.get("start"), pos.get("end"))
        if label:
            positions.append(
                "<li>" + esc(label) + (f' <span class="date">{esc(when)}</span>' if when else "") + "</li>"
            )
    affiliations = []
    for aff in profile.get("affiliations") or []:
        if not isinstance(aff, dict):
            continue
        label = ", ".join(p for p in (aff.get("type"), aff.get("org")) if p)
        if label:
            affiliations.append("<li>" + esc(label) + "</li>")

    roles = []
    if person:
        for role in (person.get("roles") or [])[:6]:
            text = (role.get("title") or "").strip()
            did = role.get("doc") or ""
            if not text:
                continue
            if did in ctx["docs_by_id"]:
                roles.append(
                    f'<li>{esc(text)} <a href="/doc/{esc_attr(did)}/">{esc(did)}</a></li>'
                )
            else:
                roles.append(f"<li>{esc(text)}</li>")

    links = external_links(profile.get("links")) or external_links(profile.get("sources"))
    notes = (profile.get("confidence_notes") or "").strip()
    pid = person["id"] if person else ""
    explorer = explorer_hash("person", pid) if pid else "/#/people"

    ld = {
        "@context": "https://schema.org",
        "@type": "Person",
        "name": name,
        "description": clip(summary or name, 500),
        "url": canonical,
        "isPartOf": dataset_ref(),
    }
    same = [url for url, _label in links]
    if same:
        ld["sameAs"] = same[:8]
    if current:
        ld["jobTitle"] = current

    body_parts = [
        crumbs([("/", "Explorer"), ("/docs/#people", "People"), (None, name)]),
        f'<div class="pagehead"><h1>{esc(name)}</h1></div>',
        f'<p class="summary">{esc(summary)}</p>' if summary else "",
        '<p class="muted small">Public background, researched from outside sources. It is not text from the released files.</p>',
        "".join(bits),
        f'<p><a class="btn primary" href="{esc_attr(explorer)}">Open in the explorer</a></p>',
        f'<p class="conf">{esc(notes)}</p>' if notes else "",
        '<div class="grid"><div class="s5 stack">',
        panel("BIO", "Positions", '<ul class="roles">' + "".join(positions) + "</ul>" if positions else ""),
        panel("AFF", "Affiliations", '<ul class="roles">' + "".join(affiliations) + "</ul>" if affiliations else ""),
        panel("ROLE", "Titles in the documents", '<ul class="roles">' + "".join(roles) + "</ul>" if roles else ""),
        panel("SRC", "Sources", link_list(links) if links else ""),
        "</div><div class=\"s7 stack\">",
        panel("DOCS", f"Documents · {len(docs)}", doc_table(docs, (lambda i, p=person: role_badges(i, p)) if person else None)),
        "</div></div>",
    ]
    return page(
        title=title, description=description, canonical=canonical,
        og_type="profile", body="\n".join(p for p in body_parts if p), jsonld=ld,
    ), canonical, [d["date"] for d in docs]


def render_org(oid, profile, slug, ctx):
    org = ctx["orgs_by_id"].get(oid)
    name = org["name"] if org else oid
    canonical = f"{SITE}/org/{slug}/"
    summary = (profile.get("summary") or "").strip()
    description = ctx["org_descs"][oid]
    doc_ids = list(org.get("docs") or []) if org else []
    docs = newest_first([ctx["docs_by_id"][i] for i in doc_ids if i in ctx["docs_by_id"]])
    title = f"{name} · The USAID Files"

    facts = []
    if profile.get("type"):
        facts.append(f'<div class="kv"><span class="k">Type</span><span>{esc(profile["type"])}</span></div>')
    if org and org.get("category"):
        facts.append(f'<div class="kv"><span class="k">Category</span><span>{esc(org["category"])}</span></div>')
    if profile.get("hq"):
        facts.append(f'<div class="kv"><span class="k">HQ</span><span>{esc(profile["hq"])}</span></div>')
    if profile.get("founded"):
        facts.append(f'<div class="kv"><span class="k">Founded</span><span>{esc(profile["founded"])}</span></div>')
    if profile.get("ein"):
        facts.append(f'<div class="kv"><span class="k">EIN</span><span>{esc(profile["ein"])}</span></div>')
    website = profile.get("website") or ""
    if http_url(website):
        facts.append(
            f'<div class="kv"><span class="k">Website</span><a href="{esc_attr(website)}" rel="noopener noreferrer">{esc(website)}</a></div>'
        )
    parent = profile.get("parent_org")
    if isinstance(parent, str) and parent:
        parent_org = ctx["orgs_by_id"].get(parent)
        parent_name = parent_org["name"] if parent_org else parent
        parent_slug = ctx["oid_to_slug"].get(parent)
        if parent_slug:
            parent_html = f'<a href="/org/{esc_attr(parent_slug)}/">{esc(parent_name)}</a>'
        else:
            parent_html = f'<a href="{esc_attr(explorer_hash("org", parent))}">{esc(parent_name)}</a>'
        facts.append(f'<div class="kv"><span class="k">Parent</span>{parent_html}</div>')
    domains = (org.get("domains") or []) if org else []
    if domains:
        shown = ", ".join(esc(d) for d in domains[:12])
        more = len(domains) - 12
        if more > 0:
            shown += f" <span class=\"muted\">+{more}</span>"
        facts.append(f'<div class="kv"><span class="k">Domains</span><span>{shown}</span></div>')

    leaders = []
    for leader in profile.get("leaders") or []:
        if not isinstance(leader, dict) or not leader.get("name"):
            continue
        lname = leader["name"].strip()
        slug_p = ctx["name_to_slug"].get(lname) or ctx["norm_to_slug"].get(norm_name(lname))
        if slug_p:
            who = f'<a href="/person/{esc_attr(slug_p)}/">{esc(lname)}</a>'
        else:
            who = esc(lname)
        role = leader.get("role") or ""
        former = " (former)" if leader.get("former") else ""
        leaders.append(
            f"<li>{who}"
            + (f' <span class="muted">{esc(role)}{esc(former)}</span>' if role or former else "")
            + "</li>"
        )

    quotes = []
    if org:
        for desc in (org.get("descriptions") or [])[:3]:
            text = (desc.get("text") or "").strip()
            did = desc.get("doc") or ""
            if not text:
                continue
            cite = f' <a href="/doc/{esc_attr(did)}/">{esc(did)}</a>' if did in ctx["docs_by_id"] else ""
            quotes.append(f"<blockquote>{esc(text)}{cite}</blockquote>")

    member_links = []
    if org:
        for pid in org.get("people") or []:
            member_links.append(person_chip(pid, ctx))

    links = external_links(profile.get("links")) or external_links(profile.get("sources"))
    notes = (profile.get("confidence_notes") or "").strip()

    ld = {
        "@context": "https://schema.org",
        "@type": "Organization",
        "name": name,
        "description": clip(summary or name, 500),
        "url": canonical,
        "isPartOf": dataset_ref(),
    }
    if http_url(website):
        ld["sameAs"] = website

    body_parts = [
        crumbs([("/", "Explorer"), ("/docs/#organizations", "Organizations"), (None, name)]),
        f'<div class="pagehead"><h1>{esc(name)}</h1></div>',
        f'<p class="summary">{esc(summary)}</p>' if summary else "",
        '<p class="muted small">Public background, researched from outside sources. Awards and filings are in the explorer.</p>',
        "".join(facts),
        f'<p><a class="btn primary" href="{esc_attr(explorer_hash("org", oid))}">Open in the explorer</a></p>',
        f'<p class="conf">{esc(notes)}</p>' if notes else "",
        '<div class="grid"><div class="s5 stack">',
        panel("LEAD", "Leaders", '<ul class="plain dense">' + "".join(leaders) + "</ul>" if leaders else ""),
        panel("PPL", "People in the files", '<div class="chips">' + " ".join(member_links) + "</div>" if member_links else ""),
        panel("TXT", "How the documents describe it", "".join(quotes) if quotes else ""),
        panel("SRC", "Sources", link_list(links) if links else ""),
        "</div><div class=\"s7 stack\">",
        panel("DOCS", f"Documents · {len(docs)}", doc_table(docs)),
        "</div></div>",
    ]
    return page(
        title=title, description=description, canonical=canonical,
        og_type="profile", body="\n".join(p for p in body_parts if p), jsonld=ld,
    ), canonical, [d["date"] for d in docs]


def render_index(ctx):
    docs = ctx["docs_dated"]
    canonical = SITE + "/docs/"
    n = len(docs)
    pages = sum(d["pages"] for d in docs)
    words = sum(d["words"] for d in docs)
    description = clip(
        f"All {n} released USAID records in this archive ({pages:,} pages, {words:,} words), "
        "newest first, with the extracted text on each page. People and organizations follow.",
        300,
    )
    title = "All documents · The USAID Files"
    people = sorted(ctx["person_order"], key=lambda name: name.lower())
    orgs = sorted(ctx["org_order"], key=lambda oid: (ctx["org_label"][oid].lower(), oid))

    people_lis = []
    for name in people:
        slug = ctx["name_to_slug"][name]
        blurb = clip(ctx["profiles"][name].get("summary") or "", 160)
        people_lis.append(
            f'<li><a href="/person/{esc_attr(slug)}/">{esc(name)}</a> '
            f'<span class="muted">{esc(blurb)}</span></li>'
        )
    org_lis = []
    for oid in orgs:
        slug = ctx["oid_to_slug"][oid]
        blurb = clip(ctx["org_profiles"][oid].get("summary") or "", 160)
        org_lis.append(
            f'<li><a href="/org/{esc_attr(slug)}/">{esc(ctx["org_label"][oid])}</a> '
            f'<span class="muted">{esc(blurb)}</span></li>'
        )

    ld = {
        "@context": "https://schema.org",
        "@type": "CollectionPage",
        "name": "All documents",
        "description": description,
        "url": canonical,
        "isPartOf": dataset_ref(),
    }
    body = "\n".join([
        crumbs([("/", "Explorer"), (None, "Documents")]),
        '<div class="pagehead"><h1>All documents</h1></div>',
        f'<p class="summary">Static pages for the {n:,} internal USAID records in this archive '
        f'({pages:,} pages, {words:,} words of extracted text). Newest dated records are first; '
        "undated records are at the end of the list. Each title links to the full text.</p>",
        '<p class="pagesub"><a href="#documents">Documents</a> · <a href="#people">People</a> · '
        '<a href="#organizations">Organizations</a> · <a href="/">Interactive explorer</a></p>',
        f'<section id="documents"><h2>Documents · {n:,}</h2>',
        doc_table(docs),
        "</section>",
        f'<section id="people"><h2>People · {len(people):,}</h2>',
        '<p class="muted small">Public profiles researched for the explorer, with the documents each person appears in.</p>',
        '<ul class="plain dense">' + "".join(people_lis) + "</ul>",
        "</section>",
        f'<section id="organizations"><h2>Organizations · {len(orgs):,}</h2>',
        '<p class="muted small">Public profiles researched for the explorer, with the documents that name each organization.</p>',
        '<ul class="plain dense">' + "".join(org_lis) + "</ul>",
        "</section>",
    ])
    return page(title=title, description=description, canonical=canonical, og_type="website", body=body, jsonld=ld), canonical


def render_404():
    title = "Page not found · The USAID Files"
    description = "Nothing in the USAID Files archive is published at this address."
    body = "\n".join([
        '<div class="pagehead"><h1>Page not found</h1></div>',
        '<p class="summary">Nothing in the USAID Files archive is published at this address.</p>',
        '<p><a class="btn primary" href="/">Open the explorer</a> '
        '<a class="btn" href="/docs/">All documents</a></p>',
    ])
    return page(title=title, description=description, canonical=None, og_type="website", body=body, robots="noindex")


class Balance(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack = []
        self.errors = []

    def handle_starttag(self, tag, attrs):
        if tag not in VOID_TAGS:
            self.stack.append(tag)

    def handle_endtag(self, tag):
        if tag in VOID_TAGS:
            return
        if tag not in self.stack:
            self.errors.append(f"unexpected </{tag}>")
            return
        while self.stack and self.stack[-1] != tag:
            self.errors.append(f"unclosed <{self.stack.pop()}>")
        if self.stack:
            self.stack.pop()

    def close(self):
        super().close()
        while self.stack:
            self.errors.append(f"unclosed <{self.stack.pop()}>")


def check_page(html_text, *, canonical, noindex=False, text_sample=None, problems=None, label="page"):
    problems = problems if problems is not None else []
    if not html_text.startswith("<!DOCTYPE html>"):
        problems.append(f"{label}: missing doctype")
    if f"<title>" not in html_text or "</title>" not in html_text:
        problems.append(f"{label}: missing title")
    if 'name="description"' not in html_text:
        problems.append(f"{label}: missing meta description")
    if GA_ID not in html_text or "googletagmanager.com/gtag/js" not in html_text:
        problems.append(f"{label}: missing gtag snippet")
    if 'gtag(\'config\', \'G-31612W4W8F\')' not in html_text and 'gtag(\'config\', "G-31612W4W8F")' not in html_text:
        problems.append(f"{label}: gtag config call missing")
    if OG_IMAGE not in html_text:
        problems.append(f"{label}: missing og:image")
    if 'href="/style.css"' not in html_text:
        problems.append(f"{label}: stylesheet is not /style.css")
    if noindex:
        if 'content="noindex"' not in html_text:
            problems.append(f"{label}: 404 should be noindex")
    elif canonical:
        if f'rel="canonical" href="{esc_attr(canonical)}"' not in html_text:
            problems.append(f"{label}: canonical mismatch")
    if text_sample and esc(text_sample) not in html_text:
        problems.append(f"{label}: extracted text missing from the page")
    parser = Balance()
    try:
        parser.feed(html_text)
        parser.close()
    except Exception as exc:  # pragma: no cover - html.parser is picky only on broken markup
        problems.append(f"{label}: html parse error {exc}")
    else:
        for err in parser.errors[:5]:
            problems.append(f"{label}: {err}")
    return problems


def write_page(path, html_text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(html_text, encoding="utf-8")


def reset_tree(path):
    if path.exists():
        shutil.rmtree(path)
    path.mkdir(parents=True)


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


def main():
    raw_docs = load_json(DATA / "docs.json")
    texts = load_json(DATA / "texts.json")
    entities = load_json(DATA / "entities.json")
    people_file = load_optional(DATA / "enriched" / "people.json") or {}
    orgs_file = load_optional(DATA / "enriched" / "orgs.json") or {}
    profiles = people_file.get("people") or {}
    org_profiles = orgs_file.get("orgs") or {}
    if not isinstance(profiles, dict) or not isinstance(org_profiles, dict):
        sys.exit("prerender: enriched people.json / orgs.json are not objects")

    docs = prepare_docs(raw_docs, texts)
    docs_by_id = {d["id"]: d for d in docs}
    if len(docs_by_id) != len(docs):
        sys.exit("prerender: duplicate document ids")
    docs_dated = newest_first(docs)
    entity_people = entities.get("people") or []
    entity_orgs = entities.get("orgs") or []
    people_by_id = {p["id"]: p for p in entity_people}
    orgs_by_id = {o["id"]: o for o in entity_orgs}
    matched_people, fuzzy_people = match_people(profiles, entity_people)
    name_to_slug = assign_slugs(profiles)
    oid_to_slug = assign_slugs(org_profiles)
    pid_to_slug = {}
    for name, person in matched_people.items():
        if person:
            pid_to_slug[person["id"]] = name_to_slug[name]
    # Only auto-link a leader's name when it normalizes to exactly one profile.
    norm_counts = Counter(norm_name(name) for name in name_to_slug)
    norm_to_slug = {}
    for name, slug in name_to_slug.items():
        key = norm_name(name)
        if norm_counts[key] == 1:
            norm_to_slug[key] = slug

    person_descs = unique_strings([
        (name, clip((profiles[name].get("summary") or name), 300)) for name in profiles
    ])
    org_descs = unique_strings([
        (oid, clip((org_profiles[oid].get("summary") or (orgs_by_id.get(oid) or {}).get("name") or oid), 300))
        for oid in org_profiles
    ])
    org_label = {oid: (orgs_by_id.get(oid) or {}).get("name") or oid for oid in org_profiles}

    ctx = {
        "docs_by_id": docs_by_id,
        "docs_dated": docs_dated,
        "people_by_id": people_by_id,
        "orgs_by_id": orgs_by_id,
        "matched_people": matched_people,
        "pid_to_slug": pid_to_slug,
        "oid_to_slug": oid_to_slug,
        "name_to_slug": name_to_slug,
        "norm_to_slug": norm_to_slug,
        "doc_titles": doc_titles(docs),
        "doc_descs": doc_descriptions(docs),
        "person_descs": person_descs,
        "org_descs": org_descs,
        "profiles": profiles,
        "org_profiles": org_profiles,
        "org_label": org_label,
        "person_order": list(profiles),
        "org_order": list(org_profiles),
    }

    for tree in ("doc", "person", "org", "docs"):
        reset_tree(PUBLIC / tree)

    problems = []
    sitemap = []
    doc_urls = []

    def remember(loc, dates, extra=None):
        sitemap.append((loc, lastmod_for(dates), extra or {}))

    for doc in docs:
        html_text, canonical = render_document(doc, ctx)
        sample = doc["text"][:80] if len(doc["text"]) >= 80 else (doc["text"] if doc["text"].strip() else None)
        check_page(html_text, canonical=canonical, text_sample=sample, problems=problems, label=doc["id"])
        if len(problems) >= 12:
            break
        write_page(PUBLIC / "doc" / doc["id"] / "index.html", html_text)
        remember(canonical, [doc["date"], doc["dateLast"]])
        doc_urls.append(canonical)

    person_urls = []
    person_dates = {}
    if len(problems) < 12:
        for name in sorted(profiles, key=lambda s: s.lower()):
            html_text, canonical, dates = render_person(name, profiles[name], name_to_slug[name], ctx)
            check_page(html_text, canonical=canonical, problems=problems, label=name)
            if len(problems) >= 12:
                break
            write_page(PUBLIC / "person" / name_to_slug[name] / "index.html", html_text)
            remember(canonical, dates)
            person_urls.append(canonical)
            person_dates[name] = dates

    org_urls = []
    if len(problems) < 12:
        for oid in sorted(org_profiles, key=lambda i: (org_label[i].lower(), i)):
            html_text, canonical, dates = render_org(oid, org_profiles[oid], oid_to_slug[oid], ctx)
            check_page(html_text, canonical=canonical, problems=problems, label=oid)
            if len(problems) >= 12:
                break
            write_page(PUBLIC / "org" / oid_to_slug[oid] / "index.html", html_text)
            remember(canonical, dates)
            org_urls.append(canonical)

    index_html, index_url = render_index(ctx)
    check_page(index_html, canonical=index_url, problems=problems, label="docs index")
    for url in doc_urls + person_urls + org_urls:
        if url.replace(SITE, "") not in index_html and len(problems) < 12:
            # index uses root-relative links; the path is the part a crawler follows
            rel = url[len(SITE):]
            if f'href="{rel}"' not in index_html:
                problems.append(f"docs index: missing link to {rel}")
                break
    write_page(PUBLIC / "docs" / "index.html", index_html)

    not_found = render_404()
    check_page(not_found, canonical=None, noindex=True, problems=problems, label="404")
    write_page(PUBLIC / "404.html", not_found)

    all_doc_dates = [d["date"] for d in docs] + [d["dateLast"] for d in docs]
    entries = [
        (SITE + "/", BUILD_DAY, {"changefreq": "weekly", "priority": "1.0"}),
        (SITE + "/llms.txt", BUILD_DAY, {"changefreq": "weekly"}),
        (index_url, lastmod_for(all_doc_dates), {}),
    ]
    # Documents in the same order as the index, then people, then orgs.
    by_loc = {loc: (loc, last, extra) for loc, last, extra in sitemap}
    ordered = []
    for url in doc_urls + person_urls + org_urls:
        ordered.append(by_loc[url])
    entries.extend(ordered)
    write_sitemap(entries)
    problems.extend(check_sitemap(PUBLIC / "sitemap.xml", [loc for loc, _last, _extra in entries]))

    # A couple of pages are read back, so a bad write isn't only checked in memory.
    samples = []
    if doc_urls:
        samples.append(PUBLIC / "doc" / docs_dated[0]["id"] / "index.html")
    if person_urls:
        samples.append(PUBLIC / "person" / name_to_slug[sorted(profiles, key=str.lower)[0]] / "index.html")
    if org_urls:
        first_org = sorted(org_profiles, key=lambda i: (org_label[i].lower(), i))[0]
        samples.append(PUBLIC / "org" / oid_to_slug[first_org] / "index.html")
    samples.append(PUBLIC / "docs" / "index.html")
    samples.append(PUBLIC / "404.html")
    for sample in samples:
        disk = sample.read_text(encoding="utf-8")
        if GA_ID not in disk or "<title>" not in disk:
            problems.append(f"{sample}: wrote a page without title or analytics")

    if fuzzy_people:
        print("prerender: linked enriched names to longer or near extracted names: " + "; ".join(fuzzy_people), file=sys.stderr)
    unmatched = sorted(name for name, person in matched_people.items() if person is None)
    n_docs = len(list((PUBLIC / "doc").glob("*/index.html")))
    n_people = len(list((PUBLIC / "person").glob("*/index.html")))
    n_orgs = len(list((PUBLIC / "org").glob("*/index.html")))
    print(
        f"prerender: documents={n_docs} people={n_people} orgs={n_orgs} "
        f"index=1 not_found=1 sitemap_urls={len(entries)} unmatched_people={len(unmatched)}"
    )
    if unmatched:
        print("prerender: enriched people with no extracted person: " + "; ".join(unmatched[:20]), file=sys.stderr)
    if problems:
        print("prerender: failed checks:", file=sys.stderr)
        for msg in problems[:20]:
            print("  " + msg, file=sys.stderr)
        return 1
    if n_docs != len(docs) or n_people != len(profiles) or n_orgs != len(org_profiles):
        print("prerender: page count does not match the source data", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
