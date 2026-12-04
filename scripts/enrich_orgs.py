#!/usr/bin/env python3
"""Enrich the organizations in site/public/data/entities.json with public
money / governance facts and write site/public/data/enriched/orgs.json.

Automated sources (all public, no API keys):
  * USAspending.gov API   federal obligations by fiscal year (all agencies,
                          USAID, State) + largest awards, matched by UEI
  * ProPublica Nonprofit Explorer API   Form 990 revenue / expenses / assets
  * IRS e-file XML (GivingTuesday 990 data lake mirror)   Part VIII line 1e
                          "Government grants (contributions)"
  * Wikipedia REST summary + Wikidata   summary, founded, HQ, website,
                          CEO / chair / director, parent / subsidiaries
  * Senate/House LDA API (lda.gov)      lobbying spend per year

Hand-researched facts (funders, board interlocks, news ...) live in
scripts/enrich_orgs_manual.json and are merged on top (manual wins for scalar
fields; lists are concatenated and de-duplicated).

Raw API responses are cached in site/public/data/enriched/_cache/ (gitignored),
so reruns are cheap. orgs.json is rewritten after every org.

Usage:  python3 -I scripts/enrich_orgs.py [orgId ...]   (default: all orgs)
        --offline   use cache only, never hit the network
"""
import copy
import datetime
import hashlib
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "site" / "public" / "data"
OUT_DIR = DATA / "enriched"
CACHE = OUT_DIR / "_cache"
OUT = OUT_DIR / "orgs.json"
MANUAL = ROOT / "scripts" / "enrich_orgs_manual.json"

UA = "Mozilla/5.0 (compatible; public-records-research-script)"
OFFLINE = False
SLEEP = 0.6

USAID = "Agency for International Development"
STATE = "Department of State"
FY_START, FY_END = "2007-10-01", "2026-09-30"

SKIP = {"gmail", "dom:2teneo.edu", "dom:usald.gov", "dom:docs.google.com"}  # personal email, OCR misspellings, link domains

# Per-org lookup keys. ueis: USAspending recipient UEIs (searching by UEI also
# returns child recipients whose parent UEI matches). eins: ProPublica EINs
# (first = primary). wiki: English Wikipedia title. lda: LDA client names
# (case-insensitive exact match after normalisation).
CONFIG = {
    # ---- USAID implementers / NGOs ----
    "internews": dict(ueis=["MHD7RBNTAB45"], match="INTERNEWS NETWORK (UEI MHD7RBNTAB45, incl. child UEI YRYUTK5RYTS5)",
                      eins=["943027961"], wiki="Internews", lda=["Internews", "Internews Network"]),
    "irex": dict(ueis=["E7S6S8EQGTH9"], match="INTERNATIONAL RESEARCH AND EXCHANGES BOARD INC. (UEI E7S6S8EQGTH9)",
                 eins=["223087809"], wiki="IREX", lda=["IREX", "International Research & Exchanges Board"]),
    "fhi360": dict(ueis=["VRAASTY11EA3"], match="FAMILY HEALTH INTERNATIONAL (UEI VRAASTY11EA3)",
                   eins=["237413005"], wiki="FHI 360", lda=["FHI 360", "Family Health International"]),
    "ifes": dict(ueis=["WKADQBU65FC6"], match="INTERNATIONAL FOUNDATION FOR ELECTORAL SYSTEMS (UEI WKADQBU65FC6)",
                 eins=["521527835"], wiki="International Foundation for Electoral Systems",
                 lda=["International Foundation for Electoral Systems", "IFES"]),
    "ndi": dict(ueis=["GN36K2UPR245"], match="NATIONAL DEMOCRATIC INSTITUTE FOR INTERNATIONAL AFFAIRS (UEI GN36K2UPR245)",
                eins=["521338892"], wiki="National Democratic Institute",
                lda=["National Democratic Institute", "National Democratic Institute for International Affairs"]),
    "iri": dict(ueis=["V2DWM1KMJNK5"], match="INTERNATIONAL REPUBLICAN INSTITUTE (UEI V2DWM1KMJNK5)",
                eins=["521340267"], wiki="International Republican Institute", lda=["International Republican Institute"]),
    "ned": dict(ueis=["KH6TMX6EA148"], match="NATIONAL ENDOWMENT FOR DEMOCRACY (UEI KH6TMX6EA148)",
                eins=["521344831"], wiki="National Endowment for Democracy", lda=["National Endowment for Democracy"]),
    "freedomhouse": dict(ueis=["LAMCXMJQUMG3"], match="FREEDOM HOUSE, INC. (UEI LAMCXMJQUMG3)",
                         eins=["131656647"], wiki="Freedom House", lda=["Freedom House"]),
    "norc": dict(ueis=["MPYFY5UMSDP4"], match="NATIONAL OPINION RESEARCH CENTER (UEI MPYFY5UMSDP4)",
                 eins=["362167808"], wiki="NORC at the University of Chicago",
                 lda=["NORC at the University of Chicago", "National Opinion Research Center"]),
    "dai": dict(ueis=["JKMEF5QVJK24"], match="DAI GLOBAL LLC (UEI JKMEF5QVJK24)",
                wiki="DAI Global", lda=["DAI Global", "DAI Global LLC", "DAI"]),
    "chemonics": dict(ueis=["DSUSFJFR9A33"], match="CHEMONICS INTERNATIONAL, INC. (UEI DSUSFJFR9A33)",
                      wiki="Chemonics", lda=["Chemonics International", "Chemonics International Inc", "Chemonics"]),
    "banyan": dict(ueis=["JNT4DZY77U93"], match="BANYAN GLOBAL INC. (UEI JNT4DZY77U93)", lda=["Banyan Global"]),
    "zinc": dict(ueis=["FUXHH3UC1NN9"], match="ZINC NETWORK LIMITED (UEI FUXHH3UC1NN9)"),
    "wwcglobal": dict(ueis=["NDYNH8RJT3G8"], match="WWC GLOBAL LLC (UEI NDYNH8RJT3G8)", lda=["WWC Global", "WWC Global LLC"]),
    "lovefrankie": dict(ueis=["ESP5H7A1UY57"], match="LOVE FRANKIE LIMITED (UEI ESP5H7A1UY57)"),
    "centam": dict(),
    "clcomm": dict(),
    "dom:pearlconsult.com": dict(),
    "dom:ogilvy.com": dict(ueis=["YCLRN5L7BC19"], match="OGILVY PUBLIC RELATIONS WORLDWIDE LLC (UEI YCLRN5L7BC19) - US arm only; "
                           "the Ogilvy staff in the archive are Ogilvy Philippines", wiki="Ogilvy (agency)"),
    "gdi": dict(eins=["852450338", "832235831"], wiki="Global Disinformation Index"),
    "firstdraft": dict(eins=["833554102"], wiki="First Draft News"),
    "hackshackers": dict(eins=["455351484"], wiki="Hacks/Hackers"),
    "ifcn": dict(ueis=["TP18WYHGXJA1"], match="POYNTER INSTITUTE FOR MEDIA STUDIES INC (UEI TP18WYHGXJA1)",
                 eins=["591630423"], wiki="International Fact-Checking Network", lda=["Poynter Institute"]),
    "atlanticcouncil": dict(ueis=["LQTJNBUD91Q3"], match="ATLANTIC COUNCIL OF THE UNITED STATES, INC. (UEI LQTJNBUD91Q3)",
                            eins=["520742294"], wiki="Atlantic Council",
                            lda=["Atlantic Council", "Atlantic Council of the United States"]),
    "dfrlab": dict(ueis=["LQTJNBUD91Q3"], match="Atlantic Council (parent; DFRLab is not a separate recipient) UEI LQTJNBUD91Q3",
                   wiki="Digital Forensic Research Lab", parent_money="atlanticcouncil"),
    "asd": dict(ueis=["TN82UEFZMEN9"], match="GERMAN MARSHALL FUND OF THE UNITED STATES (UEI TN82UEFZMEN9) - parent of ASD",
                eins=["520954751"], wiki="Alliance for Securing Democracy", wiki2="German Marshall Fund",
                lda=["German Marshall Fund of the United States", "German Marshall Fund"]),
    "rand": dict(ueis=["YY46Q97AEZA8"], match="THE RAND CORPORATION (UEI YY46Q97AEZA8)",
                 eins=["951958142"], wiki="RAND Corporation", lda=["RAND Corporation", "Rand Corp"]),
    "graphika": dict(ueis=["QWX1YRLABU67"], match="OCTANT DATA, LLC dba Graphika (UEI QWX1YRLABU67)", wiki="Graphika"),
    "moonshot": dict(ueis=["XY3REMJZYS68", "CQEFXUTLASR3"], match="MOONSHOT CVE LTD (UEI XY3REMJZYS68) + MOONSHOT CVE USA INC (UEI CQEFXUTLASR3)",
                     wiki="Moonshot (company)"),
    "bbc": dict(ueis=["R4MCLXNCK5F4"], match="BBC MEDIA ACTION (UEI R4MCLXNCK5F4)", wiki="BBC Media Action"),
    "sio": dict(wiki="Stanford Internet Observatory"),
    # ---- philanthropies ----
    "gates": dict(eins=["562618866"], wiki="Gates Foundation"),
    "knight": dict(eins=["650464177"], wiki="John S. and James L. Knight Foundation"),
    "osf": dict(eins=["263753801", "137029285"], wiki="Open Society Foundations"),
    # ---- tech ----
    "google": dict(ueis=["NQV3T7DDKNT6", "N424F1LU4FK3"], match="GOOGLE LLC (UEI NQV3T7DDKNT6) + GOOGLE PUBLIC SECTOR LLC (UEI N424F1LU4FK3); "
                   "direct awards only, resold Google products not included", wiki="Google", lda=["Google", "Google Client Services"]),
    "jigsaw": dict(wiki="Jigsaw (company)"),
    "youtube": dict(wiki="YouTube"),
    "meta": dict(ueis=["QQESPKRHTCJ7", "NHMHVDSDG719", "KY1AMFLK4UE5"], match="FACEBOOK, INC. (QQESPKRHTCJ7) + META PLATFORMS, INC (NHMHVDSDG719) "
                 "+ FACEBOOK GLOBAL HOLDINGS I, LLC (KY1AMFLK4UE5); these are mostly ad purchases by agencies",
                 wiki="Meta Platforms", lda=["Meta Platforms", "Facebook"]),
    "whatsapp": dict(wiki="WhatsApp"),
    "microsoft": dict(ueis=["FMVPEWNJGLM1", "VMJMZDUJGCV5"], match="MICROSOFT CORPORATION (UEIs FMVPEWNJGLM1, VMJMZDUJGCV5); direct awards only",
                      wiki="Microsoft", lda=["Microsoft"]),
    "twitter": dict(ueis=["JCPMAN4SN7R6"], match="TWITTER, INC. (UEI JCPMAN4SN7R6)", wiki="Twitter",
                    lda=["Twitter", "X Corp", "X Holdings"]),
    "tiktok": dict(wiki="TikTok", lda=["TikTok", "ByteDance"]),
    "telegram": dict(wiki="Telegram (software)"),
    "ibm": dict(ueis=["VV9KH3L99VE3", "FU7PX76JHM17", "J64CSQTQNRC1", "EDHQH5AXXQZ5"],
                match="INTERNATIONAL BUSINESS MACHINES CORPORATION (4 UEIs)", wiki="IBM",
                lda=["IBM", "IBM Corporation", "International Business Machines", "International Business Machines Corporation", "International Business Machines Corp"]),
    "tip": dict(eins=["811395224"], wiki="Telecom Infra Project"),
    "dom:technologycoalition.org": dict(eins=["474079690"], wiki="Technology Coalition"),
    # ---- academic / other ----
    "ateneo": dict(ueis=["CS38SPGMMDD5"], match="ATENEO DE MANILA UNIVERSITY INC (UEI CS38SPGMMDD5)", wiki="Ateneo de Manila University"),
    "harvard": dict(wiki="Harvard University", nomoney=True),
    "nas": dict(ueis=["PKFJZHG2MLG9"], match="NATIONAL ACADEMY OF SCIENCES (UEI PKFJZHG2MLG9)", wiki="National Academies of Sciences, Engineering, and Medicine"),
    "astho": dict(ueis=["Q4PDHB7J12R8"], match="THE ASSOCIATION OF STATE AND TERRITORIAL HEALTH OFFICIALS (UEI Q4PDHB7J12R8)",
                  wiki="Association of State and Territorial Health Officials"),
    "chicago": dict(wiki="Government of Chicago", gov=True),
    # ---- multilateral ----
    "un": dict(wiki="United Nations", gov=True),
    "unicef": dict(wiki="UNICEF", gov=True),
    "who": dict(ueis=["FDE2NT8BSX11"], match="WORLD HEALTH ORGANIZATION (UEI FDE2NT8BSX11); USAspending covers only part of US funding to WHO "
                "(assessed contributions are not awards)", wiki="World Health Organization"),
    "reingold": dict(ueis=["NWLHEGXQRJQ1"], match="J.R. REINGOLD & ASSOCIATES, INC. (UEI NWLHEGXQRJQ1)",
                     lda=["J.R. Reingold & Associates", "Reingold"]),
    "amazon": dict(ueis=["NQEWN6C1LSU5"], match="AMAZON WEB SERVICES, INC. (UEI NQEWN6C1LSU5); direct awards only",
                   wiki="Amazon (company)", lda=["Amazon.com", "Amazon Web Services"]),
    "dom:directvla.com.co": dict(wiki="DirecTV Latin America"),
    "jhu": dict(wiki="Johns Hopkins University", nomoney=True),
    "upenn": dict(wiki="University of Pennsylvania", nomoney=True),
    "stanford": dict(wiki="Stanford University", nomoney=True),
    "kingcounty": dict(wiki="King County, Washington", gov=True),
    "census": dict(wiki="United States Census Bureau", gov=True),
    "hhs": dict(wiki="United States Department of Health and Human Services", gov=True),
    # ---- government bodies: summary + role only ----
    "irc": dict(gov=True),
    "mcc": dict(wiki="Millennium Challenge Corporation", gov=True),
    "usaid": dict(wiki="United States Agency for International Development", gov=True),
    "state": dict(wiki="United States Department of State", gov=True),
    "gec": dict(wiki="Global Engagement Center", gov=True),
    "nsc": dict(wiki="United States National Security Council", gov=True),
    "ostp": dict(wiki="Office of Science and Technology Policy", gov=True),
    "cdc": dict(wiki="Centers for Disease Control and Prevention", gov=True),
    "cisa": dict(wiki="Cybersecurity and Infrastructure Security Agency", gov=True),
    "dhs": dict(wiki="United States Department of Homeland Security", gov=True),
    "dod": dict(wiki="United States Department of Defense", gov=True),
    "fcdo": dict(wiki="Foreign, Commonwealth and Development Office", gov=True),
}

