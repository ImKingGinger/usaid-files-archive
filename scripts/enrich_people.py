#!/usr/bin/env python3
"""Build site/public/data/enriched/people.json.

Re-runnable. Inputs:
  site/public/data/entities.json        people extracted from the USAID records
  site/public/data/docs.json            for official document URLs
  scripts/enrich_people_manual.json     hand-researched public professional facts
                                        {"people": {"<exact entities.json name>": {...entry...}}}

Every person in entities.json gets an entry. People in the manual file get the
researched entry (missing keys filled with defaults). Everyone else gets a minimal
entry with "public_figure": false, built only from what the documents themselves say
(titles quoted in entities.json `roles`, organisation ids), citing the official
usaid.gov file the title came from. No web research is done for them.

Privacy scope: public professional information only (positions, official bios,
appointments, published work, professional statements). Nothing private.
"""
import datetime
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "site", "public", "data")
MANUAL = os.path.join(ROOT, "scripts", "enrich_people_manual.json")
OUT = os.path.join(DATA, "enriched", "people.json")

KEYS = ["summary", "public_figure", "current", "positions", "affiliations",
        "links", "sources", "confidence_notes"]

# Short display names for the org ids used in entities.json.
def org_names(entities):
    return {o["id"]: o["name"] for o in entities.get("orgs", [])}


def doc_count(p):
    return len(set(p["headerDocs"]) | set(p["mentionDocs"]))


def minimal_entry(p, orgs, docs):
    n = doc_count(p)
    org_list = [orgs.get(o, o) for o in p["orgs"]]
    titles = [r["title"] for r in p["roles"]][:2]
    parts = []
    if titles:
        parts.append("Described in the USAID records as " +
                     "; ".join('"%s"' % t for t in titles) +
                     (" (%s)" % ", ".join(org_list) if org_list else "") + ".")
    elif org_list:
        parts.append("Appears in the USAID records in connection with %s." % ", ".join(org_list))
    else:
        parts.append("Appears in the USAID records.")
    parts.append("Named in %d document%s." % (n, "" if n == 1 else "s"))
    sources = []
    seen = set()
    for r in p["roles"][:2]:
        d = docs.get(r["doc"])
        if d and d.get("sourceUrl") and d["sourceUrl"] not in seen:
            seen.add(d["sourceUrl"])
            sources.append({"label": "USAID record: %s" % (d.get("title") or d["id"]),
                            "url": d["sourceUrl"]})
    return {
        "summary": " ".join(parts),
        "public_figure": False,
        "current": None,
        "positions": [],
        "affiliations": [],
        "links": [],
        "sources": sources,
        "confidence_notes": "Not researched: no public profile, or junior/private individual. "
                            "Summary is taken only from titles the documents themselves "
                            "contain (machine-extracted; may include OCR noise).",
    }


# Sources not accepted for any claim: data brokers / contact scrapers, content
# scrapers and partisan or advocacy aggregators. Claims citing only these are dropped.
BLOCKED_DOMAINS = {
    "rocketreach.co", "zoominfo.com", "contactout.com", "signalhire.com", "me.sh",
    "crunchbase.com", "theorg.com", "linkedin.com", "insidebidensbasement.org",
    "obafemimartins9.com", "mintpressnews.com", "reclaimthenet.org",
    "newsovereignist.org", "scheerpost.com",
}


def domain(url):
    d = (url or "").split("://", 1)[-1].split("/", 1)[0].lower()
    return d[4:] if d.startswith("www.") else d


def blocked(url):
    d = domain(url)
    return any(d == b or d.endswith("." + b) for b in BLOCKED_DOMAINS)


def normalise(name, e):
    e = dict(e)
    dropped = 0
    for k, field in (("positions", "source"), ("affiliations", "source"),
                     ("links", "url"), ("sources", "url")):
        keep = [x for x in (e.get(k) or []) if not blocked(x.get(field))]
        dropped += len(e.get(k) or []) - len(keep)
        e[k] = keep
    if dropped:
        print("NOTE %s: dropped %d item(s) citing blocked domains" % (name, dropped),
              file=sys.stderr)
    out = {k: e.get(k) for k in KEYS}
    out["public_figure"] = bool(e.get("public_figure", True))
    for k in ("positions", "affiliations", "links", "sources"):
        out[k] = e.get(k) or []
    out["summary"] = e.get("summary") or ""
    out["confidence_notes"] = e.get("confidence_notes") or ""
    probs = []
    for pos in out["positions"]:
        for k in ("org", "title", "start", "end", "source"):
            pos.setdefault(k, None)
        if not pos.get("source"):
            probs.append("position without source: %r" % pos)
    for a in out["affiliations"]:
        for k in ("org", "type", "source"):
            a.setdefault(k, None)
        if not a.get("source"):
            probs.append("affiliation without source: %r" % a)
        if a.get("type") not in ("board", "fellow", "advisor", "member", "founder"):
            probs.append("bad affiliation type: %r" % a)
    for p in probs:
        print("WARN %s: %s" % (name, p), file=sys.stderr)
    return out


def main():
    entities = json.load(open(os.path.join(DATA, "entities.json")))
    docs = {d["id"]: d for d in json.load(open(os.path.join(DATA, "docs.json")))}
    orgs = org_names(entities)
    manual = {}
    if os.path.exists(MANUAL):
        manual = json.load(open(MANUAL)).get("people", {})
    names = {p["name"] for p in entities["people"]}
    for m in manual:
        if m not in names:
            print("WARN manual entry not in entities.json: %s" % m, file=sys.stderr)

    people = {}
    # most-documented first, so the file reads in priority order
    for p in sorted(entities["people"], key=lambda p: -doc_count(p)):
        if p["name"] in manual:
            people[p["name"]] = normalise(p["name"], manual[p["name"]])
        else:
            people[p["name"]] = minimal_entry(p, orgs, docs)

    out = {"generated": datetime.datetime.now(datetime.timezone.utc)
                         .replace(microsecond=0).isoformat(),
           "people": people}
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    tmp = OUT + ".tmp"
    with open(tmp, "w") as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    os.replace(tmp, OUT)
    pub = sum(1 for v in people.values() if v["public_figure"])
    print("wrote %s: %d people, %d researched, %d public figures"
          % (OUT, len(people), sum(1 for n in people if n in manual), pub))


if __name__ == "__main__":
    main()
