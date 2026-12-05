# Analysis layer: notes

Inputs: site/public/data/{docs,entities,texts}.json, plus enriched/{orgs,people,findings}.json when present.
Everything here is a pointer for a human to check. Two names on the same header show co-presence, not a relationship.
A spike or a term count shows volume, not intent. Read the document and cite the official sourceUrl.

## Rerun

    python3 scripts/analyze.py              # ~8 s; writes analysis.json + usaid.sqlite
    python3 scripts/analyze.py --no-sqlite  # JSON only
    site/build.sh                           # build_data.py -> analyze.py -> page_index.py -> elm-pages build
    USAID_ENRICHED_DIR=/dir python3 scripts/analyze.py   # test with other enrichment files

The script rebuilds everything from scratch on each run. Missing enrichment files are skipped with a log line.
It uses networkx when installed; otherwise built-in betweenness, PageRank and label-propagation communities.

## What is computed

- Person graph: entities.json edges, weighted by the number of shared docs.
  - betweenness: distance = 1/weight, normalised
  - pagerank: weighted
  - community: Louvain, seed 42
  - brokerage: neighbour pairs that are not linked to each other and have different primary orgs
- Communities: groups of size 2 or more. Isolated people are pooled into one last community ("Named only / no header links").
- Terms: page markers, header lines, emails and URLs are removed. So are lines repeated in 4 or more docs (signatures,
  disclaimers), stopwords, email junk, person-name tokens and first names taken from greetings.
  Quarterly score = mean tf × idf × (0.5 + the quarter's share of the term's docs), with bigrams weighted ×1.25.
- term_series: the watchlist terms, matched by case-insensitive regexes that include variants.
  The maps are sparse: a missing month means 0.
- Org co-occurrence: lift = n_ab·N / (n_a·n_b).
- Spikes: per org, per person with 6 or more docs, and per watchlist term, over 2019-01 to 2025-01.
  A spike needs z ≥ 2 against the entity's own monthly mean and at least 3 docs.
- Leads, by kind:
  - money: awards from orgs.json combined with internal mentions; implementers named next to $ amounts and award
    wording; concept-note "pitch arcs"; large program-scale $ amounts
  - language: the old vs new vocabulary shift; platform-moderation terms in docs that name platforms
  - broker: outside people with many USAID contacts; top betweenness bridges
  - coordination: months where several entities spike together; big-tech staff on USAID headers
  - spike: the strongest single org or term spikes
  - gap: orgs discussed often with no attributed correspondent; undated docs; large awards with little doc footprint
- Lead scoring: leads whose evidence overlaps an earlier lead's by more than 80% are dropped. Each further lead of the
  same kind loses 0.05. Leads backed by findings.json evidence get +0.05.

## SQLite (site/public/data/usaid.sqlite)

- docs, texts (FTS5: doc_id, title, body; porter tokenizer)
- people, orgs (with metrics and award totals)
- doc_people (role: sent, received or named), doc_orgs, edges, edge_docs
- org_awards, org_awards_top, org_financials, org_funders, org_lobbying
- person_positions, findings, finding_evidence, finding_entities
- money_mentions, watch_hits, spikes, leads

CLI: `scripts/query.py` (sql, fts, person, org, between, org-money, leads, spikes, term, doc, tables; --json).

## 15 most interesting results (run of 2026-12-04)

1. Vera Zakem holds the header network together. Her betweenness is 0.47; the next person, Johnny Walsh, has 0.075.
   She has 187 contacts and bridges NSC, Google, IFES, GDI, Twitter, Internews, NED and Meta.
   Evidence: publication-063, publication-071, publication-156, batch-2-020.
2. Meta is the most connected outside org: 33 people on 43 USAID headers with 57 USAID staff. The top three are
   Sandra Luff (16 contacts), Catherine Eng (15) and Brian Rice (12).
   Evidence: publication-208, -221, -152, -157, -188.
