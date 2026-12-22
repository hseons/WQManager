#!/usr/bin/env python3
"""Prepare only synthetic UI fixture files in the installed simulator app."""
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import struct
import zlib
from datetime import datetime, timedelta, timezone
from pathlib import Path

udid = sys.argv[1] if len(sys.argv) > 1 else 'booted'
bundle = sys.argv[2] if len(sys.argv) > 2 else 'mumu.pduola.WQManager'
container = subprocess.check_output(['xcrun', 'simctl', 'get_app_container', udid, bundle, 'data'], text=True).strip()
(Path(container) / 'Documents').mkdir(parents=True, exist_ok=True)
root = Path(container) / 'tmp/WQMContainerFixture/Documents'
root.mkdir(parents=True, exist_ok=True)
identity_plist = root.parent / '.com.apple.mobile_container_manager.metadata.plist'
with identity_plist.open('wb') as file:
    plistlib.dump({'MCMMetadataIdentifier': 'com.example.social'}, file)
# The directory snapshot UI test appends to this file between captures.
cache = root.parent / 'Library/Caches/fixture-cache.bin'
cache.parent.mkdir(parents=True, exist_ok=True)
cache.touch(exist_ok=True)
temporary = root.parent / 'tmp/cache-navigation.tmp'
temporary.parent.mkdir(parents=True, exist_ok=True)
temporary.write_text('Synthetic cache navigation fixture', encoding='utf-8')
# Seed distinct history before the first launch. Normal fixture scans then append
# the current size, so the newest and oldest samples cannot accidentally match.
history = Path(container) / 'Library/Application Support/WQManager/ScanHistory.plist'
if not history.exists():
    history.parent.mkdir(parents=True, exist_ok=True)
    identity = root.parent.stat()
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    rows = [{'Date': now - timedelta(hours=hours), 'Apps': apps} for hours, apps in (
        (3, {'com.apple.mobileslideshow': {'Bytes': 8_000_000_000, 'Device': 1, 'Inode': 1}}),
        (2, {'com.example.social': {'Bytes': 12_000_000_000, 'Device': identity.st_dev, 'Inode': identity.st_ino}}),
    )]
    with history.open('xb') as file:
        plistlib.dump(rows, file, fmt=plistlib.FMT_BINARY)
# Reuse a fixture rather than touching any app-managed or imported user data.
path = root / 'inspection.sqlite'
if not path.exists():
    with sqlite3.connect(path) as database:
        database.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, text TEXT, attachment BLOB)')
        database.executemany('INSERT INTO messages VALUES (?, ?, ?)', [(index, f'Fixture row {index} · 中文', b'fixture') for index in range(1, 206)])
# Extensionless copy exercises header detection (`SQLite format 3`), like Mail's
# `Envelope Index`. A copy keeps the extension-based and header paths separate.
extensionless = root / 'inspection-database'
if not extensionless.exists():
    shutil.copyfile(path, extensionless)
with (root / 'inspection.plist').open('wb') as file:
    plistlib.dump({'nested': {'theme': 'dark', 'enabled': True}, 'items': ['one', 'two']}, file, fmt=plistlib.FMT_BINARY)
(root / 'large.txt').write_text(('Synthetic preview line\n' * 100000), encoding='utf-8')
# Space Lens move and copy (testSpaceLensMoveAndCopyToAnotherApp): fresh every
# run, in 社交's fixture and in 剪辑's (WQM_UI_MOVECOPY), with one name clash.
move_root = root / 'MoveCopy Fixture'
shutil.rmtree(move_root, ignore_errors=True)
(move_root / 'Bundle').mkdir(parents=True)
(move_root / 'move-me.txt').write_text('move me', encoding='utf-8')
(move_root / 'copy-me.txt').write_text('copy me', encoding='utf-8')
(move_root / 'Bundle' / 'inside.txt').write_text('inside', encoding='utf-8')
editor = Path(container) / 'tmp/WQMContainerFixtureEditor'
shutil.rmtree(editor / 'Documents' / 'Projects', ignore_errors=True)
(editor / 'Documents' / 'Projects').mkdir(parents=True)
(editor / 'Documents' / 'Projects' / 'copy-me.txt').write_text('already here', encoding='utf-8')
export_root = root / 'Export Fixture'
export_root.mkdir(parents=True, exist_ok=True)
for name, size in (('voice.m4a', 1024 * 1024), ('report.pdf', 1024 * 1024), ('archive.zip', 1024 * 1024)):
    path = export_root / name
    if not path.exists():
        path.write_bytes(b'\0' * size)
duplicate = b'duplicate-fixture-content' * 80000
for name in ('duplicate-a.jpg', 'duplicate-b.jpg'):
    path = export_root / name
    if not path.exists():
        path.write_bytes(duplicate)
print('Prepared synthetic plist, SQLite and large-text UI fixtures')

# Stream a high-resolution PNG without retaining an uncompressed image in RAM.
def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
compressor = zlib.compressobj()
row = b'\x00' + b'\x24\x80\xa0' * 8000
encoded = bytearray()
for index in range(4000):
    encoded.extend(compressor.compress(row))
encoded.extend(compressor.flush())
(root / 'large.png').write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 8000, 4000, 8, 2, 0, 0, 0)) + chunk(b'IDAT', bytes(encoded)) + chunk(b'IEND', b''))