# LittleSis entity ids (https://littlesis.org/entities/<id>), checked by name search.
LITTLESIS = {
    'internews': 164133,
    'irex': 358618,
    'fhi360': 48928,
    'ifes': 231720,
    'ndi': 33355,
    'iri': 35003,
    'ned': 49007,
    'freedomhouse': 39299,
    'norc': 336650,
    'dai': 78542,
    'chemonics': 82643,
    'gdi': 412016,
    'wwcglobal': 412630,
    'firstdraft': 410898,
    'hackshackers': 460082,
    'atlanticcouncil': 33359,
    'dfrlab': 438626,
    'asd': 430448,
    'rand': 33367,
    'ifcn': 270246,
    'graphika': 413688,
    'moonshot': 409424,
    'bbc': 463284,
    'sio': 400208,
    'gates': 33551,
    'knight': 196117,
    'osf': 69723,
    'google': 151,
    'jigsaw': 375211,
    'youtube': 127602,
    'meta': 33692,
    'whatsapp': 315253,
    'microsoft': 44,
    'twitter': 43372,
    'tiktok': 379715,
    'telegram': 402671,
    'ibm': 15
}

# Process priority: implementers/NGOs, contractors, philanthropies, tech,
# academic/multilateral, government.
PRIORITY = [
    "internews", "norc", "irex", "fhi360", "ifes", "ndi", "iri", "ned", "freedomhouse", "dai", "chemonics",
    "gdi", "zinc", "wwcglobal", "lovefrankie", "clcomm", "banyan", "dom:pearlconsult.com", "centam",
    "hackshackers", "firstdraft", "atlanticcouncil", "dfrlab", "asd", "rand", "ifcn", "graphika", "moonshot",
    "bbc", "sio", "dom:ogilvy.com", "gates", "knight", "osf",
    "meta", "google", "jigsaw", "youtube", "whatsapp", "microsoft", "twitter", "tiktok", "telegram", "ibm",
    "tip", "dom:technologycoalition.org", "reingold", "amazon", "dom:directvla.com.co",
    "ateneo", "harvard", "jhu", "upenn", "stanford", "nas", "astho", "kingcounty", "un", "unicef", "who", "chicago",
    "usaid", "irc", "state", "gec", "mcc", "nsc", "ostp", "cdc", "cisa", "dhs", "dod", "hhs", "census", "fcdo",
]


# --------------------------------------------------------------------- http
def _cache_path(key):
    return CACHE / (hashlib.sha1(key.encode()).hexdigest() + ".json")


def fetch(url, body=None, raw=False, retries=4):
    """GET (or POST JSON when body is given) with on-disk cache."""
    key = url + ("\n" + json.dumps(body, sort_keys=True) if body is not None else "")
    cp = _cache_path(key)
    if cp.exists():
        c = json.loads(cp.read_text())
        return c["data"]
    if OFFLINE:
        return None
    headers = {"User-Agent": UA, "Accept": "application/json, text/xml, */*"}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    for attempt in range(retries):
        time.sleep(SLEEP)
        try:
            req = urllib.request.Request(url, data=data, headers=headers)
            with urllib.request.urlopen(req, timeout=120) as r:
                txt = r.read().decode("utf-8", "replace")
            out = txt if raw else json.loads(txt)
            CACHE.mkdir(parents=True, exist_ok=True)
            cp.write_text(json.dumps({"url": url, "body": body, "fetched": now(), "data": out}))
            return out
        except urllib.error.HTTPError as e:
            if e.code == 404:
                CACHE.mkdir(parents=True, exist_ok=True)
                cp.write_text(json.dumps({"url": url, "body": body, "fetched": now(), "data": None}))
                return None
            wait = int(e.headers.get("Retry-After") or 0) or (5 * (attempt + 1))
            if e.code in (429, 500, 502, 503, 504):
                print(f"    http {e.code} {url[:80]} - retry in {wait}s", file=sys.stderr)
                time.sleep(min(wait, 90))
                continue
            print(f"    http {e.code} {url[:100]}", file=sys.stderr)
            return None
        except Exception as e:  # timeouts, bad JSON
            print(f"    error {e} {url[:100]}", file=sys.stderr)
            time.sleep(5 * (attempt + 1))
    return None


def now():
    return datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat()


# ---------------------------------------------------------------- usaspending
def _filters(ueis, agency=None):
    f = {"recipient_search_text": ueis, "time_period": [{"start_date": FY_START, "end_date": FY_END}]}
    if agency:
        f["agencies"] = [{"type": "awarding", "tier": "toptier", "name": agency}]
    return f


