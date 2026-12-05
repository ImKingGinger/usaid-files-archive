#!/usr/bin/env python3
"""Ask common questions of site/public/data/usaid.sqlite (built by scripts/analyze.py).

  query.py sql "<SQL>"            run any SQL (tables: see `query.py tables`)
  query.py fts "<terms>" [-n N]   full-text search (FTS5 syntax: "exact phrase", a AND b, near(a b, 10), prefix*)
  query.py person "<name|pid>"    metrics, orgs, roles, top contacts, positions, dated doc list
  query.py org "<name|id>"        docs, people, money, co-occurring orgs
  query.py between A B            shared docs of two people (names or pids), or two orgs
  query.py org-money <id>         awards, 990 financials, funders, $ mentions in the docs
  query.py leads [-n N] [kind]    ranked leads from analysis.json
  query.py spikes [-n N] [kind]   activity spikes (org|person|term)
  query.py term "<watchlist term>" monthly doc counts
  query.py doc <docId>            metadata, people by role, orgs, start of text
  query.py tables                 list tables and columns
Add --json to any command for machine-readable output.
"""
import json
import os
import re
import sqlite3
import sys
import textwrap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB = os.path.join(ROOT, "site", "public", "data", "usaid.sqlite")
ANALYSIS = os.path.join(ROOT, "site", "public", "data", "analysis.json")
SITE = "http://localhost:8137/"
SLUGS = os.path.join(ROOT, "site", "public", "data", "slugs.json")

AS_JSON = "--json" in sys.argv
ARGS = [a for a in sys.argv[1:] if a != "--json"]


def org_slug(oid):
    """The org's URL slug (data/slugs.json): its id unless that isn't path-safe."""
    try:
        with open(SLUGS, encoding="utf-8") as f:
            return json.load(f).get("orgs", {}).get(oid, oid)
    except OSError:
        return oid


def pair_path(a, b):
    x, y = sorted((org_slug(a), org_slug(b)))
    return f"network/{x}/{y}/"


def connect():
    if not os.path.exists(DB):
        sys.exit(f"{DB} not found: run python3 scripts/analyze.py first")
    db = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    return db


def rows(db, sql, params=()):
    return [dict(r) for r in db.execute(sql, params).fetchall()]


def table(rs, cols=None, width=60):
    if AS_JSON:
        print(json.dumps(rs, ensure_ascii=False, indent=1))
        return
    if not rs:
        print("(no rows)")
        return
    cols = cols or list(rs[0].keys())
    cell = lambda v: ("" if v is None else (f"{v:.4g}" if isinstance(v, float) else str(v))).replace("\n", " ")[:width]
    w = {c: max(len(c), *(len(cell(r.get(c))) for r in rs)) for c in cols}
    print("  ".join(c.ljust(w[c]) for c in cols))
    print("  ".join("-" * w[c] for c in cols))
    for r in rs:
        print("  ".join(cell(r.get(c)).ljust(w[c]) for c in cols))


def opt(flag, default):
    if flag in ARGS:
        i = ARGS.index(flag)
        v = ARGS[i + 1]
        del ARGS[i:i + 2]
        return type(default)(v)
    return default


def find_person(db, q):
    r = rows(db, "SELECT * FROM people WHERE id=?", (q,))
    if r:
        return r[0]
    r = rows(db, "SELECT * FROM people WHERE lower(name)=lower(?)", (q,))
    if not r:
        r = rows(db, "SELECT * FROM people WHERE name LIKE ? ORDER BY n_docs DESC", (f"%{q}%",))
    if not r:
        sys.exit(f"no person matching {q!r}")
    if len(r) > 1 and not AS_JSON:
        print(f"[{len(r)} matches; using {r[0]['name']} ({r[0]['id']}). Others: "
              + ", ".join(f"{x['name']} ({x['id']})" for x in r[1:8]) + "]\n")
    return r[0]


