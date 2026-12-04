#!/usr/bin/env python3
"""Money-data checks for site/public/data/enriched/orgs.json.

Run after `python3 -I scripts/enrich_orgs.py --offline`:
    python3 -I scripts/check_orgs.py
Exits non-zero and lists every failed check. Deliberately does not import
enrich_orgs.py, so a bug there cannot hide itself here.
"""
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = Path(os.environ.get("USAID_DATA_DIR") or ROOT / "site" / "public" / "data")
doc = json.loads((DATA / "enriched" / "orgs.json").read_text())
orgs = doc["orgs"]

FAILS = []


def check(cond, msg):
    if not cond:
        FAILS.append(msg)


GRANT_KINDS = {"Federal grant/contract", "Foundation grant", "Foreign government", "Corporate", "Individual donor",
               "Donor-advised fund (donor not disclosed)", "Dark money (501c4 / LLC)", "Unknown"}
NON_GRANT_KINDS = {"Owner / parent (not a grant)", "Endowment / founder", "Debt / investment"}
KINDS = GRANT_KINDS | NON_GRANT_KINDS
# a US federal agency whose awards USAspending already counts in federal_awards
FED_AGENCY = re.compile(r"\busaid\b|agency for international development|department of state|state department|"
                        r"state dept|u\.?s\.? government|federal government|department of (defense|energy|homeland|"
                        r"health)|\bcisa\b|cybersecurity|\bfema\b|national institutes of health", re.I)
NOT_AGENCY = re.compile(r"sub-?award|pass-through|paycheck protection|national endowment for democracy|\bned\b| via |"
                        r"^\s*non-|^\s*other \(non", re.I)
DAF_NAMES = re.compile(r"fidelity|vanguard charitable|schwab|dafgiving|silicon valley community foundation|"
                       r"national philanthropic trust|donor advised charitable giving", re.I)


def funders(oid):
    return orgs[oid]["funders"]


def by_id(oid, fid):
    return [f for f in funders(oid) if f.get("funder_id") == fid]


def counted_sum(oid, pred=lambda f: True):
    """What a UI adding up count_in_totals rows would show."""
    return sum(f.get("amount_usd") or 0 for f in funders(oid) if f.get("count_in_totals") and pred(f))


