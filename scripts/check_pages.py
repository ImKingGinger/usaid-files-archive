#!/usr/bin/env python3
"""Check the elm-pages build (site/dist) before it is deployed.

Every page listed in site/gen/pages.json and site/gen/views.json
(scripts/page_index.py) must exist as static HTML with its title,
description, canonical URL, Open Graph / Twitter tags, JSON-LD, the GA4 tag
and the stylesheet; document pages must contain their extracted text without
JavaScript; tags must balance; no page may link to an old hash URL (/#/…).
Also checks sitemap.xml, 404.html (the explorer's fallback: noindex, and it
must boot the app), the home page head, and that robots.txt, llms.txt and
webmcp.js are copied through unchanged. Stdlib only.

    python3 scripts/check_pages.py [site/dist]
"""
import html
import json
import re
import sys
import xml.etree.ElementTree as ET
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = "https://usaidfiles.net"
GA_ID = "G-31612W4W8F"
OG_IMAGE = SITE + "/og-image.png"
VOID_TAGS = {
    "area", "base", "br", "col", "embed", "hr", "img", "input",
    "link", "meta", "source", "track", "wbr",
}
# SVG and MathML elements may self-close ("<path ... />").
SELF_CLOSING_OK = re.compile(r"^(path|circle|rect|line|polyline|polygon|ellipse|stop|use|image|g|text|tspan)$")


def dataset_problems(label, node, out):
    """Google's Dataset rules, for every Dataset node in a JSON-LD block,
    nested ones (isPartOf) included: description (critical), license, creator."""
    if isinstance(node, list):
        for item in node:
            dataset_problems(label, item, out)
    elif isinstance(node, dict):
        if node.get("@type") == "Dataset":
            desc = node.get("description")
            if not isinstance(desc, str) or len(desc.strip()) < 50:
                out.append(f"{label}: Dataset without a description of 50+ characters")
            if not node.get("license"):
                out.append(f"{label}: Dataset without a license")
            if not node.get("creator"):
                out.append(f"{label}: Dataset without a creator")
        for value in node.values():
            dataset_problems(label, value, out)