def find_org(db, q):
    r = rows(db, "SELECT * FROM orgs WHERE id=? OR lower(name)=lower(?)", (q, q))
    if not r:
        r = rows(db, "SELECT * FROM orgs WHERE name LIKE ? OR id LIKE ? ORDER BY n_docs DESC", (f"%{q}%", f"%{q}%"))
    return r[0] if r else None


def money(x):
    if x is None:
        return ""
    x = float(x)
    for d, s in ((1e9, "B"), (1e6, "M"), (1e3, "K")):
        if abs(x) >= d:
            return f"${x / d:.1f}{s}"
    return f"${x:.0f}"


def header(t):
    if not AS_JSON:
        print(f"\n== {t}")


# ------------------------------------------------------------------ commands

def cmd_sql(db):
    table(rows(db, ARGS[1]), width=opt("-w", 80))


def cmd_tables(db):
    out = []
    for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type IN ('table') AND name NOT LIKE 'texts_%' "
                              "AND name NOT LIKE 'sqlite_%' ORDER BY name"):
        cols = [r[1] for r in db.execute(f"PRAGMA table_info('{name}')")]
        n = db.execute(f"SELECT count(*) FROM '{name}'").fetchone()[0]
        out.append({"table": name, "rows": n, "columns": ", ".join(cols)})
    table(out, width=120)


def cmd_fts(db):
    n = opt("-n", 25)
    q = " ".join(ARGS[1:])
    sql = """SELECT t.doc_id AS doc, d.date, d.type, d.title,
             snippet(texts, 2, '[[', ']]', ' … ', 14) AS snippet
             FROM texts t JOIN docs d ON d.id = t.doc_id
             WHERE texts MATCH ? ORDER BY bm25(texts) LIMIT ?"""
    try:
        rs = rows(db, sql, (q, n))
    except sqlite3.OperationalError:
        # not valid FTS5 syntax (punctuation etc.): quote each word
        q = " ".join('"%s"' % w.replace('"', "") for w in q.split())
        rs = rows(db, sql, (q, n))
    total = db.execute("SELECT count(*) FROM texts WHERE texts MATCH ?", (q,)).fetchone()[0]
    if AS_JSON:
        return table(rs)
    print(f"{total} docs match {q!r} (showing {len(rs)}, best first)\n")
    for r in rs:
        print(f"{r['doc']:<18} {r['date'] or '----':<10} {r['type']:<12} {r['title'][:70]}")
        print(textwrap.indent(textwrap.fill(" ".join(r["snippet"].split()), 110), "    "))


def cmd_person(db):
    p = find_person(db, " ".join(ARGS[1:]))
    pid = p["id"]
    contacts = rows(db, """SELECT CASE WHEN a=? THEN b ELSE a END AS pid, weight AS shared_docs, docs
                           FROM edges WHERE a=? OR b=? ORDER BY weight DESC LIMIT 15""", (pid, pid, pid))
    for c in contacts:
        q = db.execute("SELECT name, primary_org FROM people WHERE id=?", (c["pid"],)).fetchone()
        c["name"], c["org"] = q["name"], q["primary_org"]
        c["docs"] = ",".join(c["docs"].split(",")[:4])
    docs = rows(db, """SELECT d.id AS doc, d.date, d.type, group_concat(dp.role) AS role, d.title
                       FROM doc_people dp JOIN docs d ON d.id=dp.doc_id WHERE dp.person_id=?
                       GROUP BY d.id ORDER BY coalesce(nullif(d.date,''),'9999'), d.id""", (pid,))
    pos = rows(db, "SELECT org, title, start, \"end\", source FROM person_positions WHERE person_id=?", (pid,))
    if AS_JSON:
        print(json.dumps({"person": p, "contacts": contacts, "positions": pos, "docs": docs}, indent=1))
        return
    print(f"{p['name']} ({pid})  orgs={p['orgs']}  community={p['community']}  active {p['first']}..{p['last']}")
    print(f"docs={p['n_docs']} sent={p['n_sent']} received={p['n_received']} degree={p['degree']} "
          f"weighted={p['weighted_degree']} betweenness={p['betweenness']:.4f} pagerank={p['pagerank']:.4f} "
          f"brokerage={p['brokerage']}")
    if p["roles"]:
        print(f"titles quoted: {p['roles']}")
    print(f"UI: {SITE}people/{pid}/")
    if pos:
        header("public positions (enriched)")
        table(pos)
    header("top header contacts")
    table(contacts, ["pid", "name", "org", "shared_docs", "docs"])
    header("documents")
    table(docs, width=70)


