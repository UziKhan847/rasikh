#!/usr/bin/env bash
# Builds the download page (site/) into build/site, ready to put on
# Cloudflare Pages (or any static host):
#
#   RASIKH_DL_URL=https://dl.example.com \
#   RASIKH_TELEGRAM_URL=https://t.me/example \
#   tool/site/build_site.sh
#
# Optional: RASIKH_TELEGRAM_URL (without it the page has no Telegram part) and
# RASIKH_WEB_URL (the web app; without it the page doesn't speak of one).
#
# It asks the download server which files are there: one that isn't (Windows,
# say) is "Coming soon". So upload first (tool/release/upload_release.sh),
# then build. The version shown is pubspec.yaml's, which must be uploaded.
# The addresses aren't in the repo: they come from the environment.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${RASIKH_DL_URL:?set RASIKH_DL_URL, e.g. https://dl.example.com}"
exec python3 - <<'PY'
import html, os, re, shutil, subprocess, sys

DL = os.environ['RASIKH_DL_URL'].rstrip('/')
TELEGRAM = os.environ.get('RASIKH_TELEGRAM_URL', '')
WEB = os.environ.get('RASIKH_WEB_URL', '')
for name, url in (('RASIKH_DL_URL', DL), ('RASIKH_TELEGRAM_URL', TELEGRAM), ('RASIKH_WEB_URL', WEB)):
    if url and not re.fullmatch(r"https?://[^\s\"'<>\\]+", url):
        sys.exit(f'{name} is not a web address: {url}')
VERSION = re.search(r'^version: *([^+\s]+)', open('pubspec.yaml').read(), re.M)[1]
OUT, A = 'build/site', 'site/assets/'

def there(path):
    return subprocess.run(['curl', '-sfIL', '--max-time', '20', '-o', os.devnull, f'{DL}/releases/{path}']).returncode == 0

FILES = {'ANDROID': 'rasikh-android-arm64.apk', 'ANDROID32': 'rasikh-android-armv7.apk',
         'LINUX': 'Rasikh-x86_64.AppImage', 'WINDOWS': 'rasikh-windows-x64.zip'}
links = {}
for key, name in FILES.items():
    links[key] = f'{DL}/releases/{name}' if there(name) else ''
    print(f"  {name}: {'there' if links[key] else 'not uploaded: shown as coming soon'}")
if not any(links.values()):
    sys.exit(f'No release found at {DL}/releases/: upload one first, or check the address.')
if not there(f'v{VERSION}/{FILES["ANDROID"]}') and not there(f'v{VERSION}/{FILES["LINUX"]}'):
    print(f'  NOTE: {VERSION} (pubspec.yaml) is not uploaded: the links give an older version.', file=sys.stderr)

def inner(path):
    s = open(A + path).read()
    return re.sub(r'</svg>\s*$', '', re.sub(r'^<svg[^>]*>', '', s))

t = open('site/page.template.html').read()
for name, on in (('web', WEB), ('telegram', TELEGRAM)):
    t = re.sub(rf'<!--if {name}-->(.*?)<!--end-->', (lambda m: m[1]) if on else '', t, flags=re.S)
parts = {
    '__SPRITE__': open(A + 'icon-sprite.svg').read(),
    '__MARK__': ''.join(f'<path d="{d}"/>' for d in re.findall(r'<path d="([^"]+)"/>', open(A + 'calligraphy-mark.svg').read())),
    '{{VERSION}}': VERSION, '{{DL}}': DL, '{{TELEGRAM}}': html.escape(TELEGRAM), '{{WEB}}': WEB,
    '{{NOSCRIPT}}': ' · '.join(f'<a href="{u}">{FILES[k]}</a>' for k, u in links.items() if u),
    **{'{{' + k + '}}': v for k, v in links.items()},
    '__TJ__': inner('fatiha-madani-tajwid.svg'), '__IP__': inner('fatiha-indopak.svg'),
}
for k, v in parts.items():
    if k not in t and k not in ('{{TELEGRAM}}',):
        sys.exit(f'{k} is not in the template')
    t = t.replace(k, v)
left = re.findall(r'\{\{\w+\}\}|__[A-Z]+__|<!--(?:if|end)', t)
if left:
    sys.exit(f'Placeholders left: {left}')

# A slip in the script leaves the page without its downloads: checked, with Node.
if shutil.which('node'):
    for s in re.findall(r'<script>(.*?)</script>', t, re.S):
        if subprocess.run(['node', '--check', '-'], input=s, text=True).returncode:
            sys.exit('The script in the page has an error (above).')

shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(OUT)
open(f'{OUT}/index.html', 'w').write(t)
shutil.copytree(A + 'fonts', f'{OUT}/fonts')
for src, dst in (('favicon-64.png', 'favicon.png'), ('app-icon-round-160.webp', 'icon.webp'),
                 ('thumb-indopak.webp', 'page-indopak.webp'), ('thumb-madani-tajwid.webp', 'page-madani.webp')):
    shutil.copyfile(A + src, f'{OUT}/{dst}')
# Cloudflare Pages reads this: the page may load nothing from elsewhere.
open(f'{OUT}/_headers', 'w').write('''/*
  Content-Security-Policy: default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
/fonts/*
  Cache-Control: public, max-age=31536000, immutable
''')
print(f"Built {OUT} (version {VERSION}; Telegram: {'yes' if TELEGRAM else 'no'}; web app: {'yes' if WEB else 'no'})")
PY
