#!/usr/bin/env bash
# Rebuild data + Elm bundle. Usage: site/build.sh [--serve]
set -euo pipefail
cd "$(dirname "$0")"
python3 ../scripts/build_data.py
# analysis.json + usaid.sqlite (uses data/enriched/*.json when present)
python3 ../scripts/analyze.py
# crawlable HTML, sitemap.xml, 404.html (stdlib only)
python3 ../scripts/prerender_pages.py
elm make src/Main.elm --optimize --output=public/elm.js
if [[ "${1:-}" == "--serve" ]]; then
  echo "Serving on http://localhost:8137"
  python3 -m http.server 8137 --directory public
fi
