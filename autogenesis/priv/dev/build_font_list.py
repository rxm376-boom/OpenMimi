"""THE FONT LIST (LLM-CALLS-PLAN E, owner Sep 26 2026).

Writes priv/fonts/google_fonts.json: every Google font the app can actually
draw, with its kind, most popular first. `Autogenesis.Fonts` reads it to say
whether a font name is real and, when the model names one that is not, to
pick a real one of the same kind.

The app draws through the google_fonts package, whose own list lags Google's
by a release or two – a font Google has and the package does not would pass
the check and then silently draw in the fallback face. So the list is the
INTERSECTION of the two, and only fonts with ordinary Latin letters.

Run by hand when the package is upgraded, then commit the JSON:

    python priv/dev/build_font_list.py

It downloads Google's metadata (https://fonts.google.com/metadata/fonts) and
reads the package's family table from the local pub cache.
"""

import glob
import json
import os
import re
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'fonts', 'google_fonts.json')

# Google's categories, as the platform names them.
KINDS = {
    'Sans Serif': 'sans-serif',
    'Serif': 'serif',
    'Display': 'display',
    'Handwriting': 'handwriting',
    'Monospace': 'monospace',
}


def package_families():
    cache = os.environ.get('PUB_CACHE') or os.path.join(os.environ.get('LOCALAPPDATA', ''), 'Pub', 'Cache')
    lock = open(os.path.join(HERE, '..', '..', '..', 'autogenesis_frontend', 'pubspec.lock'), encoding='utf-8').read()
    version = re.search(r'google_fonts:\n(?:.*\n)*?\s+version: "([^"]+)"', lock).group(1)
    matches = glob.glob(os.path.join(cache, 'hosted', 'pub.dev', f'google_fonts-{version}', 'lib', 'src', 'google_fonts_all_parts.g.dart'))
    if not matches:
        sys.exit(f'google_fonts {version} is not in the pub cache – run `flutter pub get` in autogenesis_frontend first')
    src = open(matches[0], encoding='utf-8').read()
    return {m.group(1) for m in re.finditer(r"^\s+'([^']+)': Part\w+\.(\w+),$", src, re.M) if not m.group(2).endswith('TextTheme')}


def main():
    raw = urllib.request.urlopen('https://fonts.google.com/metadata/fonts', timeout=60).read().decode('utf-8')
    meta = json.loads(raw[raw.index('{'):])['familyMetadataList']
    drawable = package_families()

    ranked = sorted(meta, key=lambda f: f.get('popularity') or 10**6)
    fonts = [
        {'family': f['family'], 'kind': KINDS[f['category']]}
        for f in ranked
        if f['family'] in drawable and 'latin' in f.get('subsets', []) and f.get('category') in KINDS
    ]

    # RENAMED FAMILIES (walk, Journey 35): Google folds a family's cuts into
    # one ("Big Shoulders Display" became "Big Shoulders") while the package
    # keeps the old names. The package still draws them, and its font picker
    # offers them, so a host's pick of one was dropped by the server without
    # a word. A package family that is a Google family's name plus more words
    # is that family under its old name: it takes the family's kind and
    # subsets. They go at the END: `Fonts.fallback/2` draws a model's unknown
    # font from the top 30 of a kind by position, so anything slotted in up
    # there moves every event's fallback face (the walk's first cut put "Open
    # Sans Condensed" third and shifted 28 of 30 sans picks).
    google = {f['family'] for f in meta}
    for name in sorted(drawable - google):
        base = max((f for f in ranked if name.startswith(f['family'] + ' ')), key=lambda f: len(f['family']), default=None)
        if base is None or 'latin' not in base.get('subsets', []) or base.get('category') not in KINDS:
            continue
        fonts.append({'family': name, 'kind': KINDS[base['category']]})

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, 'w', encoding='utf-8', newline='') as out:
        out.write('[\n' + ',\n'.join(json.dumps(f, ensure_ascii=False) for f in fonts) + '\n]\n')
    print(f'{len(fonts)} fonts -> {os.path.normpath(OUT)}')


if __name__ == '__main__':
    main()