3. Meta–USAID "Trusted Partners Program" meeting. It was cancelled on 2022-03-25 (publication-152). Meta then asked
   which "Ukraine-related topics" USAID wanted to cover (publication-211). 2022-03 is the peak month for
   "trusted partner" and "takedown". See also publication-205 and -168.
4. YouTube/Google contact runs through Josh Blumenfeld. The documents show:
   - a request to meet for CEO Wojcicki and Administrator Power (publication-117)
   - a "Creative Cohorts" concept (publication-222)
   - a YouTube–NSC follow-up on demonetizing Russian accounts (publication-120)
   - Internews declining to give YouTube a partner list for the Trusted Flagger program (publication-141)
5. GDI, from first contact to concept note:
   - presentation publication-064 (2021-11)
   - agency speaker event publication-061 and video publication-066 (2022-01)
   - introduction publication-063 (2022-06-13)
   - meeting follow-up publication-071 ("We'll put together a concept note focused on the countries you outlined")
   - concept note publication-065 (2022-08)
   - publication-069 (2023-01) and call for country partners publication-082 (2023-03)
6. Burst in 2022-08 as the Information Resilience Council is set up: action memo batch-2-020; soft launch batch-2-055;
   outreach batch-2-112; next steps batch-2-002. Terms of reference were drafted earlier in batch-2-211 (2022-06).
7. Burst in 2022-10 around MDM, malinformation and DHS. In publication-038 a USAID official forwards an OSTP note and
   writes "we need to get through the midterms without any leaks!". The same month: publication-024 and publication-006.
8. Vocabulary shift, docs using old vs new terms:
   2021Q1: 7 old / 1 new; 2022Q3: 36 / 29; 2023Q4: 7 / 8; 2024Q4: 1 / 9.
   Earliest internal use: publication-028 (2021-05). End point: approved agency guidance batch-2-030 (2024-04).
9. Burst in 2022-12 around elections and platforms: the Alphabet Global Election Protection briefing to State/GEC
   (publication-085) and its readout (publication-116); IR Council briefings batch-2-067, -122, -105;
   the YouTube–NSC sync (publication-120).
10. Tim Maurer (NSC) is on headers with 9 USAID staff, including the MDM proposal write-up (batch-2-009) and the
    PRO-INFO concept note (publication-050).
11. "Disinformation Activity Data Sheet" (publication-022) lists activities with funding amounts, accounts, AOR
    contacts and implementers (Armenia $15M, Belarus $15M, Azerbaijan $3.5M). Implementers named next to award
    wording: Internews (15 docs), IREX (13), NDI (11), NED (9). orgs.json gives Internews $393.9M in USAID awards.
12. Top-line budgets in the briefing for Power (publication-017): a "$2.4 billion democracy directive since 2016",
    FY20 DRG funding of $1.6B, and $130M managed by the DRG Center. More $ figures in batch-2-092.
13. "Takedown" appears in 34 docs, but internally it often describes adversaries' "coordinated account takedown
    attacks" (publication-113). Read before assuming direction. Other evidence: publication-003, batch-2-066.
14. Extraction gaps:
    - YouTube is named in 70 docs and WhatsApp in 35, with no attributed correspondent.
    - YouTube staff use google.com addresses, so YouTube is undercounted at org level.
    - 65 docs are undated and drop out of time series.
    Evidence: publication-132, -179, -141.
15. The outside "counter-disinfo ecosystem" is cited as a bloc. DFRLab–First Draft, Atlantic Council–Graphika and
    Atlantic Council–DFRLab have lift 34–44; ASD–NED share 7 docs (lift 38). They co-occur mainly in program reviews:
    publication-018, -041, -003, batch-2-101, batch-2-092.

## Caveats

- People and orgs are machine-extracted (OCR, speech-to-text, header parsing), so attribution errors flow into every metric.
- Small monthly counts can produce large z-scores; read count together with z.
- $ regex hits include figures quoted from news or bios; check money_mentions.context before using a number.
- Lead ids shift between runs as the enrichment files grow; doc ids are stable.