def usaspending(cfg):
    ueis = cfg["ueis"]
    by_year, totals = [], {}
    for label, agency in (("All", None), ("USAID", USAID), ("State", STATE)):
        d = fetch("https://api.usaspending.gov/api/v2/search/spending_over_time/",
                  {"group": "fiscal_year", "filters": _filters(ueis, agency)})
        tot = 0.0
        for r in (d or {}).get("results", []):
            amt = r.get("aggregated_amount") or 0
            if amt:
                tot += amt
                if label != "All":
                    by_year.append({"year": int(r["time_period"]["fiscal_year"]), "agency": label, "amount": round(amt, 2)})
        totals[label] = round(tot, 2) if d else None
    top = []
    fields = ["Award ID", "generated_internal_id", "Awarding Agency", "Award Amount", "Start Date", "End Date",
              "Description", "Recipient Name"]
    for codes in (["02", "03", "04", "05"], ["A", "B", "C", "D"], ["IDV_A", "IDV_B", "IDV_B_A", "IDV_B_B", "IDV_B_C", "IDV_C", "IDV_D", "IDV_E"]):
        d = fetch("https://api.usaspending.gov/api/v2/search/spending_by_award/",
                  {"filters": dict(_filters(ueis), award_type_codes=codes), "fields": fields,
                   "limit": 10, "sort": "Award Amount", "order": "desc"})
        for r in (d or {}).get("results", []):
            gid = r.get("generated_internal_id") or ""
            top.append({"id": r.get("Award ID") or gid, "agency": r.get("Awarding Agency") or "",
                        "amount": round(r.get("Award Amount") or 0, 2), "start": r.get("Start Date") or "",
                        "end": r.get("End Date") or "", "description": (r.get("Description") or "").strip()[:400],
                        "url": f"https://www.usaspending.gov/award/{urllib.parse.quote(gid)}" if gid else ""})
    top.sort(key=lambda a: -a["amount"])
    # recipient profile link for the primary UEI
    src = "https://www.usaspending.gov/search"
    d = fetch("https://api.usaspending.gov/api/v2/recipient/", {"keyword": ueis[0], "limit": 10, "award_type": "all"})
    for r in (d or {}).get("results", []):
        if r.get("uei") == ueis[0]:
            src = f"https://www.usaspending.gov/recipient/{r['id']}/latest"
            if r.get("recipient_level") == "P":
                break
    by_year.sort(key=lambda x: (x["year"], x["agency"]))
    return {"total": totals.get("All"), "usaid_total": totals.get("USAID"), "state_total": totals.get("State"),
            "by_year": by_year, "top": top[:10], "recipient_match": cfg.get("match") or ", ".join(ueis),
            "source": src}


# ---------------------------------------------------------------- propublica
def propublica(ein):
    d = fetch(f"https://projects.propublica.org/nonprofits/api/v2/organizations/{ein}.json")
    if not d:
        return None, [], []
    page = f"https://projects.propublica.org/nonprofits/organizations/{ein}"
    gov = gov_grants(ein)
    fin = []
    seen = set()
    entity = {"name": (d.get("organization") or {}).get("name") or "", "ein": fmt_ein(ein)}
    for f in d.get("filings_with_data", []):
        y = f.get("tax_prd_yr")
        if y in seen:
            continue
        seen.add(y)
        fin.append({"year": y, "revenue": f.get("totrevenue"), "expenses": f.get("totfuncexpns"),
                    "assets": f.get("totassetsend"), "gov_grants": gov.get(y), "entity": dict(entity),
                    "source": f.get("pdf_url") or page})
    fin.sort(key=lambda r: -r["year"])
    org = d.get("organization", {})
    srcs = [{"label": f"ProPublica Nonprofit Explorer: {org.get('name')} (EIN {fmt_ein(ein)})", "url": page}]
    if gov:
        srcs.append({"label": "IRS Form 990 e-file XML (Part VIII 1e government grants), via GivingTuesday 990 data lake",
                     "url": "https://990data.givingtuesday.org/"})
    return org, fin[:12], srcs


def gov_grants(ein):
    """Map tax year -> GovernmentGrantsAmt from IRS 990 XML (latest 8 e-filings)."""
    html = fetch(f"https://projects.propublica.org/nonprofits/organizations/{ein}", raw=True)
    out = {}
    if not html or "Security Check" in html[:2000]:
        return out
    oids = sorted(set(re.findall(r"object_id=(\d{18})", html)), reverse=True)[:8]
    for oid in oids:
        x = fetch(f"https://gt990datalake-rawdata.s3.amazonaws.com/EfileData/XmlFiles/{oid}_public.xml", raw=True)
        if not x:
            continue
        ty = re.search(r"<TaxYr>(\d{4})</TaxYr>", x)
        if not ty or "<IRS990>" not in x and "<IRS990 " not in x:
            continue
        g = re.search(r"<GovernmentGrantsAmt>(-?\d+)</GovernmentGrantsAmt>", x)
        yr = int(ty.group(1))
        if yr not in out:
            out[yr] = int(g.group(1)) if g else 0
    return out


def fmt_ein(e):
    return f"{e[:2]}-{e[2:]}"


# ----------------------------------------------------------- wikipedia/data
WD_PROPS = {"P571": "founded", "P159": "hq", "P17": "country", "P856": "website", "P169": "CEO",
            "P488": "Chairperson", "P1037": "Director / manager", "P749": "parent", "P355": "subsidiary",
            "P112": "founder", "P127": "owned by"}


def wikipedia(title):
    s = fetch("https://en.wikipedia.org/api/rest_v1/page/summary/" + urllib.parse.quote(title.replace(" ", "_"), safe=""))
    if not s or s.get("type") == "disambiguation":
        return None
    res = {"extract": s.get("extract") or "", "url": (s.get("content_urls") or {}).get("desktop", {}).get("page")
           or "https://en.wikipedia.org/wiki/" + title.replace(" ", "_"), "qid": s.get("wikibase_item")}
    qid = res["qid"]
    if not qid:
        return res
    e = fetch(f"https://www.wikidata.org/wiki/Special:EntityData/{qid}.json")
    ent = ((e or {}).get("entities") or {}).get(qid) or next(iter(((e or {}).get("entities") or {}).values()), {})
    claims = ent.get("claims", {})
    wd = {}
    want_labels = set()
    for p in WD_PROPS:
        vals = []
        for c in claims.get(p, []):
            if c.get("rank") == "deprecated":
                continue
            # skip statements that have ended (P582 end time)
            if "P582" in (c.get("qualifiers") or {}):
                continue
            v = ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value")
            if v is None:
                continue
            if isinstance(v, dict) and "id" in v:
                vals.append(("q", v["id"]))
                want_labels.add(v["id"])
            elif isinstance(v, dict) and "time" in v:
                vals.append(("t", v["time"][1:5]))
            else:
                vals.append(("s", v))
        if vals:
            wd[p] = vals
    labels = {}
    ids = sorted(want_labels)
    for i in range(0, len(ids), 40):
        chunk = "|".join(ids[i:i + 40])
        d = fetch("https://www.wikidata.org/w/api.php?action=wbgetentities&props=labels&languages=en&format=json&ids=" + chunk)
        for k, v in ((d or {}).get("entities") or {}).items():
            labels[k] = ((v.get("labels") or {}).get("en") or {}).get("value", k)
    res["wd"] = {p: [labels.get(x, x) if t == "q" else x for t, x in vals] for p, vals in wd.items()}
    res["wd_url"] = f"https://www.wikidata.org/wiki/{qid}"
    return res


def first_sentences(text, n=3, maxlen=480):
    parts = re.split(r"(?<=[.!?])\s+(?=[A-Z])", text.strip())
    out = ""
    for p in parts[:n]:
        if out and len(out) + len(p) > maxlen:
            break
        out = (out + " " + p).strip()
    return out


# ----------------------------------------------------------------------- LDA
def _norm(s):
    s = re.sub(r"[^a-z0-9 ]", " ", (s or "").lower())
    t = " ".join(re.sub(r"\b(inc|llc|ltd|corp|corporation|the|co|company)\b", " ", s).split())
    return t if len(t) >= 3 else " ".join(s.split())


def _matches(name, wanted):
    """Client/registrant name matches a wanted stem: exact, or (for stems of 4+ chars) a word-prefix, so that
    'META PLATFORMS INC (FORMERLY FACEBOOK INC ...)' matches 'meta platforms'."""
    n = _norm(name)
    return any(n == w or (len(w) >= 4 and n.startswith(w + " ")) for w in wanted)


def lda(names, years=range(2019, 2026)):
    wanted = {_norm(n) for n in names}
    per = {}  # (registrant, year, period) -> (posted, amount)
    for y in years:
        seen_q = []
        for n in sorted(names, key=len):
            # the API's client_name filter is a substring match, so one query per distinct stem is enough
            q = _norm(n)
            if any(prev in q for prev in seen_q):
                continue
            seen_q.append(q)
            url = f"https://lda.gov/api/v1/filings/?client_name={urllib.parse.quote(n)}&filing_year={y}&page_size=25"
            pages = 0
            while url and pages < 20:
                d = fetch(url)
                pages += 1
                if not d:
                    break
                for f in d.get("results", []):
                    if not _matches((f.get("client") or {}).get("name"), wanted):
                        continue
                    reg = f.get("registrant") or {}
                    self_filer = _matches(reg.get("name"), wanted)
                    amt = f.get("expenses") if self_filer else f.get("income")
                    if f.get("expenses") is not None and f.get("income") is None:
                        amt = f.get("expenses")
                    if amt is None:
                        continue
                    k = (reg.get("id"), f.get("filing_year"), f.get("filing_period"))
                    posted = f.get("dt_posted") or ""
                    if k not in per or posted > per[k][0]:
                        per[k] = (posted, float(amt))
                url = d.get("next")
    tot = {}
    for (_, y, _), (_, amt) in per.items():
        tot[y] = tot.get(y, 0) + amt
    src = "https://lda.gov/filings/?client_name=" + urllib.parse.quote(names[0])
    return [{"year": y, "amount": round(a, 2), "source": src} for y, a in sorted(tot.items(), reverse=True) if a > 0]


# ------------------------------------------------------------------ LittleSis
BOARD_RE = re.compile(r"(.*\bboard\b.*|.*trustee.*|(vice[ -]?)?chair(man|woman|person)?( of the board)?|director|"
                      r"governor|board member|member)", re.I)


