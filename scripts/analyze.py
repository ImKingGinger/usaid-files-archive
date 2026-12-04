#!/usr/bin/env python3
"""Analysis layer for the USAID files explorer.

Reads (produced by build_data.py):
  site/public/data/docs.json, entities.json, texts.json
Reads if present (produced by enrichment agents; may be partial or missing):
  site/public/data/enriched/orgs.json, people.json, findings.json
Writes:
  site/public/data/analysis.json   compact JSON the Elm UI reads
  site/public/data/usaid.sqlite    SQLite + FTS5 index for ad-hoc work (see scripts/query.py)

Re-runnable: everything is rebuilt from scratch on each run.
Uses networkx / numpy when installed, otherwise small built-in fallbacks.

Usage: python3 scripts/analyze.py [--no-sqlite] [--quiet]
"""
import collections
import datetime
import json
import math
import os
import re
import sqlite3
import sys

try:
    import networkx as nx
except ImportError:  # pragma: no cover
    nx = None

try:  # org keyword patterns, so leads match orgs in text the same way the build does
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from build_data import ORG_RE as BUILD_ORG_RE
except Exception:  # pragma: no cover
    BUILD_ORG_RE = {}

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "site", "public", "data")
ENR = os.environ.get("USAID_ENRICHED_DIR") or os.path.join(DATA, "enriched")
OUT_JSON = os.path.join(DATA, "analysis.json")
OUT_DB = os.path.join(DATA, "usaid.sqlite")

QUIET = "--quiet" in sys.argv


def log(*a):
    if not QUIET:
        print("[analyze]", *a, file=sys.stderr)


# --------------------------------------------------------------------------- io

def load(path, default=None):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        if default is None:
            raise
        log(f"skip {os.path.relpath(path, ROOT)} ({e.__class__.__name__})")
        return default


def to_num(v):
    """Lenient number parse: 1234, "1,234", "$1.2M", None -> float."""
    if v is None:
        return 0.0
    if isinstance(v, bool):
        return 0.0
    if isinstance(v, (int, float)):
        return float(v) if math.isfinite(v) else 0.0
    s = str(v).strip().replace(",", "").replace("$", "")
    m = re.match(r"^(-?\d+(?:\.\d+)?)\s*([kmb]|thousand|million|billion)?", s, re.I)
    if not m:
        return 0.0
    n = float(m.group(1))
    mult = {"k": 1e3, "thousand": 1e3, "m": 1e6, "million": 1e6, "b": 1e9, "billion": 1e9}
    return n * mult.get((m.group(2) or "").lower(), 1)


def month_of(date):
    return date[:7] if date and len(date) >= 7 else None


def quarter_of(month):
    y, m = month.split("-")
    return f"{y}Q{(int(m) - 1) // 3 + 1}"


def month_range(a, b):
    y, m = map(int, a.split("-"))
    out = []
    while f"{y:04d}-{m:02d}" <= b:
        out.append(f"{y:04d}-{m:02d}")
        m += 1
        if m > 12:
            y, m = y + 1, 1
    return out


def norm_name(s):
    s = re.sub(r"\([^)]*\)", " ", s or "")
    s = re.sub(r"[^a-z ]", " ", s.lower())
    return " ".join(s.split())


# ------------------------------------------------------------------ text tools

STOP = set("""
a about above after again against all almost also although am among an and another any anyone anything are aren't around as at
be because been before being below between both but by can can't cannot could couldn't did didn't do does doesn't doing don't done
down during each either else enough etc even ever every few for from further get gets getting go going got had hadn't has hasn't have
haven't having he he'd he'll he's her here here's hers herself him himself his how how's however i i'd i'll i'm i've if in into is
isn't it it's its itself just let let's like made make makes making many may me might more most much must mustn't my myself need
needs no nor not now of off often on once one only or other others otherwise ought our ours ourselves out over own per perhaps
please put quite rather really said same say says see seem seems several shall shan't she she'd she'll she's should shouldn't since
so some something still such than that that's the their theirs them themselves then there there's therefore these they they'd
they'll they're they've thing things this those though through thus to too toward towards under until up upon us use used uses
using very via was wasn't way we we'd we'll we're we've well were weren't what what's whatever when when's where where's whether
which while who who's whom whose why why's will with within without won't would wouldn't yet you you'd you'll you're you've your
yours yourself yourselves within across along already always among another anyway back became become becomes beyond come comes
could e.g i.e eg ie including include includes includes likely less lot lots maybe mostly near new next non often okay ok one two
three four five six seven eight nine ten first second third last least well want wants wanted know think thinks thought take
taken takes look looking great good best better able sure yes no via within also may might one's whose let's re fw fwd
""".split())

JUNK = set("""
gov usaid.gov com org www http https html htm mailto cc bcc subject sent wrote forwarded message original reply replied
pm am eastern daylight standard time est edt pst pdt gmt utc date page pages pdftotext ocr whisper mixed vault google-vault
monday tuesday wednesday thursday friday saturday sunday mon tue tues wed thu thur thurs fri sat sun
january february march april june july august september october november december jan feb mar apr jun jul aug sep sept oct nov dec
thanks thank thx hi hello dear regards best cheers sincerely kind warm warmly hope hoping glad happy delighted sorry apologies
attached attachment attachments link links click email emails mail inbox call calls meeting meetings zoom teams invite invitation
calendar week weeks today tomorrow yesterday morning afternoon evening day days year years month months time times
draft drafts doc docs document documents file files slide slides deck note notes update updates
mr ms mrs dr per cent percent etc x xx xxx xxxx b6 b5 redacted
usaid agency pdf edu mobile desk hesitate scheduler scheduling reserved receiving unsubscribe ladies gentlemen chat
signature sender recipient forward forwarding confidential printing environment cell tel phone fax ext
""".split())

GREET_RE = re.compile(r"\b(?:Hi|Hello|Dear|Hey|Thanks|Thank you|Best|Cheers|Regards|Warmly|Sincerely)[,!]?\s+([A-Z][a-z]{2,})\b"
                      r"|^\s*([A-Z][a-z]{2,})(?:\s+[A-Z][a-z]{2,})?\s*<"
                      r"|@\S+\s+([A-Z][a-z]{2,})\s+[A-Z][a-z']{2,}", re.M)


def boilerplate_lines(texts, min_docs=4):
    """Lines (signatures, disclaimers, letterheads) repeated across many docs."""
    c = collections.Counter()
    for v in texts.values():
        c.update({" ".join(l.lower().split()) for l in v.splitlines() if len(l.strip()) >= 12})
    return {l for l, n in c.items() if n >= min_docs}


def strip_lines(text, bp):
    return "\n".join(l for l in text.splitlines() if " ".join(l.lower().split()) not in bp)

TOKEN_RE = re.compile(r"[a-z][a-z0-9]*(?:[-'][a-z0-9]+)*")
EMAIL_RE = re.compile(r"\S+@\S+")
URL_RE = re.compile(r"(?:https?://|www\.)\S+")
PAGE_RE = re.compile(r"-{3,}\s*page \d+[^\n]*-{3,}", re.I)
HEADER_LINE_RE = re.compile(
    r"^\s*(?:from|to|cc|bcc|sent|date|subject|importance|attachments?)\s*:.*$"
    r"|^.*\b(?:Eastern|Central|Pacific) (?:Daylight|Standard) Time\s*$"
    r"|^.*Google Vault.*$"
    r"|^\s*On .{5,80} wrote:\s*$", re.I | re.M)


def clean_text(text):
    text = PAGE_RE.sub(" ", text)
    text = HEADER_LINE_RE.sub(" ", text)
    text = EMAIL_RE.sub(" ", text)
    text = URL_RE.sub(" ", text)
    return text


def tokens(text, stop):
    toks = TOKEN_RE.findall(text.lower())
    out = []  # keep None placeholders so bigrams don't jump over stopwords
    for t in toks:
        t = t.strip("-'")
        if t.endswith("'s"):
            t = t[:-2]
        if len(t) < 3 or t in stop or t.isdigit() or re.search(r"\d", t):
            out.append(None)
        else:
            out.append(t)
    return out


def term_counts(toks):
    c = collections.Counter(t for t in toks if t)
    for a, b in zip(toks, toks[1:]):
        if a and b and a != b:
            c[a + " " + b] += 1
    return c


