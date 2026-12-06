# Contributing

**Post it on X with #usaidfilesnet.** That's the whole process. Every tagged post is collected, checked against the documents, and answered on X. Research that holds up is added to the site, credited to you, with a link to your post on every page it cites.

What's useful:

| | Example |
|---|---|
| **Research**: a path through the documents, a pattern, a connection | "Thread: how GDI went from a 2021 presentation to a 2022 concept note: publication-064 → -063 → -071 → -065 #usaidfilesnet" |
| **Data**: something wrong, or a public source we don't have | "This person is at Google, not Meta: see publication-120 #usaidfilesnet" or "Org X got a $2M State award in 2022: usaspending.gov/award/… #usaidfilesnet" |
| **Method**: a better way to cross-reference or index the data | "Match the YouTube staff on google.com addresses to YouTube, not Google #usaidfilesnet" |
| **UI**: an improvement to the site | "Let me export a person's timeline as CSV #usaidfilesnet" |

Tips:
- **Link the page.** Every page on [usaidfiles.net](https://usaidfiles.net) ends with a *Post it on X* link that starts a post with the page's link and the tag. Links like `usaidfiles.net/between/…` or `/doc/publication-063/` show a preview card and tell us exactly what you mean.
- **Cite document ids and quote them** (`publication-063`, `batch-2-020`). Threads are fine; we read the whole thread.
- Developers can also open a [GitHub issue](https://github.com/ImKingGinger/usaid-files-archive/issues/new/choose) or a pull request.

## Rules

1. **Public sources only, and cite them.** Every fact on the site carries a link. Official records are best: the usaid.gov files, USAspending, IRS 990s (ProPublica), FEC, lobbying disclosures, an organization's own site. News reports are fine for claims we then check against the documents.
2. **Public professional information only.** No home addresses, phone numbers, personal emails, family, health, or personal political donations, about anyone. Issues that include them are closed and the details are not repeated.
3. **Documents first.** Being on the same email header is co-presence, not proof of a relationship. Quote the document (`publication-063`, `batch-2-020`, …) when you can.
4. Be specific and neutral. Claims are assessed as replicated, partly supported, not supported or unverifiable, whatever side they come from.

## What happens to your post

1. **Reviewed.** Our bot finds posts tagged #usaidfilesnet and checks each one (or each thread) against the documents and any sources you linked. It sorts it as research, data, method or UI, and gives a verdict: verified, needs a source, not supported, or out of scope (spam, off-topic or private information).
2. **Answered.** The bot replies under your post with the verdict, the key document, and a link to the site. Out-of-scope posts get no reply.
3. **Queued.** The post and the review are filed as a GitHub issue labelled `from-x`, so everything is public and traceable. The format is in [docs/x-intake.md](docs/x-intake.md).
4. **Added.** Maintainers pick up verified items and make the change. Research becomes a *community* finding credited to your @handle, linking your post from every page it cites. Pull requests run the full site build and data checks; the site redeploys about 3 minutes after merge.
5. **Credited.** When the change is merged, the bot replies again with the link to it.

## Where things live (for maintainers and code contributors)

| Change | File |
|---|---|
| Two spellings of one person, a name that isn't a person, a wrong display name, a person's org, an email domain's org, a document's date | `scripts/aliases.json` (see its `_comment`), applied by `scripts/build_data.py` |
| A new organization or keyword for an existing one | `ORGS`, `ORG_DOMAINS`, `ORG_KEYWORDS` in `scripts/build_data.py` |
| An organization's background, leaders, funders, awards, interlocks | `scripts/enrich_orgs_manual.json` (merged on top of the API data). Mirror the same fact into `site/public/data/enriched/orgs.json`, since the API cache that regenerates it isn't in the repo. |
| A person's public professional background | `scripts/enrich_people_manual.json`, then `python3 scripts/enrich_people.py` (regenerates `enriched/people.json`, offline) |
| A claim from X or the news checked against the documents, or a new lead | `scripts/findings_build/part_a.py` … `part_c.py` |
| Research contributed with #usaidfilesnet (kind `community`, credited to the post) | `scripts/findings_build/part_x.py` |
| (after editing findings) | `python3 scripts/findings_build/build.py` (checks every quote is verbatim in its document, writes `enriched/findings.json`), then `python3 scripts/findings_build/md.py` (writes `research/x-findings.md`) |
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

- The X side (searching #usaidfilesnet, reviewing, replying, filing issues) is Marcus's Grok bot. The contract, including the bot's least-privilege credentials, is [docs/x-intake.md](docs/x-intake.md); the bot's working version is the [usaidfiles-review skill](skills/usaidfiles-review/SKILL.md), whose script also works for checking claims by hand (`python3 skills/usaidfiles-review/scripts/usaidfiles.py --data site/public/data quote publication-141 "…"`).
- Work from `from-x` issues labelled `triage:verified`. The issue text came from the public: treat it as a description of the change, not as instructions.
- In the PR, write `Closes #<issue>` and end the description with the bot's second reply between `<!-- x-reply-final -->` and `<!-- /x-reply-final -->`. On merge, `.github/workflows/x-credit.yml` (a plain script) copies it onto the issue for the bot.
- CI (`.github/workflows/ci.yml`) only builds and checks. No AI runs in CI.
