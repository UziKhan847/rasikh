#!/usr/bin/env bash
# Publishes the app's builds to the R2 bucket, for the download page
# (site/index.html): each under a fixed name in releases/ (the page's links
# never change), and kept under releases/v<version>/.
#
#   RASIKH_DL_URL=https://dl.example.com tool/release/upload_release.sh
#
# What it takes, where there is one (a missing one is left as it is there):
#   build/app/outputs/flutter-apk/app-arm64-v8a-release.apk   rasikh-android-arm64.apk
#     (or rasikh_<version>_app-arm64-v8a-release.apk, if renamed)
#   build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk rasikh-android-armv7.apk
#   build/Rasikh-x86_64.AppImage                              Rasikh-x86_64.AppImage
#   build/rasikh-windows-x64.zip  (made on Windows)            rasikh-windows-x64.zip
#
# A version, once published, never changes: if releases/v<version>/ holds a
# different file of the same name, it stops (bump the version in pubspec).
# The upload key comes from ~/.config/rasikh/r2.env, as for the packs.
set -euo pipefail

cd "$(dirname "$0")/../.."
URL="${RASIKH_DL_URL:?set RASIKH_DL_URL, e.g. https://dl.example.com}"
URL="${URL%/}"
BUCKET="${RASIKH_R2_BUCKET:-rasikh-dl}"
ENV="$HOME/.config/rasikh/r2.env"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
OUT=build/release

[ -f "$ENV" ] || { echo "No $ENV (see tool/packs/upload_r2.sh)." >&2; exit 1; }
# shellcheck disable=SC1090
set -a; . "$ENV"; set +a
: "${R2_ACCOUNT_ID:?missing in $ENV}" "${R2_ACCESS_KEY_ID:?missing in $ENV}" "${R2_SECRET_ACCESS_KEY:?missing in $ENV}"
export RCLONE_CONFIG_R2_TYPE=s3
export RCLONE_CONFIG_R2_PROVIDER=Other
export RCLONE_CONFIG_R2_ENDPOINT="https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com"
export RCLONE_CONFIG_R2_REGION=auto
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
unset R2_SECRET_ACCESS_KEY R2_ACCESS_KEY_ID

rm -rf "$OUT"
mkdir -p "$OUT"
declare -A TYPE=(
  [rasikh-android-arm64.apk]=application/vnd.android.package-archive
  [rasikh-android-armv7.apk]=application/vnd.android.package-archive
  [Rasikh-x86_64.AppImage]=application/octet-stream
  [rasikh-windows-x64.zip]=application/zip
)
take() { # source, name
  if [ -f "$1" ]; then cp "$1" "$OUT/$2"; echo "  $2 ← $1"; else echo "  $2: no $1, left as it is"; fi
}
echo "1/4 Version $VERSION:"
APK=build/app/outputs/flutter-apk
ARM64=$APK/app-arm64-v8a-release.apk
# The arm64 APK may have been renamed after the build to rasikh_<version>_…
[ -f "$ARM64" ] || ARM64=$APK/rasikh_${VERSION}_app-arm64-v8a-release.apk
take "$ARM64" rasikh-android-arm64.apk
take build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk rasikh-android-armv7.apk
take build/Rasikh-x86_64.AppImage Rasikh-x86_64.AppImage
take build/rasikh-windows-x64.zip rasikh-windows-x64.zip
NAMES=$(cd "$OUT" && ls)
[ -n "$NAMES" ] || { echo "Nothing to publish." >&2; exit 1; }

echo "2/4 Checking v$VERSION isn't published with other files…"
for n in $NAMES; do
  there=$(curl -sfL "$URL/releases/v$VERSION/$n" | sha256sum | cut -d' ' -f1) || there=
  here=$(sha256sum "$OUT/$n" | cut -d' ' -f1)
  empty=$(printf '' | sha256sum | cut -d' ' -f1)
  if [ -n "$there" ] && [ "$there" != "$empty" ] && [ "$there" != "$here" ]; then
    echo "  releases/v$VERSION/$n is another build: bump the version in pubspec.yaml." >&2
    exit 1
  fi
done

# The checksums: this release's, and the ones before for what isn't here.
curl -sfL "$URL/releases/SHA256SUMS.txt" > "$OUT/.old-sums" || : > "$OUT/.old-sums"
(cd "$OUT" && sha256sum $NAMES > .new-sums)
python3 - "$OUT" <<'PY'
import sys, os
d = sys.argv[1]
def read(p):
    out = {}
    for line in open(p):
        parts = line.split()
        if len(parts) == 2:
            out[parts[1].lstrip('*')] = parts[0]
    return out
sums = read(f'{d}/.old-sums')
sums.update(read(f'{d}/.new-sums'))
with open(f'{d}/SHA256SUMS.txt', 'w') as f:
    for name in sorted(sums):
        f.write(f'{sums[name]}  {name}\n')
os.remove(f'{d}/.old-sums'); os.remove(f'{d}/.new-sums')
PY

echo "3/4 Uploading…"
for n in $NAMES; do
  rclone copyto "$OUT/$n" "r2:$BUCKET/releases/v$VERSION/$n" --ignore-existing \
    --header-upload "Cache-Control: public, max-age=31536000, immutable" \
    --header-upload "Content-Type: ${TYPE[$n]}"
  rclone copyto "$OUT/$n" "r2:$BUCKET/releases/$n" --progress \
    --header-upload "Cache-Control: no-cache" \
    --header-upload "Content-Type: ${TYPE[$n]}" \
    --header-upload "Content-Disposition: attachment; filename=\"$n\""
done
rclone copyto "$OUT/SHA256SUMS.txt" "r2:$BUCKET/releases/SHA256SUMS.txt" \
  --header-upload "Cache-Control: no-cache" --header-upload "Content-Type: text/plain; charset=utf-8"

echo "4/4 Checking from outside…"
for n in $NAMES; do
  got=$(curl -sfL "$URL/releases/$n" | sha256sum | cut -d' ' -f1) || got=unreachable
  want=$(sha256sum "$OUT/$n" | cut -d' ' -f1)
  if [ "$got" = "$want" ]; then echo "  $n: ok"; else echo "  $n: differs ($got), a cache may hold the old one" >&2; fi
done
echo "Done. Rebuild the page for the new version: tool/site/build_site.sh"
