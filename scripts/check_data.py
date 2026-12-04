#!/usr/bin/env python3
"""Regression checks for the data build.

Run after `python3 scripts/build_data.py && python3 scripts/analyze.py`:
    python3 scripts/check_data.py
Exits non-zero and lists every failed check. Each check names the QA issue it guards.
"""
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = Path(os.environ.get("USAID_DATA_DIR") or ROOT / "site" / "public" / "data")
sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_data as bd  # noqa: E402

docs = {d["id"]: d for d in json.loads((DATA / "docs.json").read_text())}
ents = json.loads((DATA / "entities.json").read_text())
analysis = json.loads((DATA / "analysis.json").read_text())
texts = json.loads((DATA / "texts.json").read_text())
people = {p["id"]: p for p in ents["people"]}
by_name = {p["name"]: p for p in ents["people"]}
orgs = {o["id"]: o for o in ents["orgs"]}
try:
    enriched_orgs = json.loads((DATA / "enriched" / "orgs.json").read_text()).get("orgs") or {}
except (OSError, ValueError):
    enriched_orgs = {}

failures = []


def check(cond, msg):
    if not cond:
        failures.append(msg)


def names(ids):
    return {people[i]["name"] for i in ids if i in people}


# ---------------------------------------------------------------- 1. recipients
to132 = names(docs["batch-2-132"]["to"])
check({"Stephen Wiese", "Margot Ellis", "Erin McCarthy", "Jenna Tajchman"} <= to132,
      f"1: batch-2-132 multi-line To: list incomplete: {sorted(to132)}")
for did in ["batch-2-013", "batch-2-048", "batch-2-075", "batch-2-079", "batch-2-106", "batch-2-123", "batch-2-141",
            "batch-2-176", "batch-2-188", "batch-2-194", "publication-077", "publication-053", "publication-019"]:
    d = docs[did]
    check(d["to"] or d.get("toAddrs"), f"1: {did} has a To: line but neither to nor toAddrs")
check("irwg@usaid.gov (IR Working group)" in docs["batch-2-048"].get("toAddrs", []),
      "1: batch-2-048 mailing-list recipient not recorded in toAddrs")
check("Vera Zakem" in names(docs["batch-2-079"]["to"]), "1: batch-2-079 bare 'To: vzakem@usaid.gov' not resolved")
check("Susan Abbott" in names(docs["publication-053"]["to"]), "1: publication-053 bare To: address not resolved")
check("Daniel Stolkowski" in names(docs["publication-077"]["to"]), "1: publication-077 bare To: address not resolved")
check("Erma Hernandez" in names(docs["publication-184"]["from"]) and "Amol Shalia" in names(docs["publication-184"]["to"]),
      "1: publication-184 OCR '0:' header / OCR'd sender line not parsed")
check("Fariba Yassaee" in names(docs["publication-211"]["from"]) and "Sofia Rodriguez" in names(docs["publication-211"]["to"]),
      "1: publication-211 OCR '0:' header / OCR'd sender line not parsed")
check("Chioma Ayogu" in names(docs["publication-147"]["to"]), "1: publication-147 missing Chioma Ayogu as recipient")
check(docs["batch-2-167"]["to"], "1: batch-2-167 has no recipients")
# every email with an addressed To: line has someone or something in to/toAddrs
for did, d in docs.items():
    if d["type"] in ("Email", "Chat log") and re.search(r"(?im)^\W{0,3}(?:To|0)\s*:\s*\S*@\S*\w", texts.get(did, "")):
        check(d["to"] or d.get("toAddrs"), f"1: {did} has an addressed To: line but empty to/toAddrs")
# name extraction debris introduced by wider header parsing
for p in ents["people"]:
    n = p["name"]
    check(not re.search(r"\w\.\w|- |^(?:Hi|Well|Po)\s|^[A-Z]{2,3}\s|\s[A-Z]{2,3}$|[A-Z]{4,}", n), f"1: suspicious person name {n!r}")
    check(not any(o.startswith("dom:") and bd.norm_domain(o[4:]) in (None, "usaid.gov") for o in p["orgs"]),
          f"1: {n} affiliated with a link/notification or OCR'd usaid.gov domain: {p['orgs']}")

# ---------------------------------------------------------------- 2. titles
def titles(name):
    return [r["title"] for r in by_name[name]["roles"]] if name in by_name else []


check(all("|" not in t and "met with" not in t for t in titles("Diana Parzik")), f"2: Diana Parzik title junk: {titles('Diana Parzik')}")
check(all("Molly Dean" not in t and "·" not in t for t in titles("John O'Bryan")), f"2: John O'Bryan merged title: {titles(chr(74) + 'ohn O' + chr(39) + 'Bryan')}")
check(all("Powerpoint" not in t and " is " not in t for t in titles("Shannon Green")), f"2: Shannon Green title junk: {titles('Shannon Green')}")
bd.FIRST_NAMES.update(p["name"].split()[0] for p in ents["people"])
sus = [(p["name"], r["title"], bd.suspect_title(r["title"])) for p in ents["people"] for r in p["roles"]
       if bd.suspect_title(r["title"])]
check(not sus, f"2: {len(sus)} suspicious role titles: {sus[:5]}")