def littlesis(eid, max_pages=4, cap=60):
    """Board seats, donations/grants, ownership and hierarchy links."""
    out = []
    for page in range(1, max_pages + 1):
        d = fetch(f"https://littlesis.org/api/entities/{eid}/relationships?page={page}")
        if not d:
            break
        for r in d.get("data", []):
            a = r.get("attributes", {})
            cat, desc = a.get("category_id"), (a.get("description") or "").strip()
            desc = re.sub(r"\s+", " ", desc)
            other_is_1 = a.get("entity2_id") == eid
            other_url = r.get("entity") if other_is_1 else r.get("related")
            m = re.match(r"(.+?)\s+(has a position|gave money to|owns|is a member of|is a child org of|is an? .+? of|"
                         r"is a parent org of|has a hierarchical)", desc)
            # name of the other party: parse from the sentence when possible, else URL slug
            other = None
            if other_url:
                other = urllib.parse.unquote(other_url.rsplit("/", 1)[-1].split("-", 1)[-1]).replace("_", " ")
            if not other:
                continue
            typ = None
            d1 = (a.get("description1") or "").strip()
            if cat == 1 and other_is_1 and ((a.get("category_attributes") or {}).get("is_board") or BOARD_RE.fullmatch(d1)):
                typ = "board"
            elif cat == 5:
                typ = "donor" if other_is_1 else "grantee"
            elif cat == 10:  # ownership: an owner can be a minority investor, so not "parent"
                typ = "shareholder" if other_is_1 else "subsidiary"
            elif cat == 11:
                typ = "subsidiary" if other_is_1 else "parent"
            elif cat == 3:
                typ = "partner"
            if not typ:
                continue
            det = desc
            if a.get("amount"):
                det += f" (amount: {a['amount']:,} {a.get('currency') or 'USD'})"
            yrs = "-".join(x[:4] for x in (a.get("start_date"), a.get("end_date")) if x)
            if yrs:
                det += f" [{yrs}]"
            out.append({"name": other, "type": typ, "detail": det + " (LittleSis)", "source": r.get("self"),
                        "entity_url": other_url, "_person": "/person/" in (other_url or "")})
        meta = d.get("meta") or {}
        if page >= (meta.get("pageCount") or 1):
            break
    order = {"donor": 0, "board": 1, "parent": 2, "shareholder": 2, "subsidiary": 3, "grantee": 4, "partner": 5}
    out.sort(key=lambda x: order.get(x["type"], 9))
    return out[:cap]


def funder_kind(name, person=False):
    n = name.lower()
    if person:
        return "Individual donor"
    if re.search(r"\busaid\b|agency for international development|department of|u\.s\.|united states|global engagement center|"
                 r"national science foundation|darpa|\barmy\b|\bnavy\b|air force|endowment for democracy", n):
        return "Federal grant/contract"
    if re.search(r"\bpac\b|political action|democratic party|republican party|for congress", n):
        return "PAC / political"
    if DARK_RE.search(n):
        return DARK_KIND
    if DAF_RE.search(n):
        return DAF_KIND
    if re.search(r"world bank|development bank|united nations|\bun women\b|\bundp\b|\bunicef\b|\bunep\b|\bnato\b", n):
        return "Foreign government"  # multilateral / intergovernmental
    if re.search(r"ministry|government of|foreign, commonwealth|embassy|\bsida\b|european union|european commission|"
                 r"global affairs canada|\bfcdo\b|\bdfid\b", n):
        return "Foreign government"
    if re.search(r"foundation|fund\b|trust\b|philanthrop|endowment|initiative", n):
        return "Foundation grant"
    if re.search(r"\binc\b|\bllc\b|corp|company|google|facebook|meta\b|microsoft|twitter|amazon|\bibm\b|bank|group", n):
        return "Corporate"
    return "Unknown"


# --------------------------------------------------------------------- merge
LIST_KEYS = ["leaders", "financials", "funders", "lobbying", "relationships", "news", "sources"]


def empty_record():
    return {"summary": "", "website": None, "type": None, "hq": None, "founded": None, "ein": None,
            "leaders": [], "financials": [], "federal_awards": None, "funders": [], "lobbying": [],
            "relationships": [], "news": [], "sources": [], "confidence_notes": ""}


def dedupe(items, keyf):
    seen, out = set(), []
    for it in items:
        k = keyf(it)
        if k in seen:
            continue
        seen.add(k)
        out.append(it)
    return out


def enrich(oid, org, manual):
    cfg = CONFIG.get(oid, {})
    rec = empty_record()
    notes = []
    gov = cfg.get("gov")
    # Wikipedia / Wikidata
    for wt in [cfg.get("wiki"), cfg.get("wiki2")]:
        if not wt:
            continue
        w = wikipedia(wt)
        if not w:
            notes.append(f"No Wikipedia page found for '{wt}'.")
            continue
        primary = wt == cfg.get("wiki")
        if primary and w["extract"]:
            rec["summary"] = first_sentences(w["extract"])
        rec["sources"].append({"label": f"Wikipedia: {wt}", "url": w["url"]})
        wd = w.get("wd") or {}
        if wd:
            rec["sources"].append({"label": f"Wikidata: {wt}", "url": w["wd_url"]})
        if primary:
            if wd.get("P571"):
                rec["founded"] = min(wd["P571"])
            if wd.get("P856"):
                rec["website"] = wd["P856"][0]
            if wd.get("P159"):
                hq = wd["P159"][0]
                if wd.get("P17") and wd["P17"][0] not in hq:
                    hq += ", " + wd["P17"][0]
                rec["hq"] = hq
        if gov:
            continue
        for p in ("P169", "P488", "P1037"):
            for name in wd.get(p, [])[:3]:
                if re.fullmatch(r"Q\d+", name):
                    continue
                rec["leaders"].append({"name": name, "role": WD_PROPS[p] + ("" if primary else f" ({wt})"),
                                       "source": w["wd_url"]})
        for p, typ in (("P749", "parent"), ("P127", "parent"), ("P355", "subsidiary"), ("P112", "founder")):
            for name in wd.get(p, [])[:8]:
                if re.fullmatch(r"Q\d+", name) or name == org.get("name"):
                    continue
                det = {"P749": "parent organization", "P127": "owned by", "P355": "subsidiary",
                       "P112": "founded by"}[p] + (f" of {wt}" if not primary else "") + " (Wikidata)"
                rec["relationships"].append({"name": name, "type": typ, "detail": det, "source": w["wd_url"]})
    # ProPublica / IRS
    m = manual.get(oid) or {}
    eins = cfg.get("eins") or [x.replace("-", "") for x in re.findall(r"\b\d{2}-\d{7}\b", m.get("ein") or "")]
    if not gov and eins:
        for i, ein in enumerate(eins):
            o, fin, srcs = propublica(ein)
            if o is None:
                notes.append(f"ProPublica has no record for EIN {ein}.")
                continue
            rec["sources"] += srcs
            if i == 0:
                rec["ein"] = fmt_ein(ein)
                rec["financials"] = fin
                sub = o.get("subsection_code")
                if sub and not rec["type"]:
                    rec["type"] = f"501(c)({sub}) nonprofit"
            else:
                last = fin[0] if fin else None
                extra = f" (latest 990: {last['year']} revenue ${last['revenue']:,.0f})" if last and last.get("revenue") is not None else ""
                notes.append(f"Related US entity {o.get('name')} (EIN {fmt_ein(ein)}){extra}; financials shown are for EIN "
                             f"{rec['ein']} only.")
    # USAspending
    if not gov and cfg.get("ueis") and not cfg.get("nomoney"):
        fa = usaspending(cfg)
        rec["federal_awards"] = fa
        rec["sources"].append({"label": f"USAspending.gov recipient: {fa['recipient_match']}", "url": fa["source"]})
        if cfg.get("parent_money"):
            notes.append("Federal award figures are for the parent organization as a whole; USAspending does not break out "
                         "this unit.")
        else:
            yrs = sorted({b["year"] for b in fa["by_year"] if b["agency"] == "USAID"})
            if org.get("category") == "big-tech":
                pass  # vendors: payments for products/ads, not funding; kept in federal_awards only
            elif fa.get("usaid_total") and fa["usaid_total"] > 0:
                rec["funders"].append({"name": "U.S. Agency for International Development (USAID)", "kind": "Federal grant/contract",
                                       "amount": f"${fa['usaid_total']:,.0f} obligated (USAspending, FY{yrs[0]}-FY{yrs[-1]})" if yrs else
                                       f"${fa['usaid_total']:,.0f} obligated (USAspending)",
                                       "years": f"FY{yrs[0]}-FY{yrs[-1]}" if yrs else "", "source": fa["source"],
                                       "origin": "usaspending"})
            yrs = sorted({b["year"] for b in fa["by_year"] if b["agency"] == "State"})
            if org.get("category") != "big-tech" and fa.get("state_total") and fa["state_total"] > 0:
                rec["funders"].append({"name": "U.S. Department of State", "kind": "Federal grant/contract",
                                       "amount": f"${fa['state_total']:,.0f} obligated (USAspending, FY{yrs[0]}-FY{yrs[-1]})" if yrs else
                                       f"${fa['state_total']:,.0f} obligated (USAspending)",
                                       "years": f"FY{yrs[0]}-FY{yrs[-1]}" if yrs else "", "source": fa["source"],
                                       "origin": "usaspending"})
        notes.append("Federal amounts are net obligations by fiscal year (FY2008-FY2026) from USAspending.gov, matched by "
                     "recipient UEI (child UEIs whose parent matches are included); sub-awards received from other "
                     "primes are not included.")
    # LittleSis
    if not gov and oid in LITTLESIS:
        rels = littlesis(LITTLESIS[oid])
        rec["relationships"] += rels
        rec["sources"].append({"label": "LittleSis entity profile", "url": f"https://littlesis.org/entities/{LITTLESIS[oid]}"})
        for r in rels:
            if r["type"] == "donor":
                amt = re.search(r"\(amount: ([^)]*)\)", r["detail"])
                kind = funder_kind(r["name"], r.get("_person"))
                if rec["federal_awards"] and re.search(r"usaid|agency for international development|department of state",
                                                        r["name"].lower()):
                    continue  # already counted from USAspending
                rec["funders"].append({"name": r["name"], "kind": kind, "amount": amt.group(1) if amt else "undisclosed (LittleSis)",
                                       "years": (re.search(r"\[([^\]]+)\]", r["detail"]) or [None, ""])[1],
                                       "source": r["source"], "origin": "littlesis"})
        for r in rels:
            r.pop("_person", None)
    # LDA
    if not gov and cfg.get("lda"):
        rec["lobbying"] = lda(cfg["lda"])
        rec["sources"].append({"label": "Senate/House Lobbying Disclosure Act filings (lda.gov)",
                               "url": "https://lda.gov/filings/?client_name=" + urllib.parse.quote(cfg["lda"][0])})
        if rec["lobbying"]:
            notes.append("Lobbying = sum per calendar year of in-house expenses (self-filed) plus income reported by outside "
                         "lobbying firms for this client, latest amendment per quarter (LDA API). This can differ from OpenSecrets totals: "
                         "an in-house filer's expenses may already include outside-firm fees (double count), and filings "
                         "under unusual client names may be missed.")
    # Manual overlay
    m = manual.get(oid) or {}
    if m.get("_archive_role") and not m.get("summary"):
        # keep the Wikipedia lead short and append how the org figures in the records
        base = first_sentences(rec["summary"], n=2, maxlen=320) if rec["summary"] else ""
        rec["summary"] = (base + " " + m["_archive_role"]).strip()
    for k, v in m.items():
        if k.startswith("_"):
            continue
        if k in LIST_KEYS:
            v = copy.deepcopy(v or [])
            if k == "funders":
                for f in v:
                    f.setdefault("origin", "manual")
            rec[k] = v + rec[k] if k in ("leaders", "funders", "relationships", "news") else rec[k] + v
        elif k == "confidence_notes":
            if v:
                notes.insert(0, v)
        elif k == "federal_awards":
            if v is not None:
                rec[k] = copy.deepcopy(v)
        elif k == "ein":
            if v and not rec["ein"]:
                found = re.findall(r"\b\d{2}-\d{7}\b", v)
                rec["ein"] = found[0] if found else None
            if v and len(re.findall(r"\b\d{2}-\d{7}\b", v)) > 1:
                notes.append(f"EINs: {v}.")
        elif v not in (None, "", []):
            rec[k] = v
    if gov:
        rec["type"] = rec["type"] or "government body"
    if m.get("leaders"):
        # hand-researched leadership is current; Wikidata statements are often stale or incomplete
        rec["leaders"] = [x for x in rec["leaders"] if "wikidata.org" not in (x.get("source") or "")]
    rec["leaders"] = dedupe(rec["leaders"], lambda x: (x.get("name", "").lower(), x.get("role", "").lower()))
    rec["funders"] = dedupe(rec["funders"], lambda x: (x.get("name", "").lower(), x.get("years", ""), x.get("amount", "")))
    rec["relationships"] = dedupe(rec["relationships"], lambda x: (x.get("name", "").lower(), x.get("type")))
    rec["news"] = dedupe(rec["news"], lambda x: x.get("url"))
    rec["sources"] = dedupe(rec["sources"], lambda x: x.get("url"))
    rec["lobbying"] = dedupe(rec["lobbying"], lambda x: x.get("year"))
    if rec["founded"] is not None and not re.fullmatch(r"\d{4}", str(rec["founded"])):
        yr = re.search(r"\d{4}", str(rec["founded"]))
        notes.append(f"Founded: {rec['founded']}.")
        rec["founded"] = yr.group(0) if yr else None
    rec["confidence_notes"] = " ".join(n for n in notes if n)
    if not rec["summary"]:
        rec["summary"] = f"{org.get('name')}: no public profile found yet."
    return rec