# Watchlist (keys are fixed by the UI contract) -> regex, case-insensitive.
WATCHLIST = ["censorship", "misinformation", "disinformation", "malinformation", "MDM", "information integrity",
             "information resilience", "trusted partner", "fact-check", "influencer", "content moderation", "takedown",
             "election", "ukraine", "covid", "civil society", "ad tech", "demonetize"]
WATCH_RE = {
    "censorship": r"\bcensor(?:ship|ed|ing|s)?\b",
    "misinformation": r"\bmis-?information\b",
    "disinformation": r"\bdis-?information\b",
    "malinformation": r"\bmal-?information\b",
    "MDM": r"\bMDM\b",
    "information integrity": r"\binformation\s+integrity\b",
    "information resilience": r"\binformation\s+resilience\b",
    "trusted partner": r"\btrusted[\s-]+partners?\b",
    "fact-check": r"\bfact[\s-]?check(?:s|ed|ing|ers?)?\b",
    "influencer": r"\binfluencers?\b",
    "content moderation": r"\bcontent\s+moderat(?:ion|ors?|ing)\b",
    "takedown": r"\btake[\s-]?downs?\b|\btaken\s+down\b",
    "election": r"\belections?\b|\belectoral\b",
    "ukraine": r"\bukrain(?:e|ian|ians)\b",
    "covid": r"\bcovid(?:-?19)?\b|\bcoronavirus\b|\bpandemic\b",
    "civil society": r"\bcivil\s+society\b",
    "ad tech": r"\bad[\s-]?tech\b|\badvertising\s+technolog",
    "demonetize": r"\bdemoneti[sz](?:e|ed|es|ing|ation)\b",
}
WATCH_RE = {k: re.compile(v, re.I) for k, v in WATCH_RE.items()}

MONEY_RE = re.compile(
    r"(?:US)?\$\s?\d[\d,]*(?:\.\d+)?(?:\s*(?:million|billion|thousand|mn|bn|[MKB])\b)?"
    r"|\b(?:USD|US\$)\s?\d[\d,]*(?:\.\d+)?(?:\s*(?:million|billion|thousand|mn|bn|[MKB])\b)?"
    r"|\b\d[\d,]*(?:\.\d+)?\s*(?:million|billion)\s+(?:dollars|USD)\b", re.I)
AWARD_WORDS = re.compile(r"\b(?:award(?:ed|s)?|grant(?:s|ed|ee)?|cooperative agreement|contract(?:s|or)?|budget(?:s|ed)?|"
                         r"fund(?:s|ed|ing)?|obligat(?:e|ed|ion)|solicitation|NOFO|APS|RFA|RFP|buy-?in|task order|IDIQ)\b", re.I)


# money attributable to USAID: USAID / its units / award instruments near the figure
USAID_NEAR = re.compile(r"\bUSAID\b|\bDRG\b|\bDDI\b|\bOTI\b|\bMission\b|\bthe Agency\b|cooperative agreement|"
                        r"\bawards?\b|\bobligat\w*|\bNOFO\b|\bAPS\b|\btask order\b|\bIDIQ\b|\bbuy-?in\b")
# other funders: figures next to these are usually someone else's money
OTHER_DONOR = re.compile(r"\bMCC\b|Millennium Challenge|\bcompact\b|World Bank|\bIMF\b|\bEU\b|European Union|"
                         r"European Commission|\bADB\b|Asian Development Bank|\bDFID\b|\bFCDO\b|\bGIZ\b|"
                         r"\bBMZ\b|\bJICA\b|\bUNDP\b|\bUNICEF\b|Gates Foundation|Open Society|\bOSF\b|"
                         r"\bPRC\b|\bChina\b|Chinese|Belt and Road|\bRussia\b|Kremlin|\bNED\b|"
                         r"National Endowment for Democracy|\bINL\b|\bINCLE\b|Department of Defense|\bDoD\b|"
                         r"\bGEC\b|Global Engagement Center|ambassador|government of|parliament|pledg\w*|philanthrop\w*|"
                         r"\bIFPIM\b|donors?\b")


def parse_money(s):
    s2 = s.replace("US$", "$").replace("USD", "").replace(",", "").replace("$", "").strip()
    m = re.match(r"(\d+(?:\.\d+)?)\s*(million|billion|thousand|mn|bn|m|k|b)?", s2, re.I)
    if not m:
        return 0.0
    n = float(m.group(1))
    u = (m.group(2) or "").lower()
    return n * {"million": 1e6, "mn": 1e6, "m": 1e6, "billion": 1e9, "bn": 1e9, "b": 1e9,
                "thousand": 1e3, "k": 1e3}.get(u, 1)


INTERNAL_TYPES = {"Email", "Chat log", "Information memo", "Action memo", "Memo", "Briefing", "Meeting notes",
                  "Summary of conclusions", "Discussion paper", "Concept note", "Cable", "Agenda"}


def fmt_money(x):
    if x >= 1e9:
        return f"${x / 1e9:.1f}B"
    if x >= 1e6:
        return f"${x / 1e6:.1f}M"
    if x >= 1e3:
        return f"${x / 1e3:.0f}K"
    return f"${x:.0f}"


# ------------------------------------------------------------ graph fallbacks

def pagerank_simple(adj, alpha=0.85, iters=100):
    nodes = list(adj)
    n = len(nodes)
    pr = {v: 1.0 / n for v in nodes}
    strength = {v: sum(adj[v].values()) for v in nodes}
    for _ in range(iters):
        dangling = sum(pr[v] for v in nodes if strength[v] == 0)
        new = {v: (1 - alpha) / n + alpha * dangling / n for v in nodes}
        for v in nodes:
            if strength[v]:
                for u, w in adj[v].items():
                    new[u] += alpha * pr[v] * w / strength[v]
        pr = new
    return pr


def betweenness_simple(adj):
    """Brandes, unweighted, normalized like networkx (undirected)."""
    bc = {v: 0.0 for v in adj}
    for s in adj:
        stack, pred, sigma, dist = [], {v: [] for v in adj}, dict.fromkeys(adj, 0), {}
        sigma[s], dist[s] = 1, 0
        q = collections.deque([s])
        while q:
            v = q.popleft()
            stack.append(v)
            for w in adj[v]:
                if w not in dist:
                    dist[w] = dist[v] + 1
                    q.append(w)
                if dist[w] == dist[v] + 1:
                    sigma[w] += sigma[v]
                    pred[w].append(v)
        delta = dict.fromkeys(adj, 0.0)
        while stack:
            w = stack.pop()
            for v in pred[w]:
                delta[v] += sigma[v] / sigma[w] * (1 + delta[w])
            if w != s:
                bc[w] += delta[w]
    n = len(adj)
    scale = 1.0 / ((n - 1) * (n - 2)) if n > 2 else 1.0
    return {v: b * scale for v, b in bc.items()}  # undirected: /2 then *2/((n-1)(n-2))


def label_propagation_simple(adj):
    lab = {v: v for v in adj}
    for _ in range(30):
        changed = False
        for v in sorted(adj):
            if not adj[v]:
                continue
            score = collections.Counter()
            for u, w in adj[v].items():
                score[lab[u]] += w
            best = max(sorted(score), key=lambda k: score[k])
            if best != lab[v]:
                lab[v], changed = best, True
        if not changed:
            break
    groups = collections.defaultdict(set)
    for v, l in lab.items():
        groups[l].add(v)
    return list(groups.values())


# ======================================================================== main

