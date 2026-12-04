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
