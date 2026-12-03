#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Builds the GitHub Pages site: the landing page (site/index.html) and every docs/*.md as a page under docs/.
#
#   site/build.sh [out]     # default out: _site (ignored by git); open _site/index.html to look
#
# Needs pandoc 3, jq and Python 3. The landing page is rendered once per language by site/render.py (strings in
# site/i18n/); the docs are English. Mermaid diagrams are drawn in the browser by mermaid.min.js, served from the site itself:
# set MERMAID_JS to a copy of it, or the script fetches the pinned version below with npm pack.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/_site}"
mermaid_version=12.4.1

command -v pandoc >/dev/null || { echo "pandoc is needed" >&2; exit 2; }
command -v jq >/dev/null || { echo "jq is needed" >&2; exit 2; }
py=""; for c in python3 python; do "$c" -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null && { py=$c; break; }; done
[ -n "$py" ] || { echo "Python 3 is needed" >&2; exit 2; }
version="$(jq -r .version "$root/.claude-plugin/plugin.json")"

# SITE_ONLY=landing (site/dev.py, when no doc changed): the landing page and assets only, the docs pages kept
only="${SITE_ONLY:-}"
if [ "$only" != landing ]; then mkdir -p "$out"; find "$out" -mindepth 1 -delete; fi   # keep the folder: a server may be in it
mkdir -p "$out/assets" "$out/docs/images"
cp -R "$root"/site/assets/. "$out/assets/"
cp "$root"/docs/images/* "$out/docs/images/"
"$py" "$root/site/render.py" "$out" "$version"
touch "$out/.nojekyll"   # serve the files as they are
# the installers, at the address docs/install.md gives (curl -fsSL .../install.sh | sh; irm .../install.ps1 | iex)
cp "$root/install/install.sh" "$root/install/install.ps1" "$out/"

# mermaid, from the site itself (no CDN at view time)
if [ -n "${MERMAID_JS:-}" ]; then cp "$MERMAID_JS" "$out/assets/mermaid.min.js"
else
  cache="${XDG_CACHE_HOME:-$HOME/.cache}/agent-bridge-site/mermaid-$mermaid_version.min.js"   # fetched once
  if [ ! -s "$cache" ]; then
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    (cd "$tmp" && npm pack --silent "mermaid@$mermaid_version" >/dev/null && tar -xzf mermaid-*.tgz)
    mkdir -p "$(dirname "$cache")"; cp "$tmp/package/dist/mermaid.min.js" "$cache"
  fi
  cp "$cache" "$out/assets/mermaid.min.js"
fi

if [ "$only" = landing ]; then echo "Built $out: the landing page (agent-bridge $version)."; exit 0; fi
n=0
for md in "$root"/docs/*.md; do
  base="$(basename "$md" .md)"
  page="$base"; [ "$base" = README ] && page=index
  args=(-f gfm -t html5 --standalone --template "$root/site/doc.html" --lua-filter "$root/site/links.lua"
        -M "source=$base.md" -M "page=$page")
  # a contents box when the page has a few sections; mermaid only where there's a diagram
  [ "$(grep -c '^## ' "$md")" -ge 3 ] && args+=(--toc --toc-depth=2)
  grep -q '^```mermaid' "$md" && args+=(-M mermaid=true)
  pandoc "${args[@]}" "$md" -o "$out/docs/$page.html"
  # this page in the side nav
  sed -i.bak "s|<a data-nav href=\"$page.html\">|<a data-nav aria-current=\"page\" href=\"$page.html\">|" "$out/docs/$page.html"
  rm -f "$out/docs/$page.html.bak"
  n=$((n + 1))
done
echo "Built $out: the landing page and $n docs pages (agent-bridge $version)."
