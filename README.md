# USAID Files: full-text archive (Batches 1 and 2)

Machine-readable text of the internal USAID records the U.S. government published at [usaid.gov](https://www.usaid.gov) under the title "USAID Files." Use it to load the whole release into ChatGPT, Claude, Grok, or your own search or RAG setup.

## What's here

| File | What it is |
|---|---|
| `usaid-files-corpus.md` | Every document's text in one file, each with a header giving its title, batch, type, and official source URL. Upload this file straight into an AI chat. |
| `usaid-files.jsonl` | One JSON record per document (`id`, `batch`, `title`, `type`, `source_url`, `page_count`, `extraction_method`, `word_count`, `text`), for indexing and embeddings. |
| `manifest.json` | Metadata and counts for every document, with no text. |

## Coverage

- Batch 1 (posted Nov 24–25, 2026): 248 files (242 PDFs, 3 webinar videos, 3 spreadsheets). Text is included for 245 of them.
- Batch 2 (posted Dec 3, 2026): 211 PDFs, all included.
- That's 3,273 PDF pages and about 993,000 words in total.
- Three Batch 1 PDFs are missing because they couldn't be retrieved: "Staff Chat Log" (`chatlog-vzakem-jowalsh-20220622`), "Re: USAID-YouTube Call to Discuss Creator List", and "Re: FB USAID -COVID response discussion".

## How the text was made

- Text-based PDFs were extracted with `pdftotext`. 154 documents (571 pages) were image-only or mixed, so they were OCR'd with Tesseract. Expect some OCR errors, and check the original before you quote anything.
- The three webinar videos were transcribed automatically with Whisper (`tiny.en`), so names and terms may be misspelled.
- Spreadsheets were converted to plain text.
- Redactions in the originals are kept as they are. Nothing was added, edited, or summarized.

**Always cite and verify against the official file at its `source_url`.** This archive is a convenience copy, not the record of authority.

## Contributing

Corrections, public sources, leads and ideas are welcome as GitHub issues; no code needed. An AI assistant checks each one against the documents, and approved ones are drafted into pull requests for human review. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Explorer site (Elm)

The public explorer is [https://usaidfiles.net/](https://usaidfiles.net/). For any person or organization it shows:
- who they are, with titles quoted from the documents
- when they were active
- who they dealt with
- a dated timeline of every document, with quoted passages

It is laid out as a dense, keyboard-driven research terminal (`/` for the command bar, `?` for keys). It has these pages:
- **Dashboard** (`/`)
- **Full-text search** with person, org, date, type and "on the header" filters, kept in the URL
- **Force-directed network graph**
- **Org × org heatmap**
- **Monthly swimlanes**
- **Money-flow Sankey**: private funders → org ← federal awards
- **Shared funders and board interlocks**
- **Findings**: public claims about the files, checked against the documents
- **Leads**: machine-ranked anomalies

There is also a "money trail" notebook.

The site is built with [elm-pages](https://elm-pages.com) v3. Every document (`/doc/<id>/`), every researched person (`/person/<slug>/`) and organization (`/org/<slug>/`), and the `/docs/` index are pre-rendered to static HTML from the explorer's own Elm views, then hydrate into the interactive explorer. The rest of the explorer has path URLs too, with options in the query string: `/` (dashboard), `/docs/?q=…`, `/graph/?org=meta`, `/matrix/`, `/timeline/`, `/flow/`, `/findings/`, `/leads/`, `/people/`, `/orgs/`, `/money/`, `/network/`, and the pairs `/network/<org slug>/<org slug>/` and `/between/<person>/<person>/`. These are pre-rendered as light pages (head tags and the explorer's frame) for every view and every pair that exists in the data; any other URL gets GitHub Pages' `404.html`, which is the explorer itself and renders the page in the browser. Old hash links (`/#/graph?org=meta`) redirect to their path.

```sh
site/build.sh --serve      # extracts entities, builds site/dist with elm-pages, serves http://localhost:8137
```

Needs Python 3 and Node 22 (`npm ci` in `site/` installs elm-pages and the Lamdera compiler it uses). Pipeline (run by `site/build.sh`):

| Script | Writes | Notes |
|---|---|---|
| `scripts/build_data.py` | docs, entities, contexts, texts JSON | about 20 s |
| `scripts/analyze.py` | `analysis.json`, `usaid.sqlite` | network metrics, communities, spikes, term trends, ranked leads, an FTS5 database; about 10 s |
| `scripts/page_index.py` | `site/gen/pages.json`, `data/slugs.json`, `sitemap.xml` | which pages exist (person/org slugs, profile-to-person matching), each page's title, description and JSON-LD; stdlib only |
| `npx elm-pages build` (in `site/`) | `site/dist/` | the deployed site: every page pre-rendered from the Elm views in `site/src` and `site/app`, plus `404.html`; about 1–2 min |
| `scripts/check_pages.py` | — | checks every built page's head tags, text, links, the sitemap and 404 |
| `scripts/enrich_orgs.py` | `data/enriched/orgs.json` | USAspending awards, 990s, funders, lobbying, leaders and interlocks, each with a source; `--offline` rebuilds from cache |
| `scripts/enrich_people.py` | `data/enriched/people.json` | public professional background only |
| `scripts/check_data.py`, `scripts/check_orgs.py` | — | regression checks |
| `scripts/query.py` | — | SQL and full-text CLI over the database (`person`, `org`, `between`, `leads`, `spikes`, `term`, `fts`, `sql` …) |

Notes on the research:
- `research/analysis-notes.md` explains the methods and lists the top leads.
- `research/x-findings.md` checks 75 claims made on X and in the news against the documents, and adds 14 new leads.

- **People** come from email and chat headers (From/To/Cc, Google Vault sender lines, "On … X wrote:"), then their names are matched across all document bodies. Titles come from signatures and introductions ("Name, the Co-Founder and Executive Director at …").
- **Connections** link two people who appear on the same message header. That's co-presence, not proof of a relationship. Every link shows its source documents.
- **Organizations** come from email domains plus a curated keyword list (`ORGS`, `ORG_DOMAINS` and `ORG_KEYWORDS` in the script).
- **Fixes**: `scripts/aliases.json` merges name variants ("Rob" → "Robert"), adds extra spellings to match in text, maps or ignores email domains.
- **Follow the money**: org and person pages link out to USAspending, ProPublica 990s, OpenSecrets, FEC, LittleSis, InfluenceWatch, ICIJ Offshore Leaks, OpenCorporates, and SEC EDGAR. Nothing is fetched automatically.
- **Notes & funders** are saved in browser localStorage. You can export and import them as JSON.

### For AI agents

- **WebMCP**: `site/public/webmcp.js` registers 14 tools with `document.modelContext` (falling back to `navigator.modelContext`): search (AND / "phrase" / OR / -exclude, whole words), read or search within a document, person and org profiles with sourced background, relationships (person, person + org, org + org), findings, leads, trends, money overview with shared funders and interlocks, navigate the UI, and read or record notes. They're also callable as `window.usaidExplorer.call(name, args)`.
- **No browser**: [llms.txt](https://usaidfiles.net/llms.txt) (`site/public/llms.txt`) documents the JSON data files and URL scheme for agents that only fetch URLs.
