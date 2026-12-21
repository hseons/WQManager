#!/usr/bin/env python3
"""Validate HD documentation or export its standalone, local reading tree."""
import argparse
import os
import posixpath
import re
import sys
from pathlib import Path
from urllib.parse import quote, unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
HD = ROOT / 'docs/hd'
TOP = {'CHANGELOG.md', 'DISCLAIMER.md', 'SAFETY.md', 'THIRD_PARTY_NOTICES.md'}
SHARED_NOTES = {'BACKUP_ENCRYPTION_PLAN.md', 'BACKUP_ENCRYPTION_RESEARCH.md',
                'BACKUP_RESTORE_PLAN.md', 'SCAN_INDEX_PLAN.md'}
IMAGES = {'.png', '.jpg', '.jpeg', '.svg', '.webp', '.gif'}
# Inline links, reference definitions and HTML attributes used by the READMEs.
LINK = re.compile(r'''(?P<start>\]\(\s*<?|^\s*\[[^\]]+\]:\s*<?|\b(?:src|href)\s*=\s*["'])(?P<url>[^\s<>"')]+)'''
                  r'''|(?P<set>\bsrcset\s*=\s*["'])(?P<images>[^"']+)''', re.I)


def rewrite(text, link):
    lines = []
    fence = None
    for number, line in enumerate(text.splitlines(keepends=True), 1):
        mark = re.match(r'^\s*(`{3,}|~{3,})', line)
        if mark:
            if not fence:
                fence = mark[1]
            elif mark[1].startswith(fence):
                fence = None
        elif not fence:
            def replace(match):
                if match['url']:
                    return match['start'] + link(match['url'], number)
                candidates = re.sub(r'(^|,)(\s*)([^,\s]+)',
                                    lambda m: m[1] + m[2] + link(m[3], number), match['images'])
                return match['set'] + candidates
            line = LINK.sub(replace, line)
        lines.append(line)
    return ''.join(lines)


def mapped(path):
    if path.parent == HD and path.suffix == '.md':
        return Path(path.name) if path.name in TOP or path.name.startswith('README') else Path('docs', path.name)
    if path == ROOT / 'LICENSE':
        return Path('LICENSE')
    if path.parent == ROOT / 'docs' and path.name in SHARED_NOTES:
        return Path('docs', path.name)
    for base in (HD / 'images', ROOT / 'docs/images'):
        if base in path.parents and path.suffix.lower() in IMAGES:
            return Path('docs/images') / path.relative_to(base)
    return None


def plan():
    sources, contents, errors = {}, {}, []
    pending = []

    def include(path, where):
        dest = mapped(path)
        if not dest or not path.is_file() or path.resolve() != path:
            raise ValueError(f'{where}: missing or unsafe resource: {path.name}')
        if dest in sources and sources[dest] != path:
            raise ValueError(f'{where}: collision at {dest}: {sources[dest].relative_to(ROOT)}')
        if dest not in sources:
            sources[dest] = path
            pending.append(dest)
        return dest

    for path in sorted(HD.rglob('*')):
        if path.suffix == '.md' or path.suffix.lower() in IMAGES:
            include(path, f'{path.relative_to(ROOT)}:1')
    if Path('README.md') not in sources:
        raise ValueError('docs/hd/README.md:1: missing document')
    # The main tree has a different link base. Validate it without exporting it.
    for source in [*ROOT.glob('README*.md'), ROOT / 'CHANGELOG.md', ROOT / 'docs/BUILDING.md',
                   ROOT / 'docs/ARCHITECTURE.md', *ROOT.glob('docs/RELEASE_0.7.2.md')]:
        if not source.exists():
            continue

        def main_link(url, number):
            parts = urlsplit(url)
            if not parts.scheme and not parts.netloc and parts.path:
                path = (source.parent / unquote(parts.path)).resolve()
                if (ROOT not in path.parents and path != ROOT) or not path.exists():
                    errors.append(f'{source.relative_to(ROOT)}:{number}: broken local link: {url}')
            return url

        rewrite(source.read_text(encoding='utf-8'), main_link)

    # Process newly referenced shared images and design notes as well.
    for dest in pending:
        source = sources[dest]
        if source.suffix != '.md':
            contents[dest] = source.read_bytes()
            continue

        def relocate(url, number):
            parts = urlsplit(url)
            if parts.scheme or parts.netloc or not parts.path:
                return url
            path = Path(os.path.normpath(source.parent / unquote(parts.path)))
            try:
                target = include(path, f'{source.relative_to(ROOT)}:{number}')
            except ValueError as exc:
                errors.append(str(exc))
                return url
            return quote(posixpath.relpath(target, dest.parent), safe='/.-_') + url[len(parts.path):]

        contents[dest] = rewrite(source.read_text(encoding='utf-8'), relocate).encode('utf-8')
    if errors:
        raise ValueError('\n'.join(errors))
    for dest, data in contents.items():
        if dest.suffix != '.md':
            continue

        def validate(url, number):
            parts = urlsplit(url)
            if not parts.scheme and not parts.netloc and parts.path:
                target = Path(os.path.normpath(dest.parent / unquote(parts.path)))
                if target not in contents:
                    raise ValueError(f'{dest}:{number}: broken mirror link: {url}')
            return url

        rewrite(data.decode('utf-8'), validate)
    return contents


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check', action='store_true')
    mode.add_argument('--output', type=Path, metavar='EMPTY_DIRECTORY')
    args = parser.parse_args()
    out = args.output
    if out:
        if '..' in out.parts or out.is_symlink():
            raise ValueError('unsafe output path')
        out = out.resolve()
        if out == ROOT or ROOT in out.parents:
            raise ValueError('output must be outside the repository')
        if out.exists() and (not out.is_dir() or any(out.iterdir())):
            raise ValueError('output is not empty or not a directory')
    files = plan()
    if out:
        out.mkdir(parents=True, exist_ok=True)
        for name, data in sorted(files.items()):
            path = out / name
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.resolve() != path:
                raise ValueError(f'unsafe destination: {name}')
            with path.open('xb') as stream:
                stream.write(data)
    print(f'{len(files)} files: source and mirror links OK' + (f' -> {out}' if out else ''))


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