# ------------------------------------------------------------ post-process
# Everything below turns the merged record into numbers the UI can add up
# safely: funder kinds, a numeric amount_usd per funder, one row per funder
# (funder_id), federal rows that repeat USAspending marked as context, parent
# scope for units whose money is the parent's, board flags, and (across all
# orgs) shared funders and board / leadership interlocks.

FED_KIND = "Federal grant/contract"
OWNER_KIND = "Owner / parent (not a grant)"
ENDOW_KIND = "Endowment / founder"
DEBT_KIND = "Debt / investment"
DAF_KIND = "Donor-advised fund (donor not disclosed)"
DARK_KIND = "Dark money (501c4 / LLC)"
OLD_DARK_KIND = "Dark money (501c4 / LLC / DAF / fiscal sponsor)"
NON_GRANT_KINDS = {OWNER_KIND, ENDOW_KIND, DEBT_KIND}

# 501(c)(3) sponsors of donor-advised funds, community foundations and fiscal
# sponsors: they pass on money whose advising donor is not disclosed.
DAF_RE = re.compile(r"donor.advised|charitable gift fund|fidelity charitable|schwab charitable|dafgiving360|"
                    r"vanguard charitable|community foundation|national philanthropic trust|jewish communal fund|"
                    r"rockefeller philanthropy advisors|\btides\b|new venture fund|fiscal sponsor", re.I)
# "Dark money" only for 501(c)(4)s / LLCs that do not disclose donors, and only with a source for that.
DARK_SOURCES = {
    "sixteen thirty fund": ("501(c)(4) social-welfare organization; 501(c)(4)s are not required to disclose donors",
                            "https://en.wikipedia.org/wiki/Sixteen_Thirty_Fund"),
}
DARK_RE = re.compile("|".join(re.escape(k) for k in DARK_SOURCES), re.I)
DAF_NOTE = ("501(c)(3) donor-advised-fund sponsor, community foundation or fiscal sponsor: the grant is recommended by "
            "a donor whose name is not disclosed.")

OWNER_RE = re.compile(r"\b(acqui\w*|owner\w*|ownership|bought|purchase\w*|parent|subsidiary|all-stock deal|stake|ESOP|"
                      r"shares/votes|RSUs|shareholder|voting power|joint venture|JV|internal unit)\b|remaining [\d.]+%", re.I)
DEBT_RE = re.compile(r"\bbonds?\b|line of credit|\bloans?\b|\blending\b|investment round|venture (investors|capital)|"
                     r"debt financing", re.I)
ENDOW_RE = re.compile(r"founder|estate|endow|fortune|contributed to the foundation|inception", re.I)
PRIVATE_FOUNDATIONS = {"gates", "knight", "osf"}

FX = {"GBP": 1.27, "EUR": 1.08, "CAD": 0.74}
FX_NOTE = ("Non-USD funder amounts are converted to amount_usd at fixed approximate rates (1 GBP = 1.27 USD, "
           "1 EUR = 1.08 USD, 1 CAD = 0.74 USD; rough 2019-2025 averages), so those USD figures are indicative only.")

_NUM = r"\d[\d,]*(?:\.\d+)?"
MONEY_RE = re.compile(
    r"(?P<cur>US\$|C\$|CA\$|\$|£|€)\s?(?P<num>" + _NUM + r")(?:\s?(?P<unit>thousand|million|billion|mn|bn|[kmb])(?![a-z]))?"
    r"|\b(?P<num2>" + _NUM + r")\s?(?P<unit2>thousand|million|billion)?\s?(?P<cur2>usd|eur|gbp)\b", re.I)
UNITS = {"k": 1e3, "thousand": 1e3, "m": 1e6, "mn": 1e6, "million": 1e6, "b": 1e9, "bn": 1e9, "billion": 1e9}
YEAR_RE = re.compile(r"\b(?:FY\s?)?(?:19|20)\d{2}\b|\bFY\s?\d{2}\b")


def strip_parens(s):
    """Remove (possibly nested) parenthetical text."""
    out, depth = [], 0
    for ch in s or "":
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth = max(0, depth - 1)
        elif depth == 0:
            out.append(ch)
    return " ".join("".join(out).split())


def split_top(s, sep):
    """Split on sep outside parentheses."""
    parts, depth, cur = [], 0, []
    for ch in s:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth = max(0, depth - 1)
        if ch == sep and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    parts.append("".join(cur))
    return [p.strip() for p in parts if p.strip()]


def _mentions(text):
    """Every money figure in text with the context the picker needs."""
    out, skip_until, prev_end = [], -1, 0
    for m in MONEY_RE.finditer(text):
        if m.start() < skip_until:
            continue
        cur = (m.group("cur") or m.group("cur2") or "$").upper()
        cur = {"US$": "USD", "$": "USD", "C$": "CAD", "CA$": "CAD", "£": "GBP", "€": "EUR"}.get(cur, cur)
        after = text[m.end():m.end() + 60]
        if cur == "USD" and re.match(r"\s*\(CAD\)", after):
            cur = "CAD"
        unit = (m.group("unit") or m.group("unit2") or "").lower()
        val = float((m.group("num") or m.group("num2")).replace(",", "")) * UNITS.get(unit, 1)
        before = text[max(0, m.start() - 40):m.start()]
        rng = re.match(r"\s*(?:-|–|to)\s*(?=(?:US\$|\$|£|€)?\s?\d)", after)
        open_rng = re.match(r"\s*(?:\+|and above|or more|and up)", after)
        if rng:
            nxt = MONEY_RE.search(text, m.end())
            skip_until = nxt.end() if nxt else m.end()
        year = None
        ya = re.match(r"\s*(?:\(|in |for )\s*((?:FY\s?)?(?:19|20)\d{2}(?:\s?-\s?(?:FY)?\d{2,4})?)", after)
        yb = re.search(r"((?:FY\s?)?(?:19|20)\d{2}(?:-\d{2,4})?):?\s*$", before)
        if ya:
            year = ya.group(1)
        elif yb:
            year = yb.group(1)
        total = bool(re.search(r"(?:total(?:ing|led|s)?|combined|altogether|in all)\s*(?:of\s*)?(?:about|approximately|approx\.?|"
                               r"~|nearly|over|more than|some)?\s*$", before, re.I)
                     or re.match(r"[\s(]*(?:category\s+|estimated\s+)?total\b(?!\s+revenue)|\s*(?:in total|combined|all told|"
                                 r"across \d+ (?:grants|awards))", after, re.I))
        sub = bool(re.search(r"\b(?:incl\.?|including|of which)(?=\W)", text[prev_end:m.start()], re.I)) and bool(out)
        per_year = bool(re.match(r"\s*(?:per year|a year|annually|/yr|per annum)", after, re.I))
        out.append(dict(val=val, cur=cur, start=m.start(), range=bool(rng or open_rng), year=year, total=total,
                        sub=sub, per_year=per_year))
        prev_end = m.end()
    return out