def main():
    docs_list = load(os.path.join(DATA, "docs.json"))
    ents = load(os.path.join(DATA, "entities.json"))
    texts = load(os.path.join(DATA, "texts.json"))
    e_orgs = load(os.path.join(ENR, "orgs.json"), {}).get("orgs", {}) or {}
    e_people = load(os.path.join(ENR, "people.json"), {}).get("people", {}) or {}
    e_findings = load(os.path.join(ENR, "findings.json"), {}).get("findings", []) or []
    if isinstance(e_orgs, list):
        e_orgs = {o.get("id"): o for o in e_orgs if isinstance(o, dict) and o.get("id")}
    if isinstance(e_people, list):
        e_people = {p.get("name"): p for p in e_people if isinstance(p, dict) and p.get("name")}
    log(f"{len(docs_list)} docs, {len(ents['people'])} people, {len(ents['orgs'])} orgs, "
        f"enriched: {len(e_orgs)} orgs, {len(e_people)} people, {len(e_findings)} findings")

    docs = {d["id"]: d for d in docs_list}
    people = {p["id"]: p for p in ents["people"]}
    orgs = {o["id"]: o for o in ents["orgs"]}
    pname = {pid: p["name"] for pid, p in people.items()}
    oname = {oid: o["name"] for oid, o in orgs.items()}
    dmonth = {d["id"]: month_of(d.get("date", "")) for d in docs_list}

    # ---- person -> docs
    person_docs = {}
    for pid, p in people.items():
        s = set(p.get("headerDocs", [])) | set(p.get("mentionDocs", [])) | set(p.get("sent", [])) | set(p.get("received", []))
        person_docs[pid] = {d for d in s if d in docs}
    for d in docs_list:
        for pid in d.get("people", []):
            if pid in person_docs:
                person_docs[pid].add(d["id"])
    org_docs = {oid: {d for d in o.get("docs", []) if d in docs} for oid, o in orgs.items()}
    for d in docs_list:
        for oid in d.get("orgs", []):
            org_docs.setdefault(oid, set()).add(d["id"])

    def primary_org(pid):
        o = people[pid].get("orgs") or []
        return o[0] if o else None

    def is_usaid(pid):
        return "usaid" in (people[pid].get("orgs") or [])

    # ---- months
    dated = sorted(m for m in dmonth.values() if m)
    start = max(dated[0], "2019-01") if dated else "2021-01"
    months_all = month_range(dated[0], dated[-1]) if dated else []
    window = month_range(start, dated[-1]) if dated else []  # baseline window for z-scores

    # ================================================================ graph
    adj = {pid: {} for pid in people}
    edge_docs = {}
    for e in ents.get("edges", []):
        a, b = e["a"], e["b"]
        if a not in adj or b not in adj or a == b:
            continue
        ds = sorted(set(e.get("docs", [])))
        key = tuple(sorted((a, b)))
        edge_docs[key] = sorted(set(edge_docs.get(key, [])) | set(ds))
    for (a, b), ds in edge_docs.items():
        adj[a][b] = adj[b][a] = len(ds)

    if nx:
        G = nx.Graph()
        G.add_nodes_from(adj)
        for (a, b), ds in edge_docs.items():
            G.add_edge(a, b, weight=len(ds), dist=1.0 / len(ds))
        bet = nx.betweenness_centrality(G, weight="dist", normalized=True)
        pr = nx.pagerank(G, weight="weight") if G.number_of_edges() else {v: 1 / len(adj) for v in adj}
        try:
            comms = nx.community.louvain_communities(G, weight="weight", seed=42, resolution=1.0)
        except Exception:
            comms = list(nx.community.greedy_modularity_communities(G, weight="weight"))
        log("graph: networkx")
    else:
        bet = betweenness_simple(adj)
        pr = pagerank_simple(adj)
        comms = label_propagation_simple(adj)
        log("graph: built-in fallback")

    # communities: real ones (size>=2) sorted by size; isolates pooled in one bucket
    real = sorted([sorted(c) for c in comms if len(c) >= 2], key=lambda c: (-len(c), c[0]))
    isolates = sorted(v for c in comms if len(c) < 2 for v in c)
    comm_of = {}
    for i, c in enumerate(real):
        for v in c:
            comm_of[v] = i
    iso_id = len(real)
    for v in isolates:
        comm_of[v] = iso_id

    # brokerage: open pairs of neighbours (not linked to each other) whose primary orgs differ
    brokerage = {}
    for v in adj:
        nb = list(adj[v])
        cnt = 0
        for i in range(len(nb)):
            oi = primary_org(nb[i])
            for j in range(i + 1, len(nb)):
                if nb[j] not in adj[nb[i]] and primary_org(nb[j]) != oi:
                    cnt += 1
        brokerage[v] = cnt

    people_metrics = {}
    for pid in people:
        ms = sorted(dmonth[d] for d in person_docs[pid] if dmonth.get(d))
        people_metrics[pid] = {
            "degree": len(adj[pid]),
            "weighted_degree": sum(adj[pid].values()),
            "betweenness": round(bet.get(pid, 0.0), 6),
            "pagerank": round(pr.get(pid, 0.0), 6),
            "community": comm_of.get(pid, iso_id),
            "brokerage": brokerage[pid],
            "first": ms[0] if ms else "",
            "last": ms[-1] if ms else "",
        }

    # ================================================================ text
    name_tokens = set()
    for p in people.values():
        for t in re.findall(r"[a-z]+", p["name"].lower()):
            if len(t) >= 3:
                name_tokens.add(t)
    # keep name tokens that are also real vocabulary out of the stop list
    name_tokens -= {"rice", "young", "white", "black", "green", "brown", "will", "may", "hope", "love", "king", "power",
                    "rose", "law", "cook", "page", "bell", "hill", "wood", "media", "fair", "lane", "price", "west", "north",
                    "south", "east", "long", "little", "bond", "frank", "grant", "lead", "stone", "chase", "rich", "street",
                    "mission", "best", "said", "new", "information", "digital", "data", "global"}
    # first names seen in greetings / sign-offs / address lines, if nearly always capitalised in the corpus
    cap, low = collections.Counter(), collections.Counter()
    for v in texts.values():
        for w in re.findall(r"\b[A-Za-z][a-z]{2,}\b", v):
            (cap if w[0].isupper() else low)[w.lower()] += 1
    for v in texts.values():
        for m in GREET_RE.finditer(v):
            w = (m.group(1) or m.group(2) or m.group(3) or "").lower()
            if w and cap[w] >= 0.9 * (cap[w] + low[w]):
                name_tokens.add(w)
    name_tokens -= {"usaid", "meta", "google", "youtube", "twitter", "russia", "ukraine", "china", "burma", "team",
                    "council", "democracy", "facebook", "microsoft", "whatsapp", "telegram", "tiktok", "africa", "asia",
                    "europe", "philippines", "indonesia", "kenya", "nepal", "moldova", "sahel", "niger", "mali"}
    stop_all = STOP | JUNK | name_tokens
    bp = boilerplate_lines(texts)
    for t in list(stop_all):
        if "'" in t:
            stop_all.add(t.replace("'", ""))

    doc_terms = {}
    watch_docs = {w: set() for w in WATCHLIST}
    money_rows = []
    for did in docs:
        raw = texts.get(did, "") or ""
        body = clean_text(strip_lines(raw, bp))
        doc_terms[did] = term_counts(tokens(body, stop_all))
        title = docs[did].get("title", "")
        for w, rx in WATCH_RE.items():
            if rx.search(raw) or rx.search(title):
                watch_docs[w].add(did)
        for m in MONEY_RE.finditer(raw):
            amt = parse_money(m.group(0))
            if amt < 1000:
                continue
            ctx = " ".join(raw[max(0, m.start() - 160): m.end() + 160].split())
            near = raw[max(0, m.start() - 100): m.end() + 100]
            near_wide = raw[max(0, m.start() - 250): m.end() + 250]
            money_rows.append({"doc": did, "text": " ".join(m.group(0).split()), "amount": amt, "context": ctx,
                               "award_words": bool(AWARD_WORDS.search(near)),
                               "usaid_near": bool(USAID_NEAR.search(near_wide)),
                               "other_donor": (OTHER_DONOR.search(raw[max(0, m.start() - 200): m.end() + 200]) or [None])[0],
                               "pos": m.start()})
    N = len(docs)
    df = collections.Counter()
    for c in doc_terms.values():
        df.update(c.keys())
    total = collections.Counter()
    for c in doc_terms.values():
        total.update(c)

    def good_term(t):
        return df[t] >= 3 and df[t] <= 0.6 * N

    idf = {t: math.log(N / df[t]) for t in df}
    overall = sorted((t for t in total if good_term(t)), key=lambda t: (-total[t] * (1.3 if " " in t else 1), t))
    terms_overall = [{"term": t, "count": total[t]} for t in overall[:120]]

    q_docs = collections.defaultdict(list)
    for did, m in dmonth.items():
        if m:
            q_docs[quarter_of(m)].append(did)
    by_quarter = {}
    for q in sorted(q_docs):
        ds = q_docs[q]
        tf, qdf = collections.Counter(), collections.Counter()
        for did in ds:
            c = doc_terms[did]
            wsum = sum(c.values()) or 1
            for t, n in c.items():
                tf[t] += n / wsum
                qdf[t] += 1
        min_docs = 2 if len(ds) >= 4 else 1
        scored = []
        for t, v in tf.items():
            if not good_term(t) or qdf[t] < min_docs:
                continue
            share = qdf[t] / df[t]  # how concentrated the term is in this quarter
            s = (v / len(ds)) * idf[t] * (0.5 + share) * 1000
            if " " in t:
                s *= 1.25
            scored.append((s, t))
        scored.sort(reverse=True)
        by_quarter[q] = [{"term": t, "score": round(s, 3)} for s, t in scored[:25]]

    term_series = {}
    for w in WATCHLIST:
        c = collections.Counter(dmonth[d] for d in watch_docs[w] if dmonth.get(d))
        term_series[w] = {m: c[m] for m in sorted(c)}

    # ================================================================ monthly
    monthly = []
    for m in months_all:
        ds = [d for d in docs if dmonth[d] == m]
        bt = collections.Counter(docs[d]["type"] for d in ds)
        bo = collections.Counter(o for d in ds for o in docs[d].get("orgs", []))
        monthly.append({"month": m, "docs": len(ds), "by_type": dict(bt.most_common()), "by_org": dict(bo.most_common(12))})

    # ================================================================ orgs
    pair_docs = collections.defaultdict(set)
    for did, d in docs.items():
        os_ = sorted(set(d.get("orgs", [])))
        for i in range(len(os_)):
            for j in range(i + 1, len(os_)):
                pair_docs[(os_[i], os_[j])].add(did)
    cooc = []
    for (a, b), ds in pair_docs.items():
        if len(ds) < 2:
            continue
        lift = len(ds) * N / (len(org_docs[a]) * len(org_docs[b]))
        cooc.append({"a": a, "b": b, "docs": len(ds), "lift": round(lift, 3)})
    cooc.sort(key=lambda r: (-r["docs"], -r["lift"]))
    cooc = cooc[:400]
    org_pairs_monthly = {}
    for r in cooc:
        if r["docs"] < 3:
            continue
        c = collections.Counter(dmonth[d] for d in pair_docs[(r["a"], r["b"])] if dmonth.get(d))
        if c:
            org_pairs_monthly[f"{r['a']}|{r['b']}"] = {m: c[m] for m in sorted(c)}

    # ================================================================ spikes
    def spike_scan(series_docs, kind, min_count=3):
        out = []
        for ent, ds in series_docs.items():
            c = collections.defaultdict(list)
            for d in ds:
                if dmonth.get(d) and dmonth[d] >= window[0]:
                    c[dmonth[d]].append(d)
            if sum(len(v) for v in c.values()) < 6:
                continue
            vals = [len(c.get(m, [])) for m in window]
            mean = sum(vals) / len(vals)
            sd = math.sqrt(sum((v - mean) ** 2 for v in vals) / len(vals))
            if sd == 0:
                continue
            for m, v in zip(window, vals):
                z = (v - mean) / sd
                if z >= 2 and v >= min_count:
                    out.append({"month": m, "entity": ent, "kind": kind, "count": v, "z": round(z, 2),
                                "docs": sorted(c[m])[:20]})
        return out

    spikes = []
    spikes += spike_scan(org_docs, "org")
    spikes += spike_scan({pid: ds for pid, ds in person_docs.items() if len(ds) >= 6}, "person")
    spikes += spike_scan(watch_docs, "term")
    spikes.sort(key=lambda s: (-s["z"], -s["count"]))

    # ================================================================ money vs attention
    def enr_org(oid):
        o = e_orgs.get(oid) or {}
        return o if isinstance(o, dict) else {}

    def award_block(oid):
        """enriched/orgs.json federal_awards: {total, usaid_total, state_total, by_year: [{year, agency,
        amount}], top, recipient_match, source}, or null when no USAspending recipient was matched."""
        fa = enr_org(oid).get("federal_awards")
        return fa if isinstance(fa, dict) else None

    def awards(oid):
        fa = award_block(oid)
        if not fa:
            return 0.0, 0.0
        rows = [r for r in fa.get("by_year") or [] if isinstance(r, dict)]
        usaid = to_num(fa.get("usaid_total")) if fa.get("usaid_total") is not None else \
            sum(to_num(r.get("amount")) for r in rows if str(r.get("agency", "")).upper().startswith(("USAID", "AGENCY FOR INT")))
        total = to_num(fa.get("total")) if fa.get("total") is not None else sum(to_num(r.get("amount")) for r in rows)
        return usaid, max(total, usaid)

    def award_note(oid):
        fa = award_block(oid) or {}
        st = to_num(fa.get("state_total"))
        note = f" State Dept: {fmt_money(st)}." if st else ""
        if fa.get("recipient_match"):
            note += f" USAspending recipient match: {fa['recipient_match']}."
        return note

    org_people = collections.defaultdict(set)
    for pid, p in people.items():
        for o in p.get("orgs") or []:
            org_people[o].add(pid)
    for oid, o in orgs.items():
        org_people[oid] |= {p for p in o.get("people", []) if p in people}

    # people who are on message headers for an org even though their address is another org's: a stated
    # role naming it ("YouTube Manager, Gov Affairs" on a google.com address)
    org_people_roles = collections.defaultdict(set)
    for oid in orgs:
        rx = BUILD_ORG_RE.get(oid) or re.compile(r"\b" + re.escape(oname[oid].split(" (")[0]) + r"\b")
        for pid, p in people.items():
            if p.get("headerDocs") and any(rx.search(r.get("title") or "") for r in p.get("roles") or []):
                org_people_roles[oid].add(pid)
    # recipient addresses at the org's domains that build_data could not tie to a named person
    org_addr_docs = collections.defaultdict(set)
    dom_org = {dm: oid for oid, o in orgs.items() for dm in o.get("domains", [])}
    for d in docs_list:
        for a in d.get("toAddrs") or []:
            dm = a.split("@", 1)[-1].split(" ")[0].lower()
            if dm in dom_org:
                org_addr_docs[dom_org[dm]].add(d["id"])

    money_vs = []
    for oid in sorted(orgs):
        ua, fa = awards(oid)
        money_vs.append({"org": oid, "usaid_awards": round(ua, 2), "federal_awards": round(fa, 2),
                         "doc_count": len(org_docs.get(oid, ())), "people": len(org_people[oid])})
    money_vs.sort(key=lambda r: (-r["usaid_awards"], -r["federal_awards"], -r["doc_count"]))

    # ================================================================ brokers / bridges
    brokers = []
    for pid in sorted(adj, key=lambda v: -bet.get(v, 0))[:30]:
        if bet.get(pid, 0) <= 0:
            break
        oc = collections.Counter(primary_org(u) for u in adj[pid] if primary_org(u))
        own = set(people[pid].get("orgs") or [])
        bridged = [o for o, _ in oc.most_common() if o not in own]
        brokers.append({"person": pid, "betweenness": round(bet[pid], 6), "orgs_bridged": bridged[:12]})

    ext = []
    for pid, p in people.items():
        po = p.get("orgs") or []
        if not po or "usaid" in po:
            continue
        contacts = [u for u in adj[pid] if is_usaid(u)]
        if not contacts:
            continue
        ds = set()
        for u in contacts:
            ds |= set(edge_docs[tuple(sorted((pid, u)))])
        ext.append({"person": pid, "org": po[0], "usaid_contacts": len(contacts), "docs": len(ds)})
    ext.sort(key=lambda r: (-r["usaid_contacts"], -r["docs"]))

    # ================================================================ leads
    leads = []

    def add_lead(kind, title, detail, score, evid, ppl=(), ogs=()):
        evid = [d for d in dict.fromkeys(evid) if d in docs]
        if not evid:
            return
        leads.append({"title": title, "detail": detail, "score": round(float(score), 3), "kind": kind,
                      "evidence_docs": evid[:12],
                      "entities": {"people": [p for p in dict.fromkeys(ppl) if p in people],
                                   "orgs": [o for o in dict.fromkeys(ogs) if o in orgs]}})

    def by_date(ds):
        return sorted(ds, key=lambda d: (docs[d].get("date") or "9999", d))

    money_docs = collections.defaultdict(list)
    for r in money_rows:
        money_docs[r["doc"]].append(r)

    # (money) orgs with federal / USAID money that also show up in the documents
    has_enriched_money = any(r["usaid_awards"] or r["federal_awards"] for r in money_vs)
    for r in money_vs:
        oid = r["org"]
        if oid in ("usaid", "state", "gec", "nsc", "dod", "dhs", "cdc", "cisa", "ostp", "gmail") or orgs[oid]["category"] == "usg":
            continue
        ua, fa = r["usaid_awards"], r["federal_awards"]
        ods = org_docs.get(oid, set())
        if not ods:
            continue
        policy = [d for d in ods if docs[d]["type"] in ("Email", "Chat log", "Information memo", "Action memo", "Memo",
                                                         "Briefing", "Meeting notes", "Summary of conclusions",
                                                         "Discussion paper")]
        if ua > 0 or fa > 0:
            score = 0.4 + 0.03 * math.log10(1 + ua + fa * 0.2) + 0.015 * min(len(policy), 15)
            ev = sorted(set(policy) & set(money_docs)) + by_date(policy)
            add_lead("money", f"{oname[oid]}: {fmt_money(ua)} USAID / {fmt_money(fa)} federal awards, "
                              f"named in {len(policy)} internal discussion docs",
                     f"Enriched award data lists {fmt_money(ua)} in USAID awards ({fmt_money(fa)} all federal) for "
                     f"{oname[oid]}. The corpus mentions it in {len(ods)} documents, {len(policy)} of them emails, chats, "
                     f"memos or briefings.{award_note(oid)} Check whether the same staff who discuss it also manage its awards.",
                     score, ev, [p for p in org_people[oid]][:6], [oid, "usaid"])
        else:
            # fallback until orgs.json exists: implementer orgs named next to award / budget language
            hits = [d for d in ods if any(m["award_words"] for m in money_docs.get(d, []))]
            if len(hits) >= 2 and orgs[oid]["category"] in ("ngo", "contractor", "academic", "media", "philanthropy"):
                why = ("enriched/orgs.json has no entry for it" if oid not in e_orgs else
                       "enriched/orgs.json found no USAspending recipient for it" if not award_block(oid) else
                       "its USAspending totals in enriched/orgs.json are $0")
                add_lead("money", f"{oname[oid]} appears next to dollar amounts and award language in {len(hits)} docs",
                         f"{oname[oid]} is named in {len(ods)} documents; {len(hits)} of them also quote dollar amounts "
                         f"near words like award, grant, budget or funding; {why}.",
                         0.45 + 0.04 * min(len(hits), 10), by_date(hits), [], [oid, "usaid"])

    # (money) single docs with the largest award-language amounts
    # program-scale amounts only: macro figures (GDP, sovereign funds) are usually > $5B
    prog_re = re.compile(r"USAID|DRG|program|activit|award|grant|fund|budget|obligat|FY ?\d\d", re.I)
    macro_re = re.compile(r"\b(?:debt|loan|GDP|stake|invest\w*|export\w*|bribe\w*|mine|mining|royal|wealth|"
                          r"career|totaling over|market cap|revenue|lawsuit|fine[sd]?)\b", re.I)
    big = sorted((r for r in money_rows if r["award_words"] and r["usaid_near"] and not r["other_donor"]
                  and r["amount"] <= 5e9 and prog_re.search(r["context"]) and not macro_re.search(r["context"])),
                 key=lambda r: -r["amount"])
    seen = set()
    top_money_docs = []
    for r in big:
        if r["doc"] in seen:
            continue
        seen.add(r["doc"])
        top_money_docs.append(r)
    md_sorted = sorted(money_docs, key=lambda d: (-sum(1 for r in money_docs[d] if r["award_words"]),
                                                  -max(r["amount"] for r in money_docs[d])))
    if md_sorted:
        sample = "; ".join(f"{docs[d]['id']}: {', '.join(dict.fromkeys(r['text'] for r in money_docs[d]))[:80]}"
                           for d in md_sorted[:4])
        add_lead("money", f"{len(money_docs)} documents quote dollar amounts; {len(md_sorted[:12])} densest listed",
                 f"Regex for $ amounts (>= $1,000) found {len(money_rows)} mentions in {len(money_docs)} docs. Densest "
                 f"with award/budget wording: {sample}. Query: query.py sql \"select * from money_mentions order by "
                 f"amount desc\".", 0.7, md_sorted[:12])
    person_rx = {}
    for pid, p in people.items():
        if len(p["name"].split()) >= 2:
            person_rx[pid] = re.compile(r"\b" + r"\s+".join(map(re.escape, p["name"].split())) + r"\b")

    def entities_near(did, pos, span=500):
        """People and orgs named within `span` chars of a quote, not everything in a long document."""
        win = (texts.get(did) or "")[max(0, pos - span): pos + span]
        ppl = [pid for pid in docs[did].get("people", []) if pid in person_rx and person_rx[pid].search(win)]
        ogs = [oid for oid in docs[did].get("orgs", []) if oid in BUILD_ORG_RE and BUILD_ORG_RE[oid].search(win)]
        return ppl, ogs

    for r in top_money_docs[:4]:
        d = docs[r["doc"]]
        ppl, ogs = entities_near(r["doc"], r["pos"])
        add_lead("money", f"{r['text']} in {d['type'].lower()} \"{d['title'][:70]}\"",
                 f"Context: \"...{r['context'][:300]}...\" Picked because USAID or award wording is within 250 "
                 f"characters and no other funder (MCC, World Bank, EU, etc.) is named within 200.",
                 0.5 + 0.03 * math.log10(r["amount"]), [r["doc"]], ppl[:6], ogs[:6])

    # (money) pitch arcs: an outside org's concept note / proposal / call, with its correspondence around it
    pitch_re = re.compile(r"concept|proposal|call for|pitch|white paper", re.I)
    for oid, o in orgs.items():
        if oid in ("usaid", "gmail") or o["category"] in ("usg",):
            continue
        keys = {oid.lower()} | {o["name"].split(" (")[0].lower()}
        pitch = [d for d in org_docs.get(oid, ()) if (docs[d]["type"] in ("Concept note", "Call for partners")
                                                       or pitch_re.search(docs[d]["title"]))
                 and any(k in docs[d]["title"].lower() for k in keys)]
        if not pitch:
            continue
        corr = [d for d in org_docs[oid] if docs[d]["type"] in ("Email", "Chat log")
                and (set(docs[d].get("people", [])) & (org_people[oid] | org_people_roles[oid])
                     or any(k in docs[d]["title"].lower() for k in keys))]
        add_lead("money", f"{o['name']} pitch to USAID: {len(pitch)} concept/proposal docs, {len(corr)} related emails",
                 f"Docs where {o['name']} appears in the title of a concept note, proposal or call: "
                 f"{', '.join(by_date(pitch))}. {len(corr)} emails/chats involve its staff or name it in the subject. Read the sequence "
                 f"(first contact, meeting, concept, follow-up) and check award databases for any resulting money.",
                 0.55 + 0.03 * min(len(corr), 8) + 0.03 * len(pitch), by_date(set(pitch) | set(corr)),
                 sorted(org_people[oid] | org_people_roles[oid], key=lambda v: -len(person_docs[v]))[:5], [oid, "usaid"])

    # (language) vocabulary shift: disinformation/MDM -> information integrity/resilience
    old_t, new_t = ["disinformation", "misinformation", "MDM"], ["information integrity", "information resilience"]
    qs = sorted(q_docs)
    share = {}
    for q in qs:
        ds = set(q_docs[q])
        o = len(ds & set().union(*(watch_docs[t] for t in old_t)))
        n = len(ds & set().union(*(watch_docs[t] for t in new_t)))
        share[q] = (o, n, len(ds))
    cross = next((q for q in qs if share[q][2] >= 5 and share[q][1] >= 0.75 * share[q][0] > 0), None)
    overtake = next((q for q in qs if share[q][2] >= 5 and share[q][1] > share[q][0]
                     and all(share[r][1] >= share[r][0] for r in qs if r > q and share[r][2] >= 5)), None)
    first_new = by_date([d for t in new_t for d in watch_docs[t] if dmonth.get(d)])
    if first_new:
        q_line = ", ".join(f"{q}: {share[q][0]} old / {share[q][1]} new of {share[q][2]}" for q in qs if share[q][2] >= 5)
        # docs that use both vocabularies (where the rename may be discussed)
        both = [d for d in docs if d in set().union(*(watch_docs[t] for t in new_t))
                and d in set().union(*(watch_docs[t] for t in old_t))]
        both_dense = sorted(both, key=lambda d: -(doc_terms[d].get("information integrity", 0)
                                                     + doc_terms[d].get("integrity", 0)))
        rename = [d for d in by_date(both) if re.search(
            r"renam\w*|rebrand\w*|terminolog\w*|new name|(?:the|this) term\b|instead of|move away from|framing|nomenclature",
            texts.get(d, ""), re.I)]
        internal_new = [d for d in first_new if docs[d]["type"] in INTERNAL_TYPES]
        add_lead("language", "Vocabulary shift from \"disinformation/MDM\" to \"information integrity/resilience\""
                 + (f" (new terms near parity from {cross}" if cross else "")
                 + (f", ahead from {overtake})" if overtake else (")" if cross else "")),
                 f"Docs per quarter using old vs new vocabulary: {q_line}. Earliest internal uses of the new terms: "
                 f"{', '.join(internal_new[:3])}. Docs using both that talk about terms/framing/renaming: "
                 f"{', '.join(rename[:6]) or 'none found'}.", 0.85, internal_new[:4] + rename[:6] + both_dense[:2])

    # (language) platform-moderation vocabulary together with platform companies
    platforms = [o for o in orgs if orgs[o]["category"] == "big-tech"]
    mod_terms = ["takedown", "content moderation", "demonetize", "trusted partner", "censorship", "ad tech"]
    for t in mod_terms:
        ds = [d for d in watch_docs[t] if set(docs[d].get("orgs", [])) & set(platforms)]
        if len(ds) >= 2:
            po = collections.Counter(o for d in ds for o in docs[d].get("orgs", []) if o in platforms)
            hits = {d: len(WATCH_RE[t].findall(texts.get(d, ""))) for d in ds}
            ranked = sorted(ds, key=lambda d: (docs[d]["type"] not in INTERNAL_TYPES, -hits[d], d))
            n_int = sum(1 for d in ds if docs[d]["type"] in INTERNAL_TYPES)
            add_lead("language", f"\"{t}\" in {len(ds)} docs that also name platforms ({', '.join(o for o, _ in po.most_common(3))})",
                     f"{len(watch_docs[t])} docs use \"{t}\"; {len(ds)} of them also name a platform company "
                     f"({n_int} are emails/chats/memos/briefings). Evidence lists internal docs first, then by number of "
                     f"matches. Read in context: wording alone doesn't show who asked for what.",
                     0.45 + 0.02 * min(n_int, 12) + 0.01 * min(len(ds), 12)
                     + (0.1 if t in ("takedown", "demonetize", "trusted partner") else 0),
                     ranked, [], [o for o, _ in po.most_common(4)])

    # (broker) external people with many USAID contacts
    seen_org = collections.Counter()
    for r in ext:
        pid = r["person"]
        seen_org[r["org"]] += 1
        if seen_org[r["org"]] > 1 or len(seen_org) > 6:
            continue
        contacts = sorted((u for u in adj[pid] if is_usaid(u)), key=lambda u: -adj[pid][u])
        ds = set()
        for u in contacts:
            ds |= set(edge_docs[tuple(sorted((pid, u)))])
        add_lead("broker", f"{pname[pid]} ({oname.get(r['org'], r['org'])}) shares headers with {r['usaid_contacts']} USAID staff",
                 f"Outside person on message headers with {r['usaid_contacts']} USAID people across {r['docs']} docs. "
                 f"Top contacts: {', '.join(pname[u] for u in contacts[:5])}.",
                 0.5 + 0.04 * min(r["usaid_contacts"], 10) + 0.01 * min(r["docs"], 10), by_date(ds),
                 [pid] + contacts[:4], [r["org"], "usaid"])

    # (broker) top betweenness people bridging orgs
    for b in brokers[:5]:
        pid = b["person"]
        if len(b["orgs_bridged"]) < 2:
            continue
        ds = sorted(person_docs[pid] & set().union(*(org_docs.get(o, set()) for o in b["orgs_bridged"][:4])))
        add_lead("broker", f"{pname[pid]} is a top bridge in the header network (bridges {len(b['orgs_bridged'])} orgs)",
                 f"Betweenness {b['betweenness']:.3f}, {people_metrics[pid]['degree']} contacts, brokerage "
                 f"{brokerage[pid]} open cross-org pairs. Bridged orgs: {', '.join(oname.get(o, o) for o in b['orgs_bridged'][:8])}.",
                 0.4 + min(b["betweenness"] * 2, 0.4), by_date(ds) or by_date(person_docs[pid]),
                 [pid], b["orgs_bridged"][:6])

    # (coordination) months where several entities spike together
    by_month = collections.defaultdict(list)
    for s in spikes:
        by_month[s["month"]].append(s)
    for m, ss in sorted(by_month.items(), key=lambda kv: -sum(s["z"] for s in kv[1]))[:5]:
        if len(ss) < 3:
            continue
        evid = collections.Counter(d for s in ss for d in s["docs"])
        ents_o = [s["entity"] for s in ss if s["kind"] == "org"]
        ents_p = [s["entity"] for s in ss if s["kind"] == "person"]
        ents_t = [s["entity"] for s in ss if s["kind"] == "term"]
        label = lambda s: oname.get(s["entity"]) or pname.get(s["entity"]) or s["entity"]
        parts = "; ".join("%s %d docs (z=%.1f)" % (label(s), s["count"], s["z"]) for s in ss[:8])
        add_lead("coordination", f"{m}: {len(ss)} simultaneous spikes ({', '.join(label(s) for s in ss[:4])})",
                 f"In {m} these all ran >= 2 sd above their own monthly mean: {parts}. "
                 f"Check what event these docs are reacting to.",
                 0.5 + 0.04 * min(len(ss), 8), [d for d, _ in evid.most_common(12)], ents_p, ents_o)

    # (coordination) platform <-> USAID header contacts (people from big-tech on USAID threads)
    for oid in platforms:
        ppl = [r for r in ext if r["org"] == oid]
        if not ppl:
            continue
        ds = set()
        for r in ppl:
            for u in adj[r["person"]]:
                if is_usaid(u):
                    ds |= set(edge_docs[tuple(sorted((r["person"], u)))])
        if len(ds) < 2:
            continue
        add_lead("coordination", f"{oname[oid]} staff on {len(ds)} USAID message headers ({len(ppl)} people)",
                 f"{len(ppl)} people with {oname[oid]} addresses/titles share headers with "
                 f"{len({u for r in ppl for u in adj[r['person']] if is_usaid(u)})} USAID staff. People: "
                 f"{', '.join(pname[r['person']] for r in ppl[:6])}.",
                 0.55 + 0.03 * min(len(ds), 12), by_date(ds), [r["person"] for r in ppl[:6]], [oid, "usaid"])

    # (spike) strongest single-entity spikes (not already covered as a coordination month)
    for s in [s for s in spikes if s["kind"] in ("org", "term")][:6]:
        nm = oname.get(s["entity"]) or s["entity"]
        add_lead("spike", f"{nm}: {s['count']} docs in {s['month']} (z={s['z']})",
                 f"{nm} activity in {s['month']} was {s['z']} sd above its own monthly mean over {window[0]}..{window[-1]}.",
                 0.3 + 0.03 * min(s["z"], 6) + 0.02 * min(s["count"], 10), s["docs"], [], [s["entity"]] if s["kind"] == "org" else [])

    # (gap) orgs heavily discussed but with nobody on headers; and doc dating gaps
    n_gap = 0
    for oid in sorted(orgs, key=lambda o: -len(org_docs.get(o, ()))):
        if oid in ("usaid", "gmail") or orgs[oid]["category"] == "usg":
            continue
        n = len(org_docs.get(oid, ()))
        on_headers = ({p for p in org_people[oid] if people[p].get("headerDocs")} | org_people_roles[oid]
                      or org_addr_docs.get(oid))
        if n >= 10 and not on_headers and n_gap < 6:
            n_gap += 1
            add_lead("gap", f"{oname[oid]} named in {n} docs but no one from it appears on headers",
                     "Discussed often, yet no correspondent is attributed to this org by email domain, by a stated "
                     "role or title, or by a recipient address: contacts may be off-record, redacted, or "
                     "mis-attributed by the extractor.", 0.3 + 0.01 * min(n, 30),
                     by_date(org_docs[oid])[:12], [], [oid])
    undated = [d for d in docs if not dmonth[d]]
    empty = [m for m in month_range("2021-01", "2024-12") if not any(dmonth[d] == m for d in docs)]
    if empty or undated:
        add_lead("gap", f"{len(undated)} undated docs; {len(empty)} empty months in 2021-2024",
                 f"Months with no documents: {', '.join(empty) or 'none'}. Undated docs can't enter time-series "
                 f"analyses; dating them would sharpen spike detection.", 0.3, undated[:12])
    if has_enriched_money:
        for r in money_vs:
            if r["usaid_awards"] >= 1e6 and r["doc_count"] <= 2 and r["org"] != "usaid":
                add_lead("gap", f"{oname[r['org']]}: {fmt_money(r['usaid_awards'])} USAID awards, only {r['doc_count']} docs",
                         "Large funding relationship with almost no footprint in the released records.",
                         0.4, by_date(org_docs.get(r["org"], set())), [], [r["org"]])

    # findings cross-reference: boost leads whose evidence another agent already checked
    finding_docs = collections.defaultdict(list)
    for f in e_findings:
        if not isinstance(f, dict):
            continue
        for ev in f.get("evidence") or []:
            if isinstance(ev, dict) and ev.get("doc"):
                finding_docs[ev["doc"]].append(str(f.get("id", "")))
    for l in leads:
        fids = sorted({fid for d in l["evidence_docs"] for fid in finding_docs.get(d, [])})
        if fids:
            l["detail"] += f" Related checked claims: {', '.join(fids[:6])}."
            l["score"] = round(l["score"] + 0.05, 3)

    leads.sort(key=lambda l: (-l["score"], l["title"]))
    # de-duplicate near-identical evidence sets
    final, seen_ev = [], []
    for l in leads:
        s = set(l["evidence_docs"])
        if any(len(s & t) / max(1, len(s | t)) > 0.8 for t in seen_ev):
            continue
        if l["kind"] == "spike" and any(len(s & t) / max(1, len(s)) > 0.8 for t in seen_ev):
            continue  # already covered by a coordination-month lead
        seen_ev.append(s)
        final.append(l)
    leads = final
    # diversity: each further lead of the same kind loses 0.05 (stored score = this ranking score)
    seen_kind = collections.Counter()
    rank = {}
    for l in leads:
        rank[id(l)] = l["score"] - 0.05 * seen_kind[l["kind"]]
        seen_kind[l["kind"]] += 1
    leads.sort(key=lambda l: (-rank[id(l)], l["title"]))
    for l in leads:
        l["score"] = round(max(rank[id(l)], 0.01), 3)
    leads = leads[:60]
    for i, l in enumerate(leads, 1):
        l_id = {"id": f"L{i:02d}"}
        l_id.update(l)
        leads[i - 1] = l_id

    # ================================================================ communities
    communities = []
    groups = [(i, c) for i, c in enumerate(real)] + ([(iso_id, isolates)] if isolates else [])
    for cid, members in groups:
        oc = collections.Counter(o for v in members for o in (people[v].get("orgs") or []))
        cdocs = set()
        for v in members:
            cdocs |= set(people[v].get("headerDocs", [])) or person_docs[v]
        doc_oc = collections.Counter(o for d in cdocs for o in docs[d].get("orgs", []))
        top_orgs = [o for o, _ in oc.most_common() if o != "usaid"][:3] + [o for o, _ in doc_oc.most_common() if o != "usaid"]
        top_orgs = list(dict.fromkeys(top_orgs))[:6]
        if not top_orgs and oc:
            top_orgs = [oc.most_common(1)[0][0]]
        tf = collections.Counter()
        cdf = collections.Counter()
        for d in cdocs:
            tf.update(doc_terms[d])
            cdf.update(doc_terms[d].keys())
        sc = sorted(((tf[t] * idf[t] * (1.2 if " " in t else 1), t) for t in tf
                     if good_term(t) and cdf[t] >= min(2, len(cdocs))), reverse=True)
        top_terms = [t for _, t in sc[:8]]
        if cid == iso_id and isolates:
            label = "Named only / no header links"
        else:
            lead_org = (oname.get(top_orgs[0], top_orgs[0]) if top_orgs else "USAID")
            label = f"{lead_org} · {top_terms[0] if top_terms else ''}".strip(" ·")
        communities.append({"id": cid, "label": label, "size": len(members),
                            "people": sorted(members, key=lambda v: -people_metrics[v]["weighted_degree"]),
                            "top_orgs": top_orgs, "top_terms": top_terms})

    out = {
        "generated": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat(),
        "people_metrics": people_metrics,
        "communities": communities,
        "monthly": monthly,
        "terms": {"overall": terms_overall, "by_quarter": by_quarter},
        "term_series": term_series,
        "watchlist": WATCHLIST,
        "org_cooccurrence": cooc,
        "org_pairs_monthly": org_pairs_monthly,
        "spikes": spikes[:300],
        "money_vs_attention": money_vs,
        "brokers": brokers,
        "external_bridges": ext,
        "leads": leads,
    }
    tmp = OUT_JSON + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, OUT_JSON)
    log(f"wrote {os.path.relpath(OUT_JSON, ROOT)} ({os.path.getsize(OUT_JSON) / 1024:.0f} KB): "
        f"{len(communities)} communities, {len(spikes)} spikes, {len(leads)} leads")

    if "--no-sqlite" not in sys.argv:
        write_sqlite(docs_list, ents, texts, people_metrics, edge_docs, e_orgs, e_people, e_findings,
                     money_rows, watch_docs, dmonth, org_docs, org_people, out)


