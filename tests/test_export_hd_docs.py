#!/usr/bin/env python3
"""Exercise the document exporter using an isolated, synthetic source tree."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class ExportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.repo = self.base / 'project'
        self.script = self.repo / 'scripts/export_hd_docs.py'
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(ROOT / 'scripts/export_hd_docs.py', self.script)
        self.hd = self.repo / 'docs/hd'
        self.hd.mkdir(parents=True)
        self.readme = self.hd / 'README.md'
        self.readme.write_text('[Build](BUILDING.md#requirements)\n<img src="../images/a.png">\n'
                               '<source srcset="../images/a.png 1x, ../images/b.png 2x">\n'
                               '[Other](https://example.org/a)\n```\n[ignore](unused)\n```\n')
        (self.hd / 'BUILDING.md').write_text('## Requirements\n[Home](README.md)\n')
        images = self.repo / 'docs/images'
        images.mkdir()
        for name in ['a.png', 'b.png']:
            (images / name).write_bytes(b'fixture')

    def call(self, *args, error=None):
        result = subprocess.run([sys.executable, self.script, *args], capture_output=True, text=True)
        if error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_links_and_repeatability(self):
        self.call('--check')
        self.assertEqual(list(self.base.iterdir()), [self.repo])
        copies = []
        for name in ['first', 'second']:
            out = self.base / name
            out.mkdir()
            self.call('--output', out)
            copies.append({p.relative_to(out): p.read_bytes() for p in out.rglob('*') if p.is_file()})
            text = (out / 'README.md').read_text()
            self.assertIn('(docs/BUILDING.md#requirements)', text)
            self.assertIn('src="docs/images/a.png"', text)
            self.assertIn('docs/images/b.png 2x', text)
            self.assertIn('https://example.org/a', text)
            self.assertIn('(../README.md)', (out / 'docs/BUILDING.md').read_text())
            self.call('--output', out, error='not empty')
        self.assertEqual(*copies)

    def test_main_tree_and_missing_images(self):
        main = self.repo / 'README.md'
        main.write_text('[missing](docs/typo.md)')
        self.call('--check', error='README.md:1')
        main.write_text('[HD](docs/hd/README.md)')
        (self.repo / 'docs/images/b.png').unlink()
        self.call('--check', error='docs/hd/README.md:3')

    def test_invalid_links_and_destinations(self):
        self.call('--output', self.repo / 'new', error='repository')
        self.call('--output', self.base / 'dir/../out', error='unsafe')
        for target in ['missing.md', '../../../outside', '../../scripts/export_hd_docs.py']:
            self.readme.write_text(f'header\n[link]({target})\n')
            self.call('--check', error='docs/hd/README.md:2')
        self.readme.write_text('[link](../images/a.png)\n')
        (self.hd / 'images').mkdir()
        (self.hd / 'images/a.png').write_bytes(b'collision')
        self.call('--check', error='collision')
        (self.hd / 'images/a.png').unlink()
        (self.hd / 'images/a.png').symlink_to(self.script)
        self.call('--check', error='unsafe')


if __name__ == '__main__':
    unittest.main()
