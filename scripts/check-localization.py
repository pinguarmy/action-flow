#!/usr/bin/env python3
"""Check that the translation tables match each other and the texts used in the source code."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / 'Sources/ActionFlowUI/Resources'
LANGUAGES = ['en', 'zh-Hans']
LITERAL = r'"((?:[^"\\\n]|\\.)*)"'
PLACEHOLDER = re.compile(r'%(?:(\d+)\$)?(?:\.\d+)?(lld|ld|d|u|@|f|%)')
# Sentences in the source code that are never shown in the interface.
NOT_SHOWN = {'GesturePadView is created programmatically'}


def unescape(text):
    return re.sub(r'\\(u\{([0-9a-fA-F]+)\}|.)', lambda m: chr(int(m[2], 16)) if m[2] else {'n': '\n', 't': '\t'}.get(m[1], m[1]), text)


def read_table(language):
    text = (RESOURCES / f'{language}.lproj/Localizable.strings').read_text('utf-8')
    table = {}
    entry = re.compile(rf'\s*(?:/\*.*?\*/|//[^\n]*|{LITERAL}\s*=\s*{LITERAL}\s*;)', re.S)
    position = 0
    while text[position:].strip():
        match = entry.match(text, position)
        assert match, f'{language}: invalid entry near {text[position:position + 80]!r}'
        if match[1] is not None:
            key = unescape(match[1])
            assert key not in table, f'{language}: duplicate key {key!r}'
            table[key] = unescape(match[2])
        position = match.end()
    return table


def placeholders(text):
    """The argument types by position, so translations may reorder numbered placeholders."""
    found = [(m[1], m[2]) for m in PLACEHOLDER.finditer(text) if m[2] != '%']
    return sorted((int(number) if number else index + 1, kind) for index, (number, kind) in enumerate(found))


def source_literals():
    """Every string literal, without comments, and whether the code certainly translates it."""
    literals = {}
    for module in ['ActionFlowCore', 'ActionFlowRuntime', 'ActionFlowUI']:
        for file in sorted((ROOT / 'Sources' / module).rglob('*.swift')):
            code = re.sub(r'^\s*//.*$', '', file.read_text('utf-8'), flags=re.M)
            for match in re.finditer(LITERAL, code):
                before = code[max(0, match.start() - 40):match.start()]
                translated = re.search(r'(AppLocalization\.(text|format)|LocalizableMessage|RuntimeError)\(\s*$', before)
                if '\\(' in match[1]:
                    continue
                key = unescape(match[1])
                literals[key] = literals.get(key) or (bool(translated), file.relative_to(ROOT))
    return literals


tables = {language: read_table(language) for language in LANGUAGES}
english, chinese = (tables[language] for language in LANGUAGES)
problems = [f'Only in one table: {key!r}' for key in sorted(set(english) ^ set(chinese))]
for key in sorted(set(english) & set(chinese)):
    if english[key] != key:
        problems.append(f'English text differs from its key: {key!r}')
    if not chinese[key]:
        problems.append(f'Empty translation: {key!r}')
    if placeholders(key) != placeholders(chinese[key]):
        problems.append(f'Different placeholders: {key!r}')

literals = source_literals()
problems += [f'Unused: {key!r}' for key in sorted(set(english) - set(literals))]
for key, (translated, file) in sorted(literals.items()):
    if key in english or key in NOT_SHOWN:
        continue
    has_words = re.search(r'[A-Za-z]{2}', re.sub(PLACEHOLDER, '', key))
    is_sentence = re.match(r'(%@)?[A-Z].*[a-z] [A-Za-z0-9%“]', key, re.S)
    is_name = re.search(r'^[a-z]+\.|://|^[A-Z][a-z]+$', key) is not None and not translated
    if has_words and ((translated and not re.search(r'^[a-z.]+\.[A-Z]|://', key)) or (is_sentence and not is_name)):
        problems.append(f'Not in the tables: {key!r} ({file})')
if problems:
    sys.exit('\n'.join(problems))
print(f'{len(english)} texts are translated, used and have matching placeholders.')

if len(sys.argv) > 1:
    for language in LANGUAGES:
        name = f'{language}.lproj/Localizable.strings'
        installed = Path(sys.argv[1]).resolve() / 'Contents/Resources' / name
        assert installed.read_bytes() == (RESOURCES / name).read_bytes(), f'Outdated app resource: {language}'
    print('The built app includes the current tables.')
