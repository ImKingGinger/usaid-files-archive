#!/usr/bin/env bash
# Rebuild the data and the site into site/dist. Usage: site/build.sh [--serve]
set -euo pipefail
cd "$(dirname "$0")"
python3 ../scripts/build_data.py
# analysis.json + usaid.sqlite (uses data/enriched/*.json when present)
python3 ../scripts/analyze.py
# which pages exist (slugs), their titles, descriptions and JSON-LD, sitemap.xml
python3 ../scripts/page_index.py
[[ -d node_modules ]] || npm ci
# every page, rendered from the explorer's Elm views (Node + Lamdera compiler)
npx elm-pages build
# GitHub Pages serves 404.html for any path without a file. It is the
# explorer's /404/ page (app/Route/SPLAT__.elm), so a URL that has no
# pre-rendered page boots the explorer there and shows the right view.
mv dist/404/index.html dist/404.html
rm -r dist/404
python3 ../scripts/check_pages.py dist
if [[ "${1:-}" == "--serve" ]]; then
  echo "Serving on http://localhost:8137"
  python3 -m http.server 8137 --directory dist
fi