# ---------------------------------------------------------------- every org
for oid, r in orgs.items():
    fa = r.get("federal_awards")
    ids = [f.get("funder_id") for f in r.get("funders", [])]
    check(all(ids), f"{oid}: funder without funder_id")
    check(len(ids) == len(set(ids)), f"{oid}: duplicate funder_id {sorted({i for i in ids if ids.count(i) > 1})}")
    for f in r.get("funders", []):
        tag = f"{oid}/{f.get('funder_id')}"
        v = f.get("amount_usd", "missing")
        check(v is None or (isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0),
              f"{tag}: amount_usd must be a number or null, got {v!r}")
        check(isinstance(f.get("amount_basis"), str) and f["amount_basis"], f"{tag}: amount_basis missing")
        check(f.get("kind") in KINDS, f"{tag}: unexpected kind {f.get('kind')!r}")
        check(isinstance(f.get("counted_in_federal_awards"), bool), f"{tag}: counted_in_federal_awards not a bool")
        # (1) a federal agency already in federal_awards is never a second amount
        bare = re.sub(r"\(.*\)", "", f.get("name", ""))
        has_amount = v is not None or f.get("reported_amount_usd") is not None or bool(re.search(r"\d", f.get("amount") or ""))
        if (fa and (fa.get("total") or 0) > 0 and FED_AGENCY.search(bare) and not NOT_AGENCY.search(bare)
                and has_amount and not re.match(r"\s*undisclosed", f.get("amount") or "", re.I)):
            check(f.get("counted_in_federal_awards") and f.get("amount_usd") is None and not f.get("count_in_totals"),
                  f"{tag}: federal agency counted twice (funder row {f.get('amount')!r} on top of federal_awards)")
        if f.get("counted_in_federal_awards"):
            check(f.get("amount_usd") is None and f.get("amount_note"), f"{tag}: counted_in_federal_awards row needs null "
                                                                    "amount_usd and an amount_note")
        # (2) endowments, owners and debt are never counted as grants
        if f.get("kind") in NON_GRANT_KINDS:
            check(not f.get("count_in_totals"), f"{tag}: {f['kind']} row is counted as funding")
        check(f.get("count_in_totals") == (f.get("amount_usd") is not None and not f.get("counted_in_federal_awards")
                                           and f.get("kind") not in NON_GRANT_KINDS),
              f"{tag}: count_in_totals inconsistent")
        # (4) DAF sponsors are not dark money; dark money needs a source
        if DAF_NAMES.search(re.sub(r"\(.*\)", "", f.get("name", ""))):
            check(f.get("kind") == "Donor-advised fund (donor not disclosed)", f"{tag}: DAF sponsor labelled {f.get('kind')!r}")
        if f.get("kind", "").startswith("Dark money"):
            check(f.get("kind_source"), f"{tag}: dark-money label without kind_source")
        if "LittleSis" in (f.get("amount") or "") and f.get("kind") == "Individual donor" and (f.get("amount_usd") or 0) >= 1e6:
            check(f.get("confidence") == "low", f"{tag}: large LittleSis individual gift not flagged")
    # (7) federal totals
    if fa:
        t, u, s, o = (fa.get(k) for k in ("total", "usaid_total", "state_total", "other_total"))
        check("other_total" in fa, f"{oid}: federal_awards.other_total missing")
        if t is not None:
            check(abs((u or 0) + (s or 0) + (o or 0) - t) < 1, f"{oid}: usaid+state+other != total")
            check(t + 1 >= (u or 0) + (s or 0), f"{oid}: total smaller than usaid+state (total must be all agencies)")
        check(r.get("federal_awards_scope") in ("self", "parent"), f"{oid}: federal_awards_scope missing")
    # (6) each 990 row names its filer
    for fin in r.get("financials", []):
        check(isinstance(fin.get("entity"), dict) and fin["entity"].get("ein"), f"{oid}: financial row {fin.get('year')} "
                                                                                 "has no entity")
    # (8) leaders
    for l in r.get("leaders", []):
        check(all(k in l for k in ("name", "role", "source")) and isinstance(l.get("board"), bool),
              f"{oid}: leader entry missing name/role/source/board: {l}")

# ----------------------------------------------------------- known cases
iu = by_id("internews", "usaid")
check(len(iu) == 1, "internews: USAID must be one row")
check(counted_sum("internews", lambda f: f.get("funder_id") == "usaid") == 0,
      "internews: USAID funder row adds to the USAspending total")
check(any(m.get("reported_amount_usd") == 472.6e6 for r in iu[:1] for m in r.get("merged", [])),
      "internews: InfluenceWatch $472.6M kept as context")
for oid in ("chemonics", "dai"):
    check(counted_sum(oid, lambda f: f.get("funder_id") == "usaid") == 0, f"{oid}: USAID counted twice")

g = {f["name"]: f for f in funders("gates")}
for n in ("Bill Gates and Melinda French Gates", "Warren Buffett"):
    check(g.get(n, {}).get("kind") == "Endowment / founder" and not g[n].get("count_in_totals"), f"gates: {n} not an endowment")
check(counted_sum("gates") < 1e9, "gates: still shows a billion-dollar 'funder'")
soros = [f for f in funders("osf") if f["name"] == "George Soros"]
check(soros and soros[0]["kind"] == "Endowment / founder", "osf: George Soros not an endowment")
kn = [f for f in funders("knight") if "Knight" in f["name"]]
check(kn and kn[0]["kind"] == "Endowment / founder", "knight: founders not an endowment")
tg = funders("telegram")
check(all(f["kind"] in NON_GRANT_KINDS for f in tg), "telegram: bonds / owner counted as grants")
check(sum(1 for f in tg if f["kind"] == "Debt / investment") >= 3, "telegram: bond rows not Debt / investment")
check(not any(f["name"] == "Silver Oak Lending LLC" and f["kind"] != "Debt / investment" for f in funders("chemonics")),
      "chemonics: line of credit not Debt / investment")