def parse_amount(text):
    """-> (amount_usd or None, amount_basis, amount_usd_min or None, currencies used)."""
    t = text or ""
    if re.match(r"\s*(undisclosed|not disclosed|amount undisclosed)", t, re.I):
        return None, "undisclosed", None, set()  # later figures in the note describe something else
    ms = _mentions(t)
    if not ms:
        if re.search(r"\d\s?%", t):
            return None, "percentage only", None, set()
        if not t or re.search(r"undisclosed|not disclosed|not stated|not broken out", t, re.I):
            return None, "undisclosed", None, set()
        return None, "no dollar figure", None, set()

    def usd(m):
        return m["val"] * FX.get(m["cur"], 1.0)

    def conv(used):
        curs = {m["cur"] for m in used} - {"USD"}
        return ("; converted from " + "/".join(sorted(curs))) if curs else "", curs

    totals = [m for m in ms if m["total"] and not m["range"]]
    points = [m for m in ms if not m["range"] and not m["sub"]]
    if totals:
        c, curs = conv(totals[:1])
        return round(usd(totals[0]), 2), "total stated" + c, None, curs
    if not points:
        ranges = [m for m in ms if m["range"]]
        lows = ranges if all(m["year"] for m in ranges) else ranges[:1]
        c, curs = conv(lows)
        return None, "range only (no total stated)" + c, round(sum(usd(m) for m in lows), 2), curs
    if len(points) >= 2:
        # a list of figures for separate years ("$X (2022); $Y (2023)") adds up; a figure plus a restatement does not
        segs = split_top(t, ";")
        seg_of = []
        pos = 0
        for s in segs:
            i = t.find(s, pos)
            seg_of.append((i, i + len(s)))
            pos = i + len(s)
        def seg(m):
            return next((k for k, (a, b) in enumerate(seg_of) if a <= m["start"] < b), -1)
        by_seg = {}
        for m in points:
            by_seg.setdefault(seg(m), []).append(m)
        multi_seg = len(by_seg) >= 2 and all(YEAR_RE.search(segs[k]) for k in by_seg if k >= 0)
        if len(by_seg) >= 2:
            years = [YEAR_RE.search(segs[k]).group(0) if k >= 0 and YEAR_RE.search(segs[k]) else None for k in by_seg]
            multi_seg = multi_seg and len(set(years)) == len(years)
        one_seg = all(m["year"] for m in points) and len({m["year"] for m in points}) == len(points)
        if multi_seg or one_seg:
            c, curs = conv(points)
            return round(sum(usd(m) for m in points), 2), "sum of yearly figures" + c, None, curs
        c, curs = conv(points[:1])
        return round(usd(points[0]), 2), "first figure" + c, None, curs
    p = points[0]
    c, curs = conv([p])
    if p["per_year"]:
        return round(usd(p), 2), "per-year figure (total not stated)" + c, None, curs
    return round(usd(p), 2), ("single figure" if len(ms) == 1 else "first figure") + c, None, curs


# --- funder identity
FUNDER_ALIASES = [
    (r"usaid and .*state|^u ?s government|federal government|^u ?s federal", "us-government"),
    (r"global engagement center", "gec"),
    (r"^usaid\b|agency for international development", "usaid"),
    (r"^(u ?s |us |united states )?(congress via u ?s )?(department of state|state department)|^state dept$|"
     r"embassy of the united states", "state"),
    (r"^(u ?s |us |united states )?department of defense", "dod"),
    (r"department of homeland security", "dhs"),
    (r"department of health and human services", "hhs"),
    (r"^cdc$|centers for disease control", "cdc"),
    (r"cybersecurity (and )?infrastructure security agency", "cisa"),
    (r"^national endowment for democracy$|^ned$", "ned"),
    (r"paycheck protection program", "paycheck-protection-program"),
    (r"^(bill (and )?melinda (french )?)?gates foundation", "gates"),
    (r"(^| )knight foundation$", "knight"),
    (r"macarthur foundation", "macarthur-foundation"),
    (r"^open society( foundations?| policy center)?$|foundation to promote open society", "osf"),
    (r"^(william and flora )?hewlett( foundation)?$", "hewlett-foundation"),
    (r"^(david and lucile )?packard( foundation)?$", "packard-foundation"),
    (r"^rockefeller( foundation)?$", "rockefeller-foundation"),
    (r"^ford( foundation)?$", "ford-foundation"),
    (r"^omidyar network( fund)?$|^omidyar$", "omidyar-network"),
    (r"open philanthropy", "open-philanthropy"),
    (r"lenfest institute", "lenfest-institute"),
    (r"becker (charitable trust|foundations)", "becker-charitable-trust"),
    (r"fidelity (investments )?charitable", "fidelity-charitable"),
    (r"schwab charitable|dafgiving360", "schwab-charitable"),
    (r"^microsoft( corporation| corp)?$", "microsoft"),
    (r"^(meta|facebook|meta platforms|meta facebook|facebook meta|meta whatsapp)$", "meta"),
    (r"^google news (lab )?(google news )?initiative$|^google news lab google news initiative$", "google-news-initiative"),
    (r"^google( and youtube)?$|^google alphabet$", "google"),
    (r"^alphabet$", "alphabet"),
    (r"^youtube$", "youtube"),
    (r"^twitter$", "twitter"),
    (r"^tiktok$", "tiktok"),
    (r"foreign,? commonwealth (and )?development office|^fcdo$", "fcdo"),
    (r"\bsida\b|swedish international development cooperation agency", "sida"),
    (r"global affairs canada", "global-affairs-canada"),
    (r"swiss agency for development and cooperation|^sdc$", "sdc"),
    (r"german (federal )?foreign office", "german-foreign-office"),
    (r"norwegian ministry of foreign affairs", "norway-mfa"),
    (r"european union|european commission|^eu delegation", "european-union"),
    (r"^nato\b", "nato"),
    (r"taipei economic and cultural representative office", "tecro"),
    (r"^united nations$|^un$", "un"),
    (r"^unicef$", "unicef"),
    (r"^who$|^world health organization$", "who"),
    (r"^(international foundation for electoral systems|ifes)$", "ifes"),
    (r"^(national democratic institute|ndi)$", "ndi"),
    (r"^(international republican institute|iri)$", "iri"),
    (r"^internews( network)?$", "internews"),
    (r"^dai( global)?$", "dai"),
    (r"^chemonics( international)?$", "chemonics"),
    (r"^fhi 360( family health international)?$|^family health international$", "fhi360"),
    (r"^freedom house$", "freedomhouse"),
    (r"^johns hopkins", "jhu"),
    (r"^atlantic council$", "atlanticcouncil"),
]
FUNDER_ALIASES = [(re.compile(p), i) for p, i in FUNDER_ALIASES]
AGG_RE = re.compile(r"aggregate|unnamed|\bcategory\b|^other\b|^others\b|^private |^nonfederal|^non-|^undisclosed|"
                    r"^anonymous|^contributions|^individual contributions|^member companies|^bond investors|"
                    r"^venture investors|^founding grants|^corporations|^foundations|^international public agencies|"
                    r"^foreign governments|^multilateral agencies", re.I)


def norm_funder(name):
    s = strip_parens(name)
    s = re.split(r"\s+-\s+", s)[0]  # "USAID - GHSC-PSM contract" -> "USAID"
    s = s.lower().replace("&", " and ")
    s = re.sub(r"[^a-z0-9]+", " ", s)
    s = re.sub(r"^the ", "", s.strip())
    s = re.sub(r"\s+(inc|llc|ltd|co)$", "", s)
    return " ".join(s.split())


def funder_id(name, oid):
    n = norm_funder(name)
    if AGG_RE.search(strip_parens(name) or name):
        return f"{oid}:" + (re.sub(r"[^a-z0-9]+", "-", n).strip("-") or "aggregate"), True
    for rx, fid in FUNDER_ALIASES:
        if rx.search(n):
            return fid, False
    n = re.sub(r"^(u s|us|united states|uk) ", "", n)
    return re.sub(r"[^a-z0-9]+", "-", n).strip("-") or "unknown", False


# --- federal coverage
FED_EXCLUDE = re.compile(r"sub-?awards?|pass-through|paycheck protection|\bppp\b|national endowment for democracy|\bned\b|"
                         r" via (?!u\.?s\.? department)", re.I)
FED_ALL = re.compile(r"u\.?s\.? government|federal government|u\.?s\.? federal|usaid and .*state", re.I)
FED_USAID = re.compile(r"\busaid\b|agency for international development", re.I)
FED_STATE = re.compile(r"department of state|state department|state dept|global engagement center|"
                       r"embassy of the united states|u\.?s\.? embassy", re.I)
FED_OTHER = re.compile(r"department of|national institutes of health|\bnih\b|\bhhs\b|\bcdc\b|defen[cs]e|\barmy\b|\bnavy\b|"
                       r"air force|homeland|\bcisa\b|cybersecurity|\bfema\b|emergency management|customs and border|"
                       r"darpa|national science foundation|drug control policy|voice of america|broadcasting board|"
                       r"millennium challenge|secretary of war|federal agencies", re.I)


def fed_agency(name):
    """Which federal_awards bucket a funder row's money would fall in, or None."""
    if FED_EXCLUDE.search(name):
        return None
    if FED_ALL.search(name):
        return "all"
    if FED_USAID.search(name):
        return "usaid"
    if FED_STATE.search(name):
        return "state"
    if FED_OTHER.search(name):
        return "other"
    return None


def _max_year(years):
    ys = [int(y) for y in re.findall(r"(?:19|20)\d{2}", years or "")]
    return max(ys) if ys else None