# ---------------------------------------------------------------- 3. dates
check(docs["publication-026"]["date"] == "2020-02-25", f"3: publication-026 should use its filename date, got {docs['publication-026']['date']}")
check(docs["publication-002"]["date"].startswith("2022-08"), f"3: publication-002 should be Aug 2022, got {docs['publication-002']['date']!r}")
check(docs["batch-2-020"]["date"] == "2022-08-26", "3: batch-2-020 memo 'Date:' header should beat the filename")
check(docs["batch-2-136"]["date"] == "2023-06-20", "3: batch-2-136 email send date should beat the filename (meeting date)")
check(docs["publication-123"]["date"] == "", "3: publication-123 should stay undated (its 'July 4, 2024' is a typo for 2023)")
undated = [d for d in docs.values() if not d["date"]]
check(len(undated) <= 46, f"3: undated docs went up to {len(undated)}")
for did, v in bd.DOC_DATES.items():
    check(docs[did]["date"] == v["date"] and v.get("evidence"), f"3: manual date for {did} not applied or lacks evidence")
for d in docs.values():
    check(not d["date"] or re.fullmatch(r"20[12]\d-\d\d(?:-\d\d)?", d["date"]), f"3: bad date format {d['id']}: {d['date']}")

# ---------------------------------------------------------------- 4. descriptions
with_desc = [o for o in orgs.values() if o["descriptions"]]
check(len(with_desc) >= 15, f"4: only {len(with_desc)} orgs have descriptions")
for oid in ("internews", "meta", "chemonics", "gec", "irc"):
    check(orgs.get(oid, {}).get("descriptions"), f"4: {oid} has no description")
for o in orgs.values():
    for dsc in o["descriptions"]:
        t = dsc["text"]
        check(not re.search(r"\b(?:I|we|you|great|best|front for|important)\b|@|http", t)
              and not re.search(r"\b(?:of|the|a|an|to|for|and)$", t) and len(t.split()) >= 3,
              f"4: junk description for {o['id']}: {t!r}")

# ---------------------------------------------------------------- 5. leads
leads = analysis["leads"]
for l in leads:
    if l["kind"] == "gap" and "no one from it appears on headers" in l["title"]:
        oid = l["entities"]["orgs"][0]
        rx = bd.ORG_RE.get(oid)
        on_hdr = [p["name"] for p in ents["people"] if p["headerDocs"] and (
            oid in p["orgs"] or (rx and any(rx.search(r["title"]) for r in p["roles"])))]
        check(not on_hdr, f"5: {l['id']} says nobody from {oid} is on headers, but {on_hdr[:3]} are")
check(not any(l["kind"] == "gap" and l["entities"]["orgs"][:1] in (["youtube"], ["ndi"]) for l in leads),
      "5: YouTube/NDI gap lead is back")
check(not any("$500 million" in l["title"] and "publication-003" in l["evidence_docs"] for l in leads),
      "5: MCC Nepal $500 million flagged as USAID money")
for l in leads:
    if "No award totals" in l["detail"]:
        oid = l["entities"]["orgs"][0]
        check(not (enriched_orgs.get(oid) or {}).get("federal_awards"), f"5: {l['id']} says no award totals but orgs.json has them")
    if l["kind"] == "money" and l["title"].startswith("$"):
        check(len(l["entities"]["people"]) <= 6 and len(l["entities"]["orgs"]) <= 6, f"5: {l['id']} entity list not local")

# ---------------------------------------------------------------- 6. orgs
check(orgs.get("irc", {}).get("category") == "usg" and len(orgs.get("irc", {}).get("docs", [])) >= 100,
      "6: Information Resilience Council org missing or too small")
mcc = set(orgs.get("mcc", {}).get("docs", []))
check({"publication-003", "batch-2-207"} <= mcc and "publication-007" not in mcc,
      f"6: MCC org docs wrong: {sorted(mcc)}")
ui_categories = {"usg", "big-tech", "ngo", "contractor", "academic", "foreign-gov", "multilateral", "media",
                 "philanthropy", "other"}
for o in orgs.values():
    check(o["category"] in ui_categories, f"6: {o['id']} has category {o['category']!r} the UI doesn't know")
    check(o["docs"] or o["people"] or o["id"] in enriched_orgs, f"6: {o['id']} has no docs, no people, no enrichment")
check(not any(o.startswith("dom:") and bd.norm_domain(o[4:]) in (None, "usaid.gov") or o.startswith("dom:usal")
              for o in orgs), "6: OCR'd usaid.gov or a link domain (docs.google.com, zoom.us ...) became an org")
check(len(analysis["people_metrics"]) == len(people), "shape: analysis.json is stale (people_metrics != entities.people)")

# ---------------------------------------------------------------- shapes (site/src/Data.elm decoders)
doc_keys = {"id", "batch", "title", "type", "sourceUrl", "pages", "words", "method", "people", "from", "to", "orgs", "date"}
check(all(doc_keys <= set(d) for d in docs.values()), "shape: docs.json lost a field")
check(all({"id", "name", "orgs", "headerDocs", "mentionDocs", "sent", "received", "roles"} <= set(p) for p in ents["people"]),
      "shape: entities.people lost a field")
check(all({"id", "name", "category", "domains", "docs", "people", "descriptions"} <= set(o) for o in ents["orgs"]),
      "shape: entities.orgs lost a field")
check(all({"id", "title", "detail", "score", "kind", "evidence_docs", "entities"} <= set(l) for l in leads),
      "shape: analysis.leads lost a field")

if failures:
    print(f"{len(failures)} check(s) failed:")
    for f in failures:
        print("  -", f)
    sys.exit(1)
print(f"all checks passed ({len(docs)} docs, {len(people)} people, {len(orgs)} orgs, {len(leads)} leads)")
