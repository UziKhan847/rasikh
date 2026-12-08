#!/usr/bin/env bash
# Publishes build/packs to the Cloudflare R2 bucket: the packs first, then
# the signed catalog last, so no app sees a catalog whose packs aren't there.
#
#   RASIKH_DL_URL=https://dl.example.com tool/packs/upload_r2.sh
#
# The upload key comes from ~/.config/rasikh/r2.env (never in the repo):
#   R2_ACCOUNT_ID=…   R2_ACCESS_KEY_ID=…   R2_SECRET_ACCESS_KEY=…
# Optional: RASIKH_R2_BUCKET (default rasikh-dl).
#
# A pack already in the bucket is never replaced (published packs never
# change: a new build is a new version, a new name). Every pack is checked
# from outside, through the public address, against the catalog's SHA-256
# before the catalog is published.
set -euo pipefail

cd "$(dirname "$0")/../.."
URL="${RASIKH_DL_URL:?set RASIKH_DL_URL, e.g. https://dl.example.com}"
URL="${URL%/}"
BUCKET="${RASIKH_R2_BUCKET:-rasikh-dl}"
ENV="$HOME/.config/rasikh/r2.env"
SRC=build/packs

[ -f "$ENV" ] || { echo "No $ENV (see the comment at the top)." >&2; exit 1; }
# shellcheck disable=SC1090
set -a; . "$ENV"; set +a
: "${R2_ACCOUNT_ID:?missing in $ENV}" "${R2_ACCESS_KEY_ID:?missing in $ENV}" "${R2_SECRET_ACCESS_KEY:?missing in $ENV}"

# rclone's remote "r2", from the environment only: no rclone config file.
export RCLONE_CONFIG_R2_TYPE=s3
export RCLONE_CONFIG_R2_PROVIDER=Other
export RCLONE_CONFIG_R2_ENDPOINT="https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com"
export RCLONE_CONFIG_R2_REGION=auto
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
unset R2_SECRET_ACCESS_KEY R2_ACCESS_KEY_ID

[ -f "$SRC/catalog.json" ] && [ -f "$SRC/catalog.json.sig" ] ||
  { echo "No signed catalog in $SRC: run build_packs.py, then sign_catalog.dart sign." >&2; exit 1; }

echo "1/4 Checking the signature locally…"
dart run tool/packs/sign_catalog.dart verify "$SRC/catalog.json"

echo "2/4 Uploading new packs (only the catalog's; ones already there are left alone)…"
# (build/packs/packs keeps older builds too: only what the catalog lists goes.)
LIST=$(mktemp)
trap 'rm -f "$LIST"' EXIT
python3 - "$SRC/catalog.json" > "$LIST" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1]))['packs']:
    print(p['file'].removeprefix('packs/'))
PY
rclone copy "$SRC/packs" "r2:$BUCKET/packs" --files-from "$LIST" --ignore-existing --progress \
  --header-upload "Cache-Control: public, max-age=31536000, immutable" \
  --header-upload "Content-Type: application/zip"

echo "3/4 Checking every pack from outside against the catalog…"
python3 - "$SRC/catalog.json" <<'PY' | while read -r sha size file; do
import json, sys
for p in json.load(open(sys.argv[1]))['packs']:
    print(p['sha256'], p['bytes'], p['file'])
PY
  got=$(curl -sfL "$URL/$file" | sha256sum | cut -d' ' -f1) || got=unreachable
  if [ "$got" != "$sha" ]; then
    echo "  $file: differs from the catalog ($got). Not publishing the catalog." >&2
    exit 1
  fi
  echo "  $file: ok ($size bytes)"
done

echo "4/4 Publishing the catalog…"
rclone copyto "$SRC/catalog.json.sig" "r2:$BUCKET/catalog.json.sig" \
  --header-upload "Cache-Control: no-cache" --header-upload "Content-Type: application/octet-stream"
rclone copyto "$SRC/catalog.json" "r2:$BUCKET/catalog.json" \
  --header-upload "Cache-Control: no-cache" --header-upload "Content-Type: application/json"

echo "From outside:"
for f in catalog.json catalog.json.sig; do
  printf '  %s: ' "$f"
  curl -s -o /dev/null -w '%{http_code}\n' "$URL/$f" || echo "unreachable"
done
if curl -s "$URL/catalog.json" | cmp -s - "$SRC/catalog.json"; then
  echo "  the bucket's catalog is this one."
else
  echo "  the catalog there differs from this one (a cache may still hold the old one)." >&2
  exit 1
fi
echo "Done."