def cmd_org(db):
    o = find_org(db, " ".join(ARGS[1:]))
    if not o:
        sys.exit("no such org")
    oid = o["id"]
    ppl = rows(db, "SELECT id, name, n_docs, degree FROM people WHERE ','||orgs||',' LIKE ? ORDER BY n_docs DESC",
               (f"%,{oid},%",))
    co = rows(db, """SELECT o2.org_id AS org, count(*) AS docs FROM doc_orgs o1 JOIN doc_orgs o2
                     ON o1.doc_id=o2.doc_id AND o2.org_id<>o1.org_id WHERE o1.org_id=?
                     GROUP BY o2.org_id ORDER BY docs DESC LIMIT 12""", (oid,))
    docs = rows(db, """SELECT d.id AS doc, d.date, d.type, d.title FROM doc_orgs x JOIN docs d ON d.id=x.doc_id
                       WHERE x.org_id=? ORDER BY coalesce(nullif(d.date,''),'9999')""", (oid,))
    if AS_JSON:
        print(json.dumps({"org": o, "people": ppl, "cooccurs": co, "docs": docs}, indent=1))
        return
    print(f"{o['name']} ({oid}) [{o['category']}] docs={o['n_docs']} people={o['n_people']} "
          f"USAID awards={money(o['usaid_awards'])} federal={money(o['federal_awards'])}  UI: {SITE}orgs/{org_slug(oid)}/")
    header("people")
    table(ppl)
    header("co-occurring orgs")
    table(co)
    header("documents")
    table(docs, width=70)


def cmd_between(db):
    a, b = ARGS[1], ARGS[2]
    oa, ob = find_org(db, a), find_org(db, b)
    if oa and ob and not rows(db, "SELECT 1 FROM people WHERE id IN (?,?) OR lower(name) IN (lower(?),lower(?))",
                              (a, b, a, b)):
        rs = rows(db, """SELECT d.id AS doc, d.date, d.type, d.title FROM doc_orgs x JOIN doc_orgs y
                         ON x.doc_id=y.doc_id JOIN docs d ON d.id=x.doc_id WHERE x.org_id=? AND y.org_id=?
                         ORDER BY coalesce(nullif(d.date,''),'9999')""", (oa["id"], ob["id"]))
        pairs = rows(db, """SELECT e.a, pa.name AS a_name, e.b, pb.name AS b_name, e.weight FROM edges e
                            JOIN people pa ON pa.id=e.a JOIN people pb ON pb.id=e.b
                            WHERE (','||pa.orgs||',' LIKE ? AND ','||pb.orgs||',' LIKE ?)
                               OR (','||pa.orgs||',' LIKE ? AND ','||pb.orgs||',' LIKE ?)
                            ORDER BY e.weight DESC LIMIT 30""",
                     (f"%,{oa['id']},%", f"%,{ob['id']},%", f"%,{ob['id']},%", f"%,{oa['id']},%"))
        if not AS_JSON:
            print(f"{oa['name']} <-> {ob['name']}: {len(rs)} docs name both  UI: {SITE}{pair_path(oa['id'], ob['id'])}")
            header("person pairs on shared headers")
        table(pairs)
        header("documents naming both")
        table(rs, width=70)
        return
    pa, pb = find_person(db, a), find_person(db, b)
    rs = rows(db, """SELECT d.id AS doc, d.date, d.type,
                       (SELECT group_concat(role) FROM doc_people WHERE doc_id=d.id AND person_id=?) AS a_role,
                       (SELECT group_concat(role) FROM doc_people WHERE doc_id=d.id AND person_id=?) AS b_role,
                       d.title
                     FROM docs d WHERE d.id IN (SELECT doc_id FROM doc_people WHERE person_id=?)
                                   AND d.id IN (SELECT doc_id FROM doc_people WHERE person_id=?)
                     ORDER BY coalesce(nullif(d.date,''),'9999')""", (pa["id"], pb["id"], pa["id"], pb["id"]))
    common = rows(db, """SELECT p.id, p.name, p.primary_org FROM people p WHERE p.id IN
                           (SELECT CASE WHEN a=? THEN b ELSE a END FROM edges WHERE a=? OR b=?)
                         AND p.id IN (SELECT CASE WHEN a=? THEN b ELSE a END FROM edges WHERE a=? OR b=?)""",
                  (pa["id"],) * 3 + (pb["id"],) * 3)
    if not AS_JSON:
        print(f"{pa['name']} ({pa['id']}) <-> {pb['name']} ({pb['id']}): {len(rs)} shared docs  "
              f"UI: {SITE}between/{min(pa['id'], pb['id'])}/{max(pa['id'], pb['id'])}/")
    table(rs, width=70)
    header(f"{len(common)} common header contacts")
    table(common)