class Page(HTMLParser):
    """Collects head tags and checks that elements balance."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack = []
        self.errors = []
        self.title = None
        self._in_title = False
        self._in_ld = False
        self.ld = []
        self.meta = {}
        self.links = []
        self.text = []
        self._skip = 0

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "title" and self.title is None:  # the head's, not an SVG tooltip
            self._in_title = True
            self.title = ""
        if tag == "meta":
            key = a.get("name") or a.get("property")
            if key:
                self.meta.setdefault(key, a.get("content", ""))
        if tag == "link":
            self.links.append(a)
        if tag == "script":
            self._skip += 1
            if a.get("type") == "application/ld+json":
                self._in_ld = True
                self.ld.append("")
        if tag not in VOID_TAGS:
            self.stack.append(tag)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in VOID_TAGS and self.stack and self.stack[-1] == tag:
            self.stack.pop()

    def handle_endtag(self, tag):
        if tag == "title":
            self._in_title = False
        if tag == "script":
            self._skip -= 1
            self._in_ld = False
        if tag in VOID_TAGS:
            return
        if tag not in self.stack:
            self.errors.append(f"unexpected </{tag}>")
            return
        while self.stack and self.stack[-1] != tag:
            self.errors.append(f"unclosed <{self.stack.pop()}>")
        if self.stack:
            self.stack.pop()

    def handle_data(self, data):
        if self._in_title:
            self.title += data
        elif self._in_ld:
            self.ld[-1] += data
        elif not self._skip:
            self.text.append(data)

    def close(self):
        super().close()
        while self.stack:
            self.errors.append(f"unclosed <{self.stack.pop()}>")


def parse(path):
    raw = path.read_text(encoding="utf-8")
    p = Page()
    p.feed(raw)
    p.close()
    return raw, p


def check_head(label, raw, p, meta, problems, analytics_by_elm=True):
    if not raw.lstrip().lower().startswith("<!doctype html>"):
        problems.append(f"{label}: missing doctype")
    if p.title != meta["title"]:
        problems.append(f"{label}: title {p.title!r} != {meta['title']!r}")
    if p.meta.get("description") != meta["description"]:
        problems.append(f"{label}: meta description differs from pages.json")
    canon = [l.get("href") for l in p.links if l.get("rel") == "canonical"]
    if canon != [meta["canonical"]]:
        problems.append(f"{label}: canonical {canon} != {meta['canonical']}")
    if p.meta.get("robots") != "index,follow":
        problems.append(f"{label}: robots is {p.meta.get('robots')!r}")
    for key, want in [
        ("og:type", meta["ogType"]),
        ("og:title", meta["title"]),
        ("og:description", meta["description"]),
        ("og:url", meta["canonical"]),
        ("og:image", OG_IMAGE),
        ("twitter:card", "summary_large_image"),
        ("twitter:title", meta["title"]),
        ("twitter:image", OG_IMAGE),
    ]:
        if p.meta.get(key) != want:
            problems.append(f"{label}: {key} is {p.meta.get(key)!r}, want {want!r}")
    lds = []
    for block in p.ld:
        try:
            lds.append(json.loads(block))
        except ValueError:
            problems.append(f"{label}: JSON-LD does not parse")
    dataset_problems(label, lds, problems)
    if meta.get("ld") is not None and meta["ld"] not in lds:
        problems.append(f"{label}: JSON-LD differs from pages.json")
    check_analytics(label, raw, problems, analytics_by_elm)
    if not any(l.get("rel") == "stylesheet" and l.get("href") == "/style.css" for l in p.links):
        problems.append(f"{label}: stylesheet is not /style.css")
    for err in p.errors[:3]:
        problems.append(f"{label}: {err}")


def check_analytics(label, raw, problems, by_elm):
    if f"googletagmanager.com/gtag/js?id={GA_ID}" not in raw:
        problems.append(f"{label}: missing gtag.js")
    if by_elm:
        # Elm reports the page view (pageView port), so gtag's own is off.
        if not re.search(r"gtag\('config', '" + GA_ID + r"', \{ send_page_view: false \}\)", raw):
            problems.append(f"{label}: gtag config should set send_page_view: false")
    elif f"gtag('config', '{GA_ID}')" not in raw:
        problems.append(f"{label}: gtag config call missing")


def org_pair_paths():
    """network/<slug>/<slug>/ for every two orgs named in one document or whose
    people emailed each other (by primary org), recomputed from the data."""
    data = ROOT / "site" / "public" / "data"
    docs = json.loads((data / "docs.json").read_text(encoding="utf-8"))
    ents = json.loads((data / "entities.json").read_text(encoding="utf-8"))
    slugs = json.loads((data / "slugs.json").read_text(encoding="utf-8"))["orgs"]
    orgs = {o["id"] for o in ents.get("orgs") or []}
    people = {p["id"]: p for p in ents.get("people") or []}
    pairs = set()
    for d in docs:
        ids = sorted(set(o for o in d.get("orgs") or [] if o in orgs))
        pairs |= {(a, b) for i, a in enumerate(ids) for b in ids[i + 1:]}
    for e in ents.get("edges") or []:
        oa, ob = [((people.get(x) or {}).get("orgs") or [None])[0] for x in (e["a"], e["b"])]
        if oa and ob and oa != ob and oa in orgs and ob in orgs:
            pairs.add((oa, ob))
    return {"network/" + "/".join(sorted(slugs.get(x, x) for x in xy)) for xy in pairs}


def main():
    dist = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "site" / "dist"
    pages = json.loads((ROOT / "site" / "gen" / "pages.json").read_text(encoding="utf-8"))
    views = json.loads((ROOT / "site" / "gen" / "views.json").read_text(encoding="utf-8"))
    explorer = [m for key, m in views.items() if key != "404"]
    texts = json.loads((ROOT / "site" / "public" / "data" / "texts.json").read_text(encoding="utf-8"))
    problems = []

    def page_file(meta):
        return dist / meta["path"].strip("/") / "index.html"

    # every org pair in the data is pre-rendered, named by slug in slug order
    expected_pairs = org_pair_paths()
    got_pairs = {k for k in views if k.startswith("network/")}
    for k in sorted(expected_pairs - got_pairs)[:10]:
        problems.append(f"/{k}/: org pair not pre-rendered")
    for k in sorted(got_pairs - expected_pairs)[:10]:
        problems.append(f"/{k}/: pre-rendered org pair not in the data")
    for k in views:
        if ":" in k or "%" in k:
            problems.append(f"/{k}/: explorer path is not path-safe")

    every = [("doc", m) for m in pages["docs"]] + [("person", m) for m in pages["people"]] + \
        [("org", m) for m in pages["orgs"]] + [("index", pages["index"])]
    for kind, meta in every + [("explorer", m) for m in explorer]:
        f = page_file(meta)
        if not f.is_file():
            problems.append(f"{meta['path']}: not built")
            continue
        raw, p = parse(f)
        check_head(meta["path"], raw, p, meta, problems)
        if 'href="/#/' in raw:
            problems.append(f"{meta['path']}: links to an old hash URL (/#/…)")
        body = " ".join(p.text)
        if kind == "doc":
            text = texts.get(meta["id"]) or ""
            sample = text.strip()[:80].strip()
            if sample and sample not in body:
                problems.append(f"{meta['path']}: extracted text is not in the HTML")
            if "Official file at" not in body and "OFFICIAL FILE AT" not in body:
                problems.append(f"{meta['path']}: no link to the official file")
        elif kind in ("person", "org"):
            name = html.unescape(meta["title"]).rsplit(" · ", 1)[0]
            if kind == "org" and name not in body:
                problems.append(f"{meta['path']}: org name not in the HTML")
            if 'href="/people/"' not in raw:
                problems.append(f"{meta['path']}: no link into the explorer")
        elif kind == "explorer":
            # a light page: the explorer's frame (tabs), filled in by the browser
            if 'id="tabs"' not in raw or "<noscript" not in raw or "__ELM_PAGES_BYTES_DATA__" not in raw:
                problems.append(f"{meta['path']}: not an explorer page (tabs, <noscript>, page data)")
        else:
            for anchor in ('id="documents"', 'id="people"', 'id="organizations"'):
                if anchor not in raw:
                    problems.append(f"/docs/: missing {anchor}")
            for _kind, m in every[:-1]:
                if f'href="{m["path"]}"' not in raw:
                    problems.append(f"/docs/: no link to {m['path']}")
                    break
        if len(problems) > 40:
            break

    # home page
    raw, p = parse(dist / "index.html")
    if [l.get("href") for l in p.links if l.get("rel") == "canonical"] != [SITE + "/"]:
        problems.append("/: canonical")
    if not any(json.loads(b).get("@type") == "Dataset" for b in p.ld):
        problems.append("/: Dataset JSON-LD missing")
    for b in p.ld:
        dataset_problems("/", json.loads(b), problems)
    if p.meta.get("og:image") != OG_IMAGE:
        problems.append("/: og:image")
    if "<noscript" not in raw or 'href="/docs/"' not in raw:
        problems.append("/: <noscript> link to /docs/ missing")
    check_analytics("/", raw, problems, True)

    if 'href="/#/' in raw:
        problems.append("/: links to an old hash URL (/#/…)")

    # 404: GitHub Pages' fallback for every path without a file. It is the
    # explorer's /404/ page, so it boots the app at whatever URL was asked for.
    raw, p = parse(dist / "404.html")
    if p.meta.get("robots") != "noindex":
        problems.append("404.html: should be noindex")
    if not p.title:
        problems.append("404.html: no title")
    if [l for l in p.links if l.get("rel") == "canonical"]:
        problems.append("404.html: has a canonical link")
    check_analytics("404.html", raw, problems, True)
    if "__ELM_PAGES_BYTES_DATA__" not in raw or 'type="module"' not in raw or 'id="tabs"' not in raw:
        problems.append("404.html: does not boot the explorer (page data, app script, tabs)")
    for err in p.errors[:3]:
        problems.append(f"404.html: {err}")
    if (dist / "404").exists():
        problems.append("dist/404/: should have been moved to 404.html (site/build.sh)")

    # files copied through untouched
    for name in ("robots.txt", "llms.txt", "webmcp.js", "style.css", "og-image.png"):
        src = ROOT / "site" / "public" / name
        if not (dist / name).is_file() or (dist / name).read_bytes() != src.read_bytes():
            problems.append(f"{name}: not copied to dist unchanged")

    # sitemap
    expected = [SITE + "/", SITE + "/llms.txt", pages["index"]["canonical"]] + \
        [m["canonical"] for m in pages["docs"] + pages["people"] + pages["orgs"] + explorer]
    try:
        tree = ET.parse(dist / "sitemap.xml")
        ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
        locs = [el.text or "" for el in tree.getroot().findall("sm:url/sm:loc", ns)]
        lastmods = [el.text or "" for el in tree.getroot().findall("sm:url/sm:lastmod", ns)]
        if locs != expected:
            problems.append(f"sitemap.xml: {len(locs)} urls, expected {len(expected)}")
        if len(lastmods) != len(locs) or not all(re.fullmatch(r"\d{4}-\d{2}-\d{2}", x) for x in lastmods):
            problems.append("sitemap.xml: bad or missing lastmod")
        if SITE + "/404.html" in locs:
            problems.append("sitemap.xml: lists 404.html")
        for loc in locs[3:]:
            if not (dist / loc[len(SITE):].strip("/") / "index.html").is_file():
                problems.append(f"sitemap.xml: {loc} has no page")
                break
        if any("#" in loc for loc in locs):
            problems.append("sitemap.xml: a URL with a fragment")
    except (ET.ParseError, OSError) as exc:
        problems.append(f"sitemap.xml: {exc}")

    n = len(every) + len(explorer)
    if problems:
        print(f"check_pages: {len(problems)} problem(s) in {n} pages", file=sys.stderr)
        for msg in problems[:40]:
            print("  " + msg, file=sys.stderr)
        return 1
    print(f"check_pages: ok ({len(pages['docs'])} documents, {len(pages['people'])} people, "
          f"{len(pages['orgs'])} orgs, /docs/, /, {len(explorer)} explorer pages ({len(expected_pairs)} org pairs), 404.html, "
          f"sitemap.xml {len(expected)} urls)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
