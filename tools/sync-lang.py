#!/usr/bin/env python3
"""Keeps lang/*.json in step with the texts in translations/easyboard.ts (see update-translations.sh)."""
import glob, json, os, re, xml.etree.ElementTree as ET

SECTIONS = {'AppRoutingPage': 'routing', 'CrashReport': 'crash', 'BoardPage': 'soundboard', 'EbAudioPicker': 'audio_picker', 'EbField': 'common',
            'EbHotkey': 'hotkey', 'EditorPanel': 'sound_dialog', 'LibraryPage': 'library', 'Main': 'app', 'Migration': 'migration',
            'ReleaseNotesPopup': 'release_notes', 'Rust': 'msg', 'SettingsPage': 'settings', 'SetupWizard': 'setup',
            'StudioPage': 'editor', 'ThemesPage': 'themes', 'TrayMenu': 'tray', 'UpdateDialog': 'update'}
root = os.path.join(os.path.dirname(__file__), '..')
sources = {}  # English text -> contexts
for c in ET.parse(os.path.join(root, 'translations/easyboard.ts')).getroot().findall('context'):
    for m in c.findall('message'):
        sources.setdefault(m.find('source').text, set()).add(c.find('name').text)

def load(p):
    return json.load(open(p, encoding='utf-8'))

def save(p, d):
    open(p, 'w', encoding='utf-8').write(json.dumps(dict(sorted(d.items())), ensure_ascii=False, indent=2) + '\n')

def slug(s):
    w = [x for x in re.findall(r'[a-z0-9]+', re.sub(r'%\d', '', s.lower().replace("'", '').replace('’', ''))) if x not in ('the', 'a', 'an')]
    return '_'.join(w[:5] or ['text'])

en_path = os.path.join(root, 'lang/en_US.json')
en = load(en_path)
known = set(en.values())
for s, ctx in sources.items():
    if s in known:
        continue
    ctx = sorted(ctx)
    area = 'common' if len(ctx) > 1 else SECTIONS.get(ctx[0], 'app')
    i = f'{area}.{slug(s)}'
    n = 2
    while i in en:
        i = f'{area}.{slug(s)}_{n}'
        n += 1
    en[i] = s
    print('new id', i, '=', s)
for i in [i for i, s in en.items() if s not in sources]:
    print('removed id', i)
    del en[i]
save(en_path, en)
for p in glob.glob(os.path.join(root, 'lang/*.json')):
    if p == en_path:
        continue
    d = load(p)
    save(p, {i: d.get(i, s) for i, s in en.items()})