def cmd_org_money(db):
    o = find_org(db, " ".join(ARGS[1:]))
    if not o:
        sys.exit("no such org")
    oid = o["id"]
    aw = rows(db, "SELECT year, agency, amount FROM org_awards WHERE org_id=? ORDER BY year, agency", (oid,))
    top = [json.loads(r["json"]) for r in rows(db, "SELECT json FROM org_awards_top WHERE org_id=? ORDER BY rank", (oid,))]
    fin = rows(db, "SELECT year, revenue, expenses, assets, gov_grants, source FROM org_financials WHERE org_id=? "
                   "ORDER BY year", (oid,))
    fun = rows(db, "SELECT name, kind, amount, years, source FROM org_funders WHERE org_id=? ORDER BY amount DESC", (oid,))
    mm = rows(db, """SELECT m.doc_id AS doc, d.date, m.text, m.amount, m.award_words, m.context
                     FROM money_mentions m JOIN docs d ON d.id=m.doc_id
                     WHERE m.doc_id IN (SELECT doc_id FROM doc_orgs WHERE org_id=?)
                     ORDER BY m.award_words DESC, m.amount DESC LIMIT 40""", (oid,))
    if AS_JSON:
        print(json.dumps({"org": o, "awards_by_year": aw, "awards_top": top, "financials": fin, "funders": fun,
                          "doc_money_mentions": mm}, indent=1))
        return
    print(f"{o['name']} ({oid}): USAID awards {money(o['usaid_awards'])}, State {money(o['state_awards'])}, "
          f"all federal {money(o['federal_awards'])}; named in {o['n_docs']} docs")
    if not (aw or fin or fun or o["usaid_awards"] or o["federal_awards"]):
        print("(no enriched money data for this org yet: enriched/orgs.json missing or incomplete)")
    for r in aw:
        r["amount"] = money(r["amount"])
    header("federal awards by year")
    table(aw)
    if top:
        header("top awards")
        table(top, width=50)
    for r in fin:
        for k in ("revenue", "expenses", "assets", "gov_grants"):
            r[k] = money(r[k])
    header("990 financials")
    table(fin)
    for r in fun:
        r["amount"] = money(r["amount"])
    header("funders")
    table(fun)
    header("dollar amounts quoted in docs that name this org (award/budget wording first)")
    for r in mm:
        r["amount"] = money(r["amount"])
    table(mm, ["doc", "date", "text", "award_words", "context"], width=110)


def load_analysis():
    with open(ANALYSIS, encoding="utf-8") as f:
        return json.load(f)