# ================================================================== sqlite

def write_sqlite(docs_list, ents, texts, pm, edge_docs, e_orgs, e_people, e_findings, money_rows, watch_docs,
                 dmonth, org_docs, org_people, out):
    tmp = OUT_DB + ".tmp"
    if os.path.exists(tmp):
        os.remove(tmp)
    db = sqlite3.connect(tmp)
    c = db.cursor()
    c.executescript("""
    CREATE TABLE docs(id TEXT PRIMARY KEY, batch INTEGER, title TEXT, type TEXT, date TEXT, month TEXT,
                      source_url TEXT, pages INTEGER, words INTEGER, method TEXT);
    CREATE VIRTUAL TABLE texts USING fts5(doc_id UNINDEXED, title, body, tokenize='porter unicode61');
    CREATE TABLE people(id TEXT PRIMARY KEY, name TEXT, orgs TEXT, primary_org TEXT, n_docs INTEGER,
                        n_sent INTEGER, n_received INTEGER, degree INTEGER, weighted_degree INTEGER,
                        betweenness REAL, pagerank REAL, community INTEGER, brokerage INTEGER,
                        first TEXT, last TEXT, roles TEXT);
    CREATE TABLE orgs(id TEXT PRIMARY KEY, name TEXT, category TEXT, domains TEXT, n_docs INTEGER, n_people INTEGER,
                      usaid_awards REAL, federal_awards REAL, state_awards REAL, enriched TEXT);
    CREATE TABLE doc_people(doc_id TEXT, person_id TEXT, role TEXT, PRIMARY KEY(doc_id, person_id, role));
    CREATE TABLE doc_orgs(doc_id TEXT, org_id TEXT, PRIMARY KEY(doc_id, org_id));
    CREATE TABLE edges(a TEXT, b TEXT, weight INTEGER, docs TEXT, PRIMARY KEY(a, b));
    CREATE TABLE edge_docs(a TEXT, b TEXT, doc_id TEXT);
    CREATE TABLE org_awards(org_id TEXT, year INTEGER, agency TEXT, amount REAL);
    CREATE TABLE org_awards_top(org_id TEXT, rank INTEGER, json TEXT);
    CREATE TABLE org_financials(org_id TEXT, year INTEGER, revenue REAL, expenses REAL, assets REAL,
                                gov_grants REAL, source TEXT);
    CREATE TABLE org_funders(org_id TEXT, name TEXT, kind TEXT, amount REAL, years TEXT, source TEXT);
    CREATE TABLE org_lobbying(org_id TEXT, json TEXT);
    CREATE TABLE person_positions(person_name TEXT, person_id TEXT, org TEXT, title TEXT, start TEXT, "end" TEXT,
                                  source TEXT);
    CREATE TABLE findings(id TEXT PRIMARY KEY, claim TEXT, status TEXT, json TEXT);
    CREATE TABLE finding_evidence(finding_id TEXT, doc_id TEXT, quote TEXT);
    CREATE TABLE finding_entities(finding_id TEXT, kind TEXT, entity TEXT);
    CREATE TABLE money_mentions(doc_id TEXT, text TEXT, amount REAL, award_words INTEGER, context TEXT);
    CREATE TABLE watch_hits(doc_id TEXT, term TEXT, month TEXT);
    CREATE TABLE spikes(month TEXT, entity TEXT, kind TEXT, count INTEGER, z REAL, docs TEXT);
    CREATE TABLE leads(id TEXT PRIMARY KEY, kind TEXT, score REAL, title TEXT, detail TEXT, evidence_docs TEXT,
                       people TEXT, orgs TEXT);
    """)
    for d in docs_list:
        c.execute("INSERT INTO docs VALUES(?,?,?,?,?,?,?,?,?,?)",
                  (d["id"], d.get("batch"), d.get("title"), d.get("type"), d.get("date"), dmonth.get(d["id"]),
                   d.get("sourceUrl"), d.get("pages"), d.get("words"), d.get("method")))
        c.execute("INSERT INTO texts(doc_id, title, body) VALUES(?,?,?)",
                  (d["id"], d.get("title", ""), texts.get(d["id"], "")))
        frm, to = set(d.get("from", [])), set(d.get("to", []))
        for pid in frm:
            c.execute("INSERT OR IGNORE INTO doc_people VALUES(?,?,?)", (d["id"], pid, "sent"))
        for pid in to:
            c.execute("INSERT OR IGNORE INTO doc_people VALUES(?,?,?)", (d["id"], pid, "received"))
        for pid in set(d.get("people", [])) - frm - to:
            c.execute("INSERT OR IGNORE INTO doc_people VALUES(?,?,?)", (d["id"], pid, "named"))
        for oid in set(d.get("orgs", [])):
            c.execute("INSERT OR IGNORE INTO doc_orgs VALUES(?,?)", (d["id"], oid))
    # entity-level sent/received lists can include docs whose header parse missed them
    known = {d["id"] for d in docs_list}
    for p in ents["people"]:
        for role, key in (("sent", "sent"), ("received", "received")):
            for did in p.get(key, []):
                if did in known:
                    c.execute("INSERT OR IGNORE INTO doc_people VALUES(?,?,?)", (did, p["id"], role))
        for did in p.get("mentionDocs", []):
            if did in known and not c.execute("SELECT 1 FROM doc_people WHERE doc_id=? AND person_id=?",
                                              (did, p["id"])).fetchone():
                c.execute("INSERT INTO doc_people VALUES(?,?,?)", (did, p["id"], "named"))

    name_to_pid = {norm_name(p["name"]): p["id"] for p in ents["people"]}
    for p in ents["people"]:
        m = pm[p["id"]]
        n_docs = c.execute("SELECT count(DISTINCT doc_id) FROM doc_people WHERE person_id=?", (p["id"],)).fetchone()[0]
        c.execute("INSERT INTO people VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                  (p["id"], p["name"], ",".join(p.get("orgs") or []), (p.get("orgs") or [None])[0], n_docs,
                   len(p.get("sent", [])), len(p.get("received", [])), m["degree"], m["weighted_degree"],
                   m["betweenness"], m["pagerank"], m["community"], m["brokerage"], m["first"], m["last"],
                   "; ".join(r.get("title", "") for r in p.get("roles", [])[:5])))
    for o in ents["orgs"]:
        eo = e_orgs.get(o["id"]) if isinstance(e_orgs.get(o["id"]), dict) else {}
        fa = eo.get("federal_awards") if isinstance(eo.get("federal_awards"), dict) else {}
        c.execute("INSERT INTO orgs VALUES(?,?,?,?,?,?,?,?,?,?)",
                  (o["id"], o["name"], o.get("category"), ",".join(o.get("domains", [])),
                   len(org_docs.get(o["id"], ())), len(org_people.get(o["id"], ())),
                   to_num(fa.get("usaid_total")), to_num(fa.get("total")), to_num(fa.get("state_total")),
                   json.dumps(eo) if eo else None))
    for (a, b), ds in edge_docs.items():
        c.execute("INSERT INTO edges VALUES(?,?,?,?)", (a, b, len(ds), ",".join(ds)))
        c.executemany("INSERT INTO edge_docs VALUES(?,?,?)", [(a, b, d) for d in ds])

    for oid, eo in e_orgs.items():
        if not isinstance(eo, dict):
            continue
        fa = eo.get("federal_awards") if isinstance(eo.get("federal_awards"), dict) else {}
        for r in fa.get("by_year") or []:
            if isinstance(r, dict):
                c.execute("INSERT INTO org_awards VALUES(?,?,?,?)",
                          (oid, int(to_num(r.get("year"))) or None, r.get("agency"), to_num(r.get("amount"))))
        for i, r in enumerate(fa.get("top") or []):
            c.execute("INSERT INTO org_awards_top VALUES(?,?,?)", (oid, i, json.dumps(r)))
        for r in eo.get("financials") or []:
            if isinstance(r, dict):
                c.execute("INSERT INTO org_financials VALUES(?,?,?,?,?,?,?)",
                          (oid, int(to_num(r.get("year"))) or None, to_num(r.get("revenue")), to_num(r.get("expenses")),
                           to_num(r.get("assets")), to_num(r.get("gov_grants")), str(r.get("source") or "")))
        for r in eo.get("funders") or []:
            if isinstance(r, dict):
                c.execute("INSERT INTO org_funders VALUES(?,?,?,?,?,?)",
                          (oid, r.get("name"), r.get("kind"), to_num(r.get("amount")),
                           json.dumps(r.get("years")) if not isinstance(r.get("years"), str) else r.get("years"),
                           str(r.get("source") or "")))
        if eo.get("lobbying"):
            c.execute("INSERT INTO org_lobbying VALUES(?,?)", (oid, json.dumps(eo["lobbying"])))
    for name, ep in e_people.items():
        if not isinstance(ep, dict):
            continue
        pid = name_to_pid.get(norm_name(name)) or (name if name in pm else None)
        for r in ep.get("positions") or []:
            if isinstance(r, dict):
                c.execute("INSERT INTO person_positions VALUES(?,?,?,?,?,?,?)",
                          (name, pid, r.get("org"), r.get("title"), str(r.get("start") or ""), str(r.get("end") or ""),
                           json.dumps(r.get("source")) if isinstance(r.get("source"), (list, dict)) else r.get("source")))
    for f in e_findings:
        if not isinstance(f, dict):
            continue
        fid = str(f.get("id", ""))
        c.execute("INSERT OR REPLACE INTO findings VALUES(?,?,?,?)", (fid, f.get("claim"), f.get("status"), json.dumps(f)))
        for ev in f.get("evidence") or []:
            if isinstance(ev, dict):
                c.execute("INSERT INTO finding_evidence VALUES(?,?,?)", (fid, ev.get("doc"), ev.get("quote")))
        ents_ = f.get("entities") or {}
        if isinstance(ents_, dict):
            for kind in ("people", "orgs"):
                for e in ents_.get(kind) or []:
                    c.execute("INSERT INTO finding_entities VALUES(?,?,?)", (fid, kind, str(e)))
    c.executemany("INSERT INTO money_mentions VALUES(?,?,?,?,?)",
                  [(r["doc"], r["text"], r["amount"], int(r["award_words"]), r["context"]) for r in money_rows])
    c.executemany("INSERT INTO watch_hits VALUES(?,?,?)",
                  [(d, t, dmonth.get(d)) for t, ds in watch_docs.items() for d in sorted(ds)])
    c.executemany("INSERT INTO spikes VALUES(?,?,?,?,?,?)",
                  [(s["month"], s["entity"], s["kind"], s["count"], s["z"], ",".join(s["docs"])) for s in out["spikes"]])
    c.executemany("INSERT INTO leads VALUES(?,?,?,?,?,?,?,?)",
                  [(l["id"], l["kind"], l["score"], l["title"], l["detail"], ",".join(l["evidence_docs"]),
                    ",".join(l["entities"]["people"]), ",".join(l["entities"]["orgs"])) for l in out["leads"]])
    c.executescript("""
    CREATE INDEX dp_p ON doc_people(person_id); CREATE INDEX do_o ON doc_orgs(org_id);
    CREATE INDEX ed_d ON edge_docs(doc_id); CREATE INDEX mm_d ON money_mentions(doc_id);
    CREATE INDEX wh_t ON watch_hits(term); CREATE INDEX pp_p ON person_positions(person_id);
    """)
    db.commit()
    db.close()
    os.replace(tmp, OUT_DB)
    log(f"wrote {os.path.relpath(OUT_DB, ROOT)} ({os.path.getsize(OUT_DB) / 1e6:.1f} MB)")


if __name__ == "__main__":
    main()
