"""Regenerate the offline shortcode index from Unicode CLDR and Emoji data."""
import json
import re
import subprocess
from collections import defaultdict
from pathlib import Path

root = Path(__file__).resolve().parents[1]
cldr = 'https://raw.githubusercontent.com/unicode-org/cldr-json/48.1.0'


def read(name, url):
    cache = root / '.build' / name
    if not cache.exists():
        cache.parent.mkdir(parents=True, exist_ok=True)
        data = subprocess.check_output(['curl', '-fsSL', '--retry', '3', url])
        cache.write_bytes(data)
    return cache.read_text(encoding='utf-8')


# CLDR omits variation selectors. Recover fully qualified sequences so macOS
# renders symbols such as hearts with the color emoji font.
qualified = {}
for line in read('emoji-test-17.txt', 'https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt').splitlines():
    if '; fully-qualified' in line:
        sequence = ''.join(chr(int(code, 16)) for code in line.split(';')[0].split())
        qualified[sequence.replace('\ufe0f', '')] = sequence

names = {}
keywords = defaultdict(set)
for language, suffix in [('zh', 'zh'), ('zh-Hant', 'hant')]:
    for group, prefix in [('annotations', ''), ('annotationsDerived', 'derived-')]:
        url = f'{cldr}/cldr-json/cldr-annotations-{prefix}full/{group}/{language}/annotations.json'
        data = json.loads(read(f'cldr-{prefix}{suffix}.json', url))[group]['annotations']
        for key, values in data.items():
            emoji = qualified.get(key.replace('\ufe0f', ''))
            if not emoji:
                continue
            for name in values.get('tts', []):
                names.setdefault(name.lower(), emoji)
            if group == 'annotations':
                for word in values.get('default', []):
                    if re.fullmatch(r'[一-鿿A-Za-z]{2,12}', word):
                        keywords[word.lower()].add(emoji)

# Avoid guessing when multiple emoji share the same keyword.
for word, candidates in keywords.items():
    if len(candidates) == 1:
        names.setdefault(word, next(iter(candidates)))

resources = root / 'Resources'
resources.mkdir(exist_ok=True)
(resources / 'Emoji.json').write_text(json.dumps(names, ensure_ascii=False, indent=2, sort_keys=True) + '\n')
(resources / 'Unicode-LICENSE.txt').write_text(read('cldr-license.txt', f'{cldr}/LICENSE'))
print(f'{len(names)} names, {len(set(names.values()))} emoji')