for fid in ("bohemian-foundation", "craig-newmark-philanthropies", "ned", "argosy-foundation", "catena-foundation"):
    rows = by_id("gdi", fid)
    check(len(rows) == 1, f"gdi: {fid} not merged ({len(rows)} rows)")
    check(rows and len(rows[0].get("sources", [])) >= 2, f"gdi: {fid} lost a source in the merge")

shared = {e["funder_id"]: e for e in doc.get("shared_funders", [])}
for fid, names in {"gates": ("Bill & Melinda Gates Foundation", "Gates Foundation"),
                   "knight": ("Knight Foundation", "John S. and James L. Knight Foundation"),
                   "macarthur-foundation": ("MacArthur Foundation", "John D. and Catherine T. MacArthur Foundation"),
                   "microsoft": ("Microsoft", "Microsoft Corporation"),
                   "omidyar-network": ("Omidyar Network", "Omidyar Network Fund, Inc.")}.items():
    seen = {f["name"] for r in orgs.values() for f in r["funders"] if f.get("funder_id") == fid}
    seen |= {m["name"] for r in orgs.values() for f in r["funders"] if f.get("funder_id") == fid for m in f.get("merged", [])}
    check(set(names) <= seen, f"funder_id {fid}: variants not unified (saw {sorted(seen)})")
    check(fid in shared, f"shared_funders: {fid} missing")
check(len(by_id("ifcn", "ned")) == 1, "ifcn: NED / 'NED (NED)' not merged")

for oid, n in (("gdi", "Fidelity Investments Charitable Gift Fund"), ("gdi", "Vanguard Charitable"),
               ("internews", "Silicon Valley Community Foundation"), ("rand", "DAFgiving360 (Schwab)")):
    rows = [f for f in funders(oid) if f["name"] == n]
    check(rows and rows[0]["kind"] == "Donor-advised fund (donor not disclosed)", f"{oid}: {n} not a DAF")

for oid in ("dfrlab", "asd"):
    check(orgs[oid].get("federal_awards_scope") == "parent", f"{oid}: federal_awards_scope != parent")
check(orgs["dfrlab"].get("parent_org") == "atlanticcouncil", "dfrlab: parent_org != atlanticcouncil")
check(orgs["atlanticcouncil"].get("federal_awards_scope") == "self", "atlanticcouncil: scope != self")

gdi_fin = orgs["gdi"]["financials"]
check(gdi_fin and all((r.get("entity") or {}).get("ein") == "85-2450338" and "Disinformation Index" in (r.get("entity") or {}).get("name", "")
                      for r in gdi_fin), "gdi: 990 rows do not name Disinformation Index Inc (EIN 85-2450338)")

check(not any(f["name"] == "Edwin M Lee" for f in funders("twitter")), "twitter: Edwin M Lee LittleSis row still a funder")
check(not any("littlesis.org" in (f.get("source") or "") for oid in ("gates", "knight", "osf") for f in funders(oid)),
      "philanthropies: reversed LittleSis grant rows still listed as funders")

il = doc.get("interlocks") or []
check(isinstance(il, list) and il, "interlocks missing")
for i in il:
    check(len({o["id"] for o in i["orgs"]}) >= 2 and all(o.get("source") for o in i["orgs"]),
          f"interlock {i.get('name')}: needs 2+ orgs, each sourced")
check(any(i["name"] == "William J. Hybl" for i in il), "interlocks: Hybl (IFES + IRI boards) missing")

if FAILS:
    print(f"{len(FAILS)} check(s) failed:")
    for m in FAILS:
        print("  FAIL", m)
    sys.exit(1)
n_f = sum(len(r["funders"]) for r in orgs.values())
print(f"ok: {len(orgs)} orgs, {n_f} funder rows, {len(doc.get('shared_funders', []))} shared funder_ids, "
      f"{len(il)} interlocks")
