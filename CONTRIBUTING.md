# Contributing

You don't need to write code to help. Most useful contributions are a sentence and a link:

| You have | Open | Example |
|---|---|---|
| Something on the site is wrong | [Correction](https://github.com/ImKingGinger/usaid-files-archive/issues/new?template=correction.yml) | "This person is at Google, not Meta: see publication-120, page 2." |
| A public source, a claim to check, or a lead | [Data, source or lead](https://github.com/ImKingGinger/usaid-files-archive/issues/new?template=data.yml) | "Org X got a $2M State award in 2022: usaspending.gov/award/…" |
| An idea for the explorer | [Idea](https://github.com/ImKingGinger/usaid-files-archive/issues/new?template=idea.yml) | "Let me export a person's timeline as CSV." |

Every page on [usaidfiles.net](https://usaidfiles.net) has a **suggest a fix** link in the status bar that opens the correction form with the page filled in. You need a free GitHub account to open an issue.

## Rules

1. **Public sources only, and cite them.** Every fact on the site carries a link. Official records are best: the usaid.gov files, USAspending, IRS 990s (ProPublica), FEC, lobbying disclosures, an organization's own site. News reports are fine for claims we then check against the documents.
2. **Public professional information only.** No home addresses, phone numbers, personal emails, family, health, or personal political donations, about anyone. Issues that include them are closed and the details are not repeated.
3. **Documents first.** Being on the same email header is co-presence, not proof of a relationship. Quote the document (`publication-063`, `batch-2-020`, …) when you can.
4. Be specific and neutral. Claims are assessed as replicated, partly supported, not supported or unverifiable, whatever side they come from.

## What happens to your issue

1. **AI triage** (within minutes). An assistant reads the issue, checks it against the documents and the sources you linked, looks for duplicates, labels it and posts what it found, including which files would change. It can only read the repository and comment; it can't change anything.
   - `triage:verified`: the evidence checks out.
   - `triage:needs-source`: plausible, but needs a (better) source.
   - `triage:not-supported`: the documents or sources contradict it.
   - `triage:out-of-scope`: off-topic, spam, or private information.
   - `ai:candidate`: verified and small enough for the AI to implement.
2. **A maintainer decides.** For good, well-defined items they add `ai:implement`.
3. **AI implementation.** The assistant makes the change on a branch, the full site build and data checks run, and a draft pull request is opened that links your issue.
4. **A human reviews and merges.** Nothing merges automatically. Once merged, the site redeploys in about 3 minutes.

## Where things live (for code contributors and the AI)

| Change | File |
|---|---|
| Two spellings of one person, a name that isn't a person, a wrong display name, a person's org, an email domain's org, a document's date | `scripts/aliases.json` (see its `_comment`), applied by `scripts/build_data.py` |
| A new organization or keyword for an existing one | `ORGS`, `ORG_DOMAINS`, `ORG_KEYWORDS` in `scripts/build_data.py` |
| An organization's background, leaders, funders, awards, interlocks | `scripts/enrich_orgs_manual.json` (merged on top of the API data). Mirror the same fact into `site/public/data/enriched/orgs.json`, since the API cache that regenerates it isn't in the repo. |
| A person's public professional background | `scripts/enrich_people_manual.json`, then `python3 scripts/enrich_people.py` (regenerates `enriched/people.json`, offline) |
| A claim from X or the news, checked against the documents, or a new lead | `scripts/findings_build/` (`part_*.py`), then `python3 scripts/findings_build/build.py` (writes `enriched/findings.json` and `research/x-findings.md`) |
| The explorer UI | `site/src/` (Elm views) and `site/app/` (elm-pages routes) |
| Agent tools and docs | `site/public/webmcp.js`, `site/public/llms.txt` |

Never edit `usaid-files.jsonl`, `usaid-files-corpus.md` or `manifest.json`: they are the archive of record. The other files in `site/public/data/` (other than `enriched/`) are generated.

### Building and checking

```sh
site/build.sh --serve        # data -> analysis -> pages -> site/dist, serves http://localhost:8137
python3 scripts/check_data.py
python3 scripts/check_orgs.py
```

Needs Python 3 (`pip install networkx numpy scipy`) and Node 22 (`npm ci` in `site/`). Pull requests run the same build and checks.

## For maintainers

- Triage runs on every new issue (`.github/workflows/ai-triage.yml`). Re-run it for an old issue from the Actions tab ("AI triage of contributions" → Run workflow).
- Add `ai:implement` to have the assistant draft a pull request (`.github/workflows/ai-implement.yml`). Read the issue first: its text is written by the public and is what the assistant works from.
- Both need the `ANTHROPIC_API_KEY` repository secret.