# --- kinds
def classify_kind(f, oid):
    """Reclassify a funder row. Owners, founders' endowments and debt are not grants; DAF sponsors are not dark money."""
    if f.get("kind_locked"):
        return
    kind = f.get("kind") or "Unknown"
    name, amt = f.get("name", ""), f.get("amount") or ""
    bare = strip_parens(name) or name
    if kind.startswith("Federal"):
        return
    if DEBT_RE.search(name) or (DEBT_RE.search(amt) and not re.search(r"\d+% own|ownership|\bowner", amt, re.I)):
        f["kind"] = DEBT_KIND
        return
    if kind == OWNER_KIND or OWNER_RE.search(amt + " " + name):
        f["kind"] = OWNER_KIND
        return
    if oid in PRIVATE_FOUNDATIONS and kind == "Individual donor":
        v = f.get("amount_usd")
        if ENDOW_RE.search(name + " " + amt) or (v is not None and v >= 1e9):
            f["kind"] = ENDOW_KIND
            f["kind_note"] = ("Founder's or donor's gift to the foundation's own endowment, not a grant from a funder to "
                              "a grantee.")
            return
    dark = DARK_RE.search(bare)
    if dark:
        why, src = DARK_SOURCES[dark.group(0).lower()]
        f["kind"] = DARK_KIND
        f["kind_note"], f["kind_source"] = why, src
        return
    if DAF_RE.search(bare):
        f["kind"] = DAF_KIND
        f.setdefault("kind_note", DAF_NOTE)
        return
    if kind == OLD_DARK_KIND:  # no source that this is a donor-hiding (c)(4)/LLC
        f["kind"] = funder_kind(bare)
        if f["kind"] in (DARK_KIND, OLD_DARK_KIND):
            f["kind"] = "Unknown"


def split_composite(f):
    """'Meta; Google; TikTok' with no amount (or an amount that applies to 'each') -> one row per funder."""
    name, amt = f.get("name", ""), f.get("amount") or ""
    if MONEY_RE.search(amt) and not re.search(r"\beach\b", amt):
        return [f]
    parts = split_top(name, ";")
    if len(parts) < 2:
        c = split_top(name, ",")
        if len(c) >= 3 and " and " not in name and "&" not in name:
            parts = c
    if len(parts) < 2:
        return [f]
    out = []
    for p in parts:
        g = dict(f, name=p, split_from=name)
        k = funder_kind(strip_parens(p) or p)
        if k != "Unknown" and f.get("kind") in ("Unknown", OLD_DARK_KIND, DAF_KIND, DARK_KIND):
            g["kind"] = k
        out.append(g)
    return out


def _known(f):
    return f.get("amount_usd") is not None or f.get("amount_usd_min") is not None


def merge_funders(rows, oid):
    """One row per funder_id; all sources and the other rows' amounts are kept."""
    groups, order = {}, []
    for f in rows:
        fid = f["funder_id"]
        if f.get("aggregate") and fid in groups:
            fid = f"{fid}-{re.sub(r'[^a-z0-9]+', '-', (f.get('years') or '').lower()).strip('-') or len(order)}"
            f["funder_id"] = fid
        if fid not in groups:
            groups[fid] = []
            order.append(fid)
        groups[fid].append(f)
    out = []
    for fid in order:
        g = groups[fid]
        if len(g) == 1:
            base = g[0]
        else:
            counted = [f for f in g if f.get("counted_in_federal_awards")]
            if counted:
                base = next((f for f in counted if "usaspending.gov" in (f.get("source") or "")), counted[0])
            else:
                base = next((f for f in g if _known(f)), None) or next(
                    (f for f in g if not re.match(r"\s*undisclosed", f.get("amount") or "", re.I)), g[0])
            base = dict(base)
            if base.get("kind") in ("Unknown", None):
                base["kind"] = next((f["kind"] for f in g if f.get("kind") not in ("Unknown", None)), "Unknown")
            if counted and not base.get("counted_in_federal_awards"):
                base["counted_in_federal_awards"] = True
            base["merged"] = [{k: f.get(k) for k in ("name", "kind", "amount", "years", "source", "amount_usd",
                                                    "reported_amount_usd", "amount_note") if f.get(k) not in (None, "")}
                              for f in g if f is not g[0] or f.get("source") != base.get("source")]
            base["merged"] = [x for x in base["merged"] if not (x.get("name") == base.get("name")
                                                               and x.get("amount") == base.get("amount")
                                                               and x.get("source") == base.get("source"))]
        srcs = []
        for f in g:
            for s in [f.get("source")] + list(f.get("sources") or []):
                if s and s not in srcs:
                    srcs.append(s)
        base["sources"] = srcs
        out.append(base)
    return out


AGENCY_LABEL = {"usaid": ("USAID", "usaid_total"), "state": ("State Department", "state_total"),
                "other": ("other federal agencies", "other_total"), "all": ("all federal agencies", "total")}

# Units whose federal awards / 990s are their parent's: the UI should not add them on top of the parent.
PARENT_SCOPE = {
    "dfrlab": ("atlanticcouncil", "Atlantic Council"),
    "asd": (None, "German Marshall Fund of the United States"),
}

BOARD_ROLE_RE = re.compile(r"\bboard\b|\btrustees?\b|\b(co-|vice[- ]?)?chair(man|woman|person)?\b|\bgovernors\b|"
                           r"^director \(since", re.I)
ADVISORY_RE = re.compile(r"advis", re.I)
FORMER_RE = re.compile(r"^former\b|emerit|\buntil\b|stepping down|\bleft in\b|not renewed", re.I)
EXEC_VICE_CHAIR_RE = re.compile(r"vice[- ]?chair(man)? and president", re.I)  # executive title (e.g. Microsoft)


def is_former(role):
    """Role has ended: judged on the title itself, not on career notes in parentheses."""
    if FORMER_RE.search(strip_parens(role)):
        return True
    ends = [int(y) for y in re.findall(r"\b(?:19|20)\d{2}\s?-\s?(?:[A-Z][a-z]+ )?((?:19|20)\d{2})\b", role)]
    return bool(ends) and max(ends) < datetime.date.today().year


GRANTMAKERS = PRIVATE_FOUNDATIONS | {"ned"}
# LittleSis edges checked by hand and found to point the wrong way (org id, other party) -> reason
LITTLESIS_SUSPECT = {
    ("google", "Zagat"): "Google acquired Zagat in 2011; LittleSis records the ownership the wrong way round.",
    ("microsoft", "Ximian"): "Ximian was acquired by Novell, not an owner of Microsoft; the LittleSis edge looks mis-coded.",
}


def audit_littlesis(oid, rec, org, notes):
    """Drop LittleSis 'gave money to' rows that cannot be funding of this org, and say so."""
    keep, dropped = [], []
    for f in rec.get("funders", []):
        if "littlesis.org" not in (f.get("source") or ""):
            keep.append(f)
            continue
        reason = LITTLESIS_SUSPECT.get((oid, f.get("name")))
        if not reason and org.get("category") == "big-tech":
            reason = ("LittleSis records a donation to a for-profit company. That is not a grant and is most likely a "
                      "mis-coded edge (a tax break, deal or sponsorship), so it is not counted as funding.")
        if not reason and oid in GRANTMAKERS:
            reason = (f"{org.get('name') or oid} is a grantmaker. This party looks like one of its grantees or programs, "
                      "so LittleSis probably recorded the grant in the wrong direction.")
        if reason:
            dropped.append(dict(f, reason=reason))
            continue
        v = parse_amount(f.get("amount") or "")[0]
        if f.get("kind") == "Individual donor" and v is not None and v >= 1e6:
            f["confidence"] = "low"
            f["confidence_note"] = "Single LittleSis edge: an individual gift of $1M+ with no other source."
        keep.append(f)
    rec["funders"] = keep
    for (o, name), reason in LITTLESIS_SUSPECT.items():
        if o == oid:
            for r in rec.get("relationships", []):
                if r.get("name") == name and "LittleSis" in (r.get("detail") or ""):
                    r["suspect"] = reason
    if dropped:
        rec["dropped_funders"] = dropped
        bad = {f.get("source") for f in dropped}
        for r in rec.get("relationships", []):
            if r.get("source") in bad:
                r["suspect"] = next(f["reason"] for f in dropped if f.get("source") == r.get("source"))
        notes.append(f"Dropped {len(dropped)} LittleSis 'donor' row(s) that look mis-coded: "
                     + "; ".join(f"{f['name']} ({f.get('amount') or 'no amount'})" for f in dropped)
                     + ". Reason: " + dropped[0]["reason"] + " They are kept under dropped_funders.")


