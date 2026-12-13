#!/usr/bin/env python3
"""Portable repository checks, shared by local runs and CI."""
import json
import plistlib
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'HDManager'

def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)

run('git', 'diff', '--check')
run('bash', '-n', 'tests/run_tests.sh')
run('bash', '-n', 'tests/UI/run_ui_tests.sh')
run('ruby', '-c', 'tests/prepare_ci_project.rb')
for path in (ROOT / 'tests').rglob('*.py'):
    compile(path.read_text(), str(path), 'exec')
strings = {}
for language in ('en', 'zh-Hans'):
    path = SOURCE / f'{language}.lproj' / 'Localizable.strings'
    run('plutil', '-lint', str(path))
    keys = re.findall(r'^\s*"((?:[^"\\]|\\.)*)"\s*=', path.read_text(), re.M)
    assert len(keys) == len(set(keys)), f'duplicate keys: {language}'
    strings[language] = set(keys)
assert strings['en'] == strings['zh-Hans'], f'localization mismatch: {strings["en"] ^ strings["zh-Hans"]}'
for path in list(SOURCE.glob('*.plist')) + list(SOURCE.glob('*.entitlements')) + list((ROOT / 'WQManagerShare').glob('*.plist')) + list((ROOT / 'WQManagerShare').glob('*.entitlements')):
    run('plutil', '-lint', str(path))
# WQML supports Objective-C adjacent string literals; keys themselves are literal.
used = set()
for path in SOURCE.glob('*.[mh]'):
    used.update(re.findall(r'WQML\(\s*@"([A-Z0-9_]+)"', path.read_text()))
assert used <= strings['en'], f'missing localization keys: {sorted(used - strings["en"])}'
for language in ('en', 'zh-Hans'):
    data = subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(SOURCE / f'{language}.lproj/Localizable.strings')])
    strings[language] = json.loads(data)
    historical_keys = {'CREDITS_ROLE_WORSE_QUERY', 'MIGRATION_LEGACY_BODY',
                       'BACKUP_STORAGE_PATH_VISIBLE', 'BACKUP_STORAGE_ERROR_EXISTS'}
    assert not {key for key, value in strings[language].items()
                if 'WQManager' in value and key not in historical_keys}, f'old app name in {language} UI'
    assert 'WQManager' not in (SOURCE / f'{language}.lproj/InfoPlist.strings').read_text()
    assert 'group.mumu.wqmanager.hotd0g' in strings[language]['CONTAINERS_NO_APP_GROUP']
assert 'WQManager' not in (SOURCE / 'WQMConsentStore.m').read_text()
for key in used:
    pattern = r'%(?:\d+\$)?(?:[-+0 #]*\d*(?:\.\d+)?)?(?:hh|ll|h|l|z|t|j)?[@diuoxXfFeEgGcCsSpaA]'
    # A literal "%%" is not a placeholder; drop it first, or "%% of" reads as a "% o".
    specifiers = lambda text: re.findall(pattern, text.replace('%%', ''))
    assert specifiers(strings['en'][key]) == specifiers(strings['zh-Hans'][key]), f'format mismatch: {key}'

project_text = (ROOT / 'HDManager.xcodeproj/project.xcproj').read_text()
project = json.loads(re.sub(r',\s*(?=[}\]])', '', project_text))
targets = {target['name']: target for target in project['targets']}
assert targets['HDManager']['build-settings']['IPHONEOS_DEPLOYMENT_TARGET'] == '16.0'
assert targets['WQManagerShare']['build-settings']['IPHONEOS_DEPLOYMENT_TARGET'] == '16.0'
assert targets['HDManager']['build-settings']['INFOPLIST_KEY_CFBundleDisplayName'] == 'HDmanager'
with (SOURCE / 'HDManager.entitlements').open('rb') as file:
    app_entitlements = plistlib.load(file)
with (ROOT / 'WQManagerShare/WQManagerShare.entitlements').open('rb') as file:
    share_entitlements = plistlib.load(file)
assert app_entitlements['com.apple.security.application-groups'] == share_entitlements['com.apple.security.application-groups']
with (SOURCE / 'Info-HDManager.plist').open('rb') as file:
    app_info = plistlib.load(file)
assert app_info['CFBundleURLTypes'][0]['CFBundleURLSchemes'] == ['hdmanager']
assert app_info['CFBundleDisplayName'] == 'HDmanager'
assert app_info['CFBundleName'] == 'HDmanager'
assert '#define WQM_REPOSITORY_NAME @"HDManager"' in (SOURCE / 'WQMProjectLinks.h').read_text()
with (ROOT / 'WQManagerShare/Info.plist').open('rb') as file:
    share_info = plistlib.load(file)
assert share_info['CFBundleDisplayName'] == 'HDmanager'
sign_script = (ROOT / 'scripts/sign_hdmanager_ldid.sh').read_text()
assert 'HDmanager-${MARKETING}.ipa' in sign_script
assert 'HDmanager-${MARKETING}-dSYM.zip' in sign_script
assert 'hdmanager://import' in (ROOT / 'WQManagerShare/ShareViewController.m').read_text()
share_strings = {}
for language in ('en', 'zh-Hans'):
    path = ROOT / 'WQManagerShare' / f'{language}.lproj/Localizable.strings'
    run('plutil', '-lint', str(path))
    data = subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)])
    share_strings[language] = json.loads(data)
assert set(share_strings['en']) == set(share_strings['zh-Hans'])
share_code = (ROOT / 'WQManagerShare/ShareViewController.m').read_text()
share_used = set(re.findall(r'NSLocalizedString\(@"([A-Z0-9_]+)"', share_code))
assert share_used <= set(share_strings['en'])
print('Project configuration and localization checks passed')