def cmd_leads(db):
    n = opt("-n", 60)
    kind = ARGS[1] if len(ARGS) > 1 else None
    a = load_analysis()
    ls = [l for l in a["leads"] if not kind or l["kind"] == kind][:n]
    if AS_JSON:
        print(json.dumps(ls, ensure_ascii=False, indent=1))
        return
    names = {r["id"]: r["name"] for r in rows(db, "SELECT id, name FROM people")}
    for l in ls:
        print(f"{l['id']}  [{l['kind']}] {l['score']:.2f}  {l['title']}")
        print(textwrap.indent(textwrap.fill(l["detail"], 110), "      "))
        print(f"      evidence: {', '.join(l['evidence_docs'])}")
        ppl = ", ".join(names.get(p, p) for p in l["entities"]["people"])
        if ppl or l["entities"]["orgs"]:
            print(f"      people: {ppl or '-'}  orgs: {', '.join(l['entities']['orgs']) or '-'}")
        print()


def cmd_spikes(db):
    n = opt("-n", 40)
    kind = ARGS[1] if len(ARGS) > 1 else None
    rs = rows(db, "SELECT s.month, s.kind, s.entity, coalesce(p.name, o.name, s.entity) AS name, s.count, s.z, s.docs "
                  "FROM spikes s LEFT JOIN people p ON p.id=s.entity LEFT JOIN orgs o ON o.id=s.entity "
                  "WHERE ? IS NULL OR s.kind=? ORDER BY s.z DESC LIMIT ?", (kind, kind, n))
    table(rs, width=80)


def cmd_term(db):
    t = " ".join(ARGS[1:])
    rs = rows(db, "SELECT coalesce(month,'undated') AS month, count(*) AS docs, group_concat(doc_id) AS doc_ids "
                  "FROM watch_hits WHERE lower(term)=lower(?) GROUP BY month ORDER BY month", (t,))
    if not rs and not AS_JSON:
        print("not a watchlist term; showing FTS monthly counts")
        q = '"%s"' % t.replace('"', "")
        rs = rows(db, "SELECT coalesce(d.month,'undated') AS month, count(*) AS docs, group_concat(d.id) AS doc_ids "
                      "FROM texts t JOIN docs d ON d.id=t.doc_id WHERE texts MATCH ? GROUP BY d.month ORDER BY d.month",
                  (q,))
    if not AS_JSON:
        for r in rs:
            print(f"{r['month']:<8} {r['docs']:>3} {'#' * r['docs']}")
        return
    table(rs)


def cmd_doc(db):
    did = ARGS[1]
    d = rows(db, "SELECT * FROM docs WHERE id=?", (did,))
    if not d:
        sys.exit("no such doc")
    ppl = rows(db, "SELECT dp.role, p.id, p.name, p.primary_org FROM doc_people dp JOIN people p ON p.id=dp.person_id "
                   "WHERE dp.doc_id=? ORDER BY dp.role, p.name", (did,))
    og = [r["org_id"] for r in rows(db, "SELECT org_id FROM doc_orgs WHERE doc_id=?", (did,))]
    body = db.execute("SELECT body FROM texts WHERE doc_id=?", (did,)).fetchone()[0]
    if AS_JSON:
        print(json.dumps({"doc": d[0], "people": ppl, "orgs": og, "text": body}, indent=1))
        return
    for k, v in d[0].items():
        print(f"{k:>10}: {v}")
    print(f"{'orgs':>10}: {', '.join(og)}")
    print(f"{'UI':>10}: {SITE}doc/{did}/")
    table(ppl)
    print("\n" + body[:opt("-c", 3000)])


COMMANDS = {"sql": cmd_sql, "fts": cmd_fts, "person": cmd_person, "org": cmd_org, "between": cmd_between,
            "org-money": cmd_org_money, "leads": cmd_leads, "spikes": cmd_spikes, "term": cmd_term, "doc": cmd_doc,
            "tables": cmd_tables}

if __name__ == "__main__":
    if not ARGS or ARGS[0] not in COMMANDS:
        sys.exit(__doc__)
    need = {"sql": 2, "fts": 2, "person": 2, "org": 2, "between": 3, "org-money": 2, "term": 2, "doc": 2}
    if len(ARGS) < need.get(ARGS[0], 1):
        sys.exit(__doc__)
    try:
        COMMANDS[ARGS[0]](connect())
    except BrokenPipeError:
        pass