def postprocess(oid, rec, org=None):
    notes = []
    audit_littlesis(oid, rec, org or {}, notes)
    fa = rec.get("federal_awards")
    # federal totals: total is every agency; other_total = total - USAID - State
    if fa:
        tot = fa.get("total")
        if tot is not None:
            fa["other_total"] = round(max(0.0, tot - (fa.get("usaid_total") or 0) - (fa.get("state_total") or 0)), 2)
        else:
            fa["other_total"] = None
        fa["totals_definition"] = ("total = obligations from all federal agencies; usaid_total and state_total are "
                                   "parts of it; other_total = total - usaid_total - state_total")
    parent = PARENT_SCOPE.get(oid)
    rec["federal_awards_scope"] = ("parent" if parent else "self") if fa else None
    rec["parent_org"] = parent[0] if parent else None
    if parent:
        rec["parent_name"] = parent[1]
        rec["financials_scope"] = "parent"
        notes.append(f"Federal awards and Form 990 figures here are the parent's ({parent[1]}), not this unit's; "
                     "do not add them to the parent's totals.")
    # funders
    rows = []
    for f in rec.get("funders", []):
        rows += split_composite(dict(f))
    used_fx = set()
    for f in rows:
        f.setdefault("name", "")
        f.setdefault("amount", "")
        if "amount_usd" in f and "amount_basis" in f:  # hand-set in enrich_orgs_manual.json
            v, basis, vmin = f["amount_usd"], f["amount_basis"], f.get("amount_usd_min")
            if "converted" in basis:
                used_fx |= {c for c in FX if c in basis}
        else:
            v, basis, vmin, curs = parse_amount(f["amount"])
            used_fx |= curs
        f["amount_usd"], f["amount_basis"] = v, basis
        if vmin is not None:
            f["amount_usd_min"] = vmin
        else:
            f.pop("amount_usd_min", None)
        classify_kind(f, oid)
        # a federal agency already in federal_awards is context, not a second amount
        ag = fed_agency(f["name"]) if f.get("kind", "").startswith("Federal") else None
        covered = False
        if ag and fa and "counted_in_federal_awards" not in f:
            key = AGENCY_LABEL[ag][1]
            my = _max_year(f.get("years"))
            covered = (fa.get(key) or 0) > 0 and (my is None or my >= 2008)
        elif "counted_in_federal_awards" in f:
            covered = bool(f["counted_in_federal_awards"])
        f["counted_in_federal_awards"] = covered
        if covered:
            label, key = AGENCY_LABEL[ag or "all"]
            from_usaspending = "usaspending.gov" in (f.get("source") or "") and "obligated (USAspending" in f["amount"]
            if f["amount_usd"] is not None:
                f["reported_amount_usd"] = f["amount_usd"]
            if f.get("amount_usd_min") is not None:
                f["reported_amount_usd_min"] = f.pop("amount_usd_min")
            f["reported_amount_basis"] = f["amount_basis"]
            f["amount_usd"], f["amount_basis"] = None, "counted in federal_awards"
            f["amount_note"] = (f"Same money as federal_awards.{key}; listed for reference only." if from_usaspending else
                                f"Context only, not added: {label} money for this organization is already counted in "
                                f"federal_awards.{key} (${fa.get(key) or 0:,.0f}, USAspending FY2008-FY2026). This "
                                f"figure comes from a different source and period.")
        fid, agg = funder_id(f["name"], oid)
        f["funder_id"] = fid
        if f.get("kind") in ("Unknown", None) and (fid.endswith("-foundation") or fid in PRIVATE_FOUNDATIONS):
            f["kind"] = "Foundation grant"
        if agg:
            f["aggregate"] = True
    rows = merge_funders(rows, oid)
    for f in rows:
        f["count_in_totals"] = bool(f.get("amount_usd") is not None and not f.get("counted_in_federal_awards")
                                    and f.get("kind") not in NON_GRANT_KINDS)
        f.pop("kind_locked", None)
    rec["funders"] = rows
    if used_fx:
        notes.append(FX_NOTE)
    # leaders: {name, role, source, board}
    for l in rec.get("leaders", []):
        l["name"] = (l.get("name") or "").strip()
        l["role"] = (l.get("role") or "").strip()
        l["source"] = l.get("source") or ""
        l["board"] = bool(BOARD_ROLE_RE.search(l["role"]) and not re.search(r"advisory (board|council)|leadership council", l["role"], re.I)
                          and not EXEC_VICE_CHAIR_RE.search(l["role"]))
        if is_former(l["role"]):
            l["former"] = True
        else:
            l.pop("former", None)
    # financial rows carry the filer (name + EIN); rows from the manual file without one get the record's EIN
    for r in rec.get("financials", []):
        if not r.get("entity"):
            r["entity"] = {"name": rec.get("filer_name") or "", "ein": rec.get("ein") or ""}
    if notes:
        rec["confidence_notes"] = " ".join(x for x in [rec.get("confidence_notes") or ""] + notes if x).strip()
    return rec


# ----------------------------------------------------------- corpus level
PERSON_STOP = re.compile(r"foundation|institute|council|endowment|department|agency|university|college|corporation|"
                         r"company|\binc\b|\bllc\b|group|committee|center|centre|office|fund\b|association|network|"
                         r"google|microsoft|usaid|\biri\b|\bndi\b|\bned\b|national|international|bank|partners|capital|"
                         r"security|\bstate\b|government|house|trust|society|media|project|alliance|coalition|forum|"
                         r"program|board|commission|ministry|embassy", re.I)
TITLES = {"dr", "amb", "ambassador", "gen", "general", "hon", "sir", "dame", "mr", "ms", "mrs", "prof", "sen", "rep",
          "jr", "sr", "ii", "iii", "iv", "lord", "lady", "admiral", "adm", "col", "lt"}
LEAD_ROLE_RE = re.compile(r"ceo|president|chair|director|founder|executive|\bhead\b|managing|chief|secretary|treasurer|"
                          r"\bcoo\b|\bcfo\b|trustee|board|principal|governor|owner", re.I)
# Same name, different people (checked by hand); keyed by normalised name -> org ids to drop from the match.
NOT_SAME_PERSON = {}


def person_key(name):
    s = strip_parens(name).lower()
    s = re.sub(r"[^a-z\s'-]", " ", s).replace("'", "")
    toks = [t for t in re.split(r"[\s-]+", s) if t and t not in TITLES]
    if len(toks) < 2:
        return None, ()
    middle = tuple(t[0] for t in toks[1:-1])
    return f"{toks[0]} {toks[-1]}", middle


def compute_interlocks(orgs):
    ties = {}  # key -> list of entries
    for oid, rec in orgs.items():
        for l in rec.get("leaders", []):
            name, role, src = l.get("name", ""), l.get("role", ""), l.get("source", "")
            if not src or not name or re.search(r" and |,|;|/", name) or PERSON_STOP.search(name):
                continue
            if not (l.get("board") or (LEAD_ROLE_RE.search(role) and not ADVISORY_RE.search(role))):
                continue
            k, mid = person_key(name)
            if k:
                ties.setdefault(k, []).append(dict(name=name, mid=mid, id=oid, role=role, source=src,
                                                   board=bool(l.get("board")), former=bool(l.get("former")), ls=None))
        for r in rec.get("relationships", []):
            if r.get("type") != "board" or not r.get("source"):
                continue
            name = r.get("name", "")
            if PERSON_STOP.search(name) or re.search(r" and |,|;|/", name):
                continue
            det = r.get("detail", "")
            pos = re.search(r"position \((.*?)\s*\) at", det)
            role = pos.group(1) if pos else det
            if ADVISORY_RE.search(role):
                continue
            k, mid = person_key(name)
            if k:
                ls = re.search(r"littlesis\.org/(?:person|entities)/(\d+)", r.get("entity_url") or "")
                ties.setdefault(k, []).append(dict(name=name, mid=mid, id=oid, role=role, source=r["source"], board=True,
                                                   former=bool(re.search(r"\bhad a position\b", det)),
                                                   ls=ls.group(1) if ls else None))
    out = []
    for k, es in ties.items():
        es = [e for e in es if e["id"] not in NOT_SAME_PERSON.get(k, ())]
        mids = {e["mid"] for e in es if e["mid"]}
        lss = {e["ls"] for e in es if e["ls"]}
        if len({m[0] for m in mids}) > 1 or len(lss) > 1:
            continue  # different middle initials or different LittleSis people: not provably the same person
        orgs_seen = {}
        for e in es:
            cur = orgs_seen.get(e["id"])
            if not cur or (e["board"] and not cur["board"]):
                orgs_seen[e["id"]] = e
        if len(orgs_seen) < 2:
            continue
        name = max((e["name"] for e in es), key=len)
        kept = list(orgs_seen.values())
        if all(e["ls"] for e in kept) and len({e["ls"] for e in kept}) == 1:
            basis = "same LittleSis person"
        else:
            basis = "same name" + (" and middle initial" if mids else "")
        out.append({"name": name, "match_basis": basis,
                    "orgs": [{"id": e["id"], "role": e["role"], "source": e["source"], "board": e["board"],
                              **({"former": True} if e["former"] else {})}
                             for e in sorted(orgs_seen.values(), key=lambda e: e["id"])]})
    out.sort(key=lambda x: (-len(x["orgs"]), x["name"]))
    return out


def shared_funders(orgs):
    idx = {}
    for oid, rec in orgs.items():
        for f in rec.get("funders", []):
            if f.get("aggregate") or not f.get("funder_id"):  # not yet post-processed (partial run)
                continue
            e = idx.setdefault(f["funder_id"], {"funder_id": f["funder_id"], "name": f["name"], "kinds": [], "orgs": []})
            if oid not in e["orgs"]:
                e["orgs"].append(oid)
            if f.get("kind") and f["kind"] not in e["kinds"]:
                e["kinds"].append(f["kind"])
    out = [e for e in idx.values() if len(e["orgs"]) >= 2]
    out.sort(key=lambda e: (-len(e["orgs"]), e["funder_id"]))
    return out


def main():
    global OFFLINE
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    OFFLINE = "--offline" in sys.argv
    ents = json.loads((DATA / "entities.json").read_text())
    orgs = {o["id"]: o for o in ents["orgs"]}
    manual = json.loads(MANUAL.read_text()) if MANUAL.exists() else {}
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    existing = {}
    if OUT.exists():
        try:
            existing = json.loads(OUT.read_text()).get("orgs", {})
        except Exception:
            existing = {}
    order = [o for o in PRIORITY if o in orgs] + sorted(o for o in orgs if o not in PRIORITY)
    order = [o for o in order if o not in SKIP]
    full_order = list(order)  # output order stays the same on partial runs
    if args:
        order = [o for o in order if o in args]
    result = {k: v for k, v in existing.items() if k in orgs and k not in SKIP}
    for oid in order:
        print(f"[{oid}]", file=sys.stderr)
        try:
            result[oid] = postprocess(oid, enrich(oid, orgs[oid], manual), orgs[oid])
        except Exception as e:  # keep going; previous record (if any) is kept
            print(f"  FAILED {oid}: {e!r}", file=sys.stderr)
            continue
        ordered = {k: result[k] for k in sorted(result, key=lambda k: (full_order + sorted(result)).index(k))}
        tmp = OUT.with_suffix(".tmp")
        tmp.write_text(json.dumps({"generated": now(), "orgs": ordered, "shared_funders": shared_funders(ordered),
                                   "interlocks": compute_interlocks(ordered)}, indent=1, ensure_ascii=False))
        tmp.replace(OUT)
    print(f"wrote {OUT} ({len(result)} orgs)", file=sys.stderr)


if __name__ == "__main__":
    main()
