#!/usr/bin/env bash
# Builds the download page (site/index.html) into build/site, ready to put
# on Cloudflare Pages (or any static host):
#
#   RASIKH_DL_URL=https://dl.example.com \
#   RASIKH_TELEGRAM_URL=https://t.me/example \
#   tool/site/build_site.sh
#
# The addresses aren't in the repo: they come from the environment. The
# version is pubspec.yaml's. Build it again after each release (the page
# shows the version; its links never change: tool/release/upload_release.sh
# keeps the same names).
set -euo pipefail

cd "$(dirname "$0")/../.."
DL="${RASIKH_DL_URL:?set RASIKH_DL_URL, e.g. https://dl.example.com}"
DL="${DL%/}"
TG="${RASIKH_TELEGRAM_URL:?set RASIKH_TELEGRAM_URL, e.g. https://t.me/example}"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
OUT=build/site

rm -rf "$OUT"
mkdir -p "$OUT"
# (| as the separator: the addresses have slashes.)
sed -e "s|{{DL}}|$DL|g" -e "s|{{TELEGRAM}}|$TG|g" -e "s|{{VERSION}}|$VERSION|g" \
  site/index.html > "$OUT/index.html"
cp assets/apk_icons/app_icon_linux.png "$OUT/icon.png"
if grep -q '{{' "$OUT/index.html"; then
  echo "A placeholder is left in $OUT/index.html" >&2
  exit 1
fi
echo "Built $OUT (version $VERSION): index.html, icon.png"
