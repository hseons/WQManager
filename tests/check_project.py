#!/usr/bin/env python3
"""Portable repository checks, shared by local runs and CI."""
import json
import plistlib
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'WQManager' / 'WQManager'
SHARE = ROOT / 'WQManager' / 'WQManagerShare'
HD = SOURCE / 'HD'

def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)

run('git', 'diff', '--check')
run('python3', 'scripts/export_hd_docs.py', '--check')
run('python3', 'tests/test_export_hd_docs.py')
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
for folder in (SOURCE, HD, SHARE):
    for path in list(folder.glob('*.plist')) + list(folder.glob('*.entitlements')):
        run('plutil', '-lint', str(path))
# WQML supports Objective-C adjacent string literals; keys themselves are literal.
used = set()
for path in SOURCE.glob('*.[mh]'):
    used.update(re.findall(r'WQML\(\s*@"([A-Z0-9_]+)"', path.read_text()))
assert used <= strings['en'], f'missing localization keys: {sorted(used - strings["en"])}'
for language in ('en', 'zh-Hans'):
    data = subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(SOURCE / f'{language}.lproj/Localizable.strings')])
    strings[language] = json.loads(data)
for key in used:
    pattern = r'%(?:\d+\$)?(?:[-+0 #]*\d*(?:\.\d+)?)?(?:hh|ll|h|l|z|t|j)?[@diuoxXfFeEgGcCsSpaA]'
    # A literal "%%" is not a placeholder; drop it first, or "%% of" reads as a "% o".
    specifiers = lambda text: re.findall(pattern, text.replace('%%', ''))
    assert specifiers(strings['en'][key]) == specifiers(strings['zh-Hans'][key]), f'format mismatch: {key}'

# The share extension's own strings.
share_strings = {}
for language in ('en', 'zh-Hans'):
    path = SHARE / f'{language}.lproj/Localizable.strings'
    run('plutil', '-lint', str(path))
    share_strings[language] = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(path)]))
assert set(share_strings['en']) == set(share_strings['zh-Hans']), 'share extension localization mismatch'
share_used = set(re.findall(r'NSLocalizedString\(@"([A-Z0-9_]+)"', (SHARE / 'ShareViewController.m').read_text()))
assert share_used <= set(share_strings['en']), f'missing share keys: {sorted(share_used - set(share_strings["en"]))}'

# One project, two apps: WQManager and HD Manager, each with its share extension.
project_text = (ROOT / 'WQManager/WQManager.xcodeproj/project.xcproj').read_text()
project = json.loads(re.sub(r',\s*(?=[}\]])', '', project_text))
targets = {target['name']: target['build-settings'] for target in project['targets']}
folders = {entry['path']: entry for entry in project['files'] if entry.get('kind') == 'folder'}
def exclusions(folder, target):
    return {path for rule in folders[folder].get('membership-exceptions', []) if rule['target'] == target
            for path in rule.get('exclusions', [])}
def plist(path):
    with path.open('rb') as file:
        return plistlib.load(file)
def groups(path):
    return plist(path)['com.apple.security.application-groups']
APPS = {
    # target: (share target, bundle id, iOS, display name, scheme, App Group, entitlements, share entitlements, Info.plist, share Info.plist)
    'WQManager': ('WQManagerShare', 'mumu.pduola.WQManager', '26.0', 'WQManager', 'wqmanager', 'group.mumu.wqmanager',
                  SOURCE / 'WQManager.entitlements', SHARE / 'WQManagerShare.entitlements', SOURCE / 'Info.plist', SHARE / 'Info.plist'),
    'HDManager': ('HDManagerShare', 'mumu.pduola.HDManager', '16.0', 'HDmanager', 'hdmanager', 'group.mumu.wqmanager.hotd0g',
                  HD / 'HDManager.entitlements', SHARE / 'HDManagerShare.entitlements', HD / 'Info-HDManager.plist', SHARE / 'Info-HDManagerShare.plist'),
}
assert set(targets) == {name for name in APPS} | {app[0] for app in APPS.values()}, sorted(targets)
for name, (share, bundle, ios, display, scheme, group, entitlements, share_entitlements, info, share_info) in APPS.items():
    app, extension = targets[name], targets[share]
    hd = name == 'HDManager'
    for field in ('MARKETING_VERSION', 'CURRENT_PROJECT_VERSION'):
        assert app[field] == extension[field], f'{name}/{share}: {field} mismatch'
    assert plist(info)['WQMReleaseVersion'] == '$(MARKETING_VERSION)', name
    assert f"## [{app['MARKETING_VERSION']}] — " in (ROOT / ('docs/hd' if hd else '') / 'CHANGELOG.md').read_text(), name
    if hd:
        badge = (ROOT / 'docs/hd/images/readme-badges.svg').read_text()
        version = app['MARKETING_VERSION']
        assert f'>{version}</text>' in badge and f'Version {version},' in badge, 'HD version badge'
        for readme in (ROOT / 'docs/hd').glob('README*.md'):
            assert f'alt="version {version} ' in readme.read_text(), readme
    for settings in (app, extension):
        assert settings['IPHONEOS_DEPLOYMENT_TARGET'] == ios, name
        assert ('HD_MANAGER=1' in settings.get('GCC_PREPROCESSOR_DEFINITIONS', [])) == hd, name
    assert app['PRODUCT_BUNDLE_IDENTIFIER'] == bundle and extension['PRODUCT_BUNDLE_IDENTIFIER'] == bundle + '.Share'
    assert ROOT / 'WQManager' / app['CODE_SIGN_ENTITLEMENTS'] == entitlements
    assert ROOT / 'WQManager' / extension['CODE_SIGN_ENTITLEMENTS'] == share_entitlements
    assert ROOT / 'WQManager' / app['INFOPLIST_FILE'] == info
    assert ROOT / 'WQManager' / extension['INFOPLIST_FILE'] == share_info
    assert groups(entitlements) == groups(share_entitlements) == [group], name
    info_plist = plist(info)
    assert info_plist['CFBundleURLTypes'][0]['CFBundleURLSchemes'] == [scheme], name
    assert info_plist['CFBundleDisplayName'] == display and plist(share_info)['CFBundleDisplayName'] == display, name
    assert app.get('INFOPLIST_KEY_CFBundleDisplayName', display) == display, name
    assert share in project['targets'][[t['name'] for t in project['targets']].index(name)]['dependencies']
# scripts/check_release.sh knows each app: its default App Group, changelog and signing script.
release_check = (ROOT / 'scripts/check_release.sh').read_text()
release_apps = {name: rest for name, *rest in re.findall(
    r'\n  (\w+)\)\n    DEFAULT_GROUP="([^"]+)"; CHANGELOG="([^"]+)"\n'
    r'    SIGNER="([^"]+)"; SIGNER_IDENTITY=([01]) ;;', release_check)}
assert set(release_apps) == set(APPS), sorted(release_apps)
for name, (group, changelog, signer, identity) in release_apps.items():
    assert group == APPS[name][5], name
    assert (ROOT / changelog).is_file() and (ROOT / signer).is_file(), name
    # Only HD Manager's signer writes application-identifier (siriactionsd needs it).
    assert identity == ('1' if name == 'HDManager' else '0'), name
    assert ('application-identifier' in plist(APPS[name][6])) == (identity == '1'), name
assert {'WQManager', 'HDManager'} <= set(folders['WQManager']['target-membership'])
assert {'WQManagerShare', 'HDManagerShare'} <= set(folders['WQManagerShare']['target-membership'])
# HD Manager's own code and files never reach WQManager; each app ships only its own documents.
hd_only = {'Hotd0gShim.m', 'Hotd0gShim.h', 'WQMSandboxTokenStore.m', 'WQMSandboxTokenStore.h',
           'WQMActivationViewController.m', 'WQMActivationViewController.h',
           'WQDirectContainerList.m', 'WQDirectContainerList.h'}
hd_files = {str(path.relative_to(SOURCE)) for path in HD.rglob('*') if path.is_file() and '.xcassets/' not in str(path)
            and path.suffix != '.strings'} | {'HD/HD.xcassets', '/Localized: HD/InfoPlist.strings'}
assert hd_only | hd_files <= exclusions('WQManager', 'WQManager'), sorted((hd_only | hd_files) - exclusions('WQManager', 'WQManager'))
wq_documents = {f'Resources/{path.name}' for path in (HD / 'Resources').glob('*.md')}
assert wq_documents | {'/Localized: InfoPlist.strings'} <= exclusions('WQManager', 'HDManager')
for path in hd_only:
    assert (SOURCE / path).exists(), path
links = (SOURCE / 'WQMProjectLinks.h').read_text()
# Per-app identity: the HD branch of WQMProjectLinks.h, then WQManager's.
identity = dict(zip(('HDManager', 'WQManager'),
                    re.search(r'#ifdef HD_MANAGER\n(.*?)#else\n(.*?)#endif', links, re.S).groups()))
for name, (_, _, _, display, scheme, *_rest) in APPS.items():
    assert f'#define WQM_REPOSITORY_NAME @"{name}"' in identity[name], name
    assert f'#define WQM_APP_NAME @"{display}"' in identity[name], name
    assert f'#define WQM_URL_SCHEME @"{scheme}"' in identity[name], name
sign_script = (ROOT / 'scripts/sign_hdmanager_ldid.sh').read_text()
assert 'WQManager/WQManager/HD/HDManager.entitlements' in sign_script and 'HDManagerShare.appex' in sign_script

# The app's own name is {APP} in shared text, filled in per target (WQM_APP_NAME).
# "WQManager Backups" is a folder on disk and keeps its name; two lines name the
# original WQManager on purpose.
historical = {'MIGRATION_LEGACY_BODY', 'CREDITS_ROLE_WORSE_QUERY'}
for language in ('en', 'zh-Hans'):
    named = {key for key, value in strings[language].items()
             if re.search(r'WQManager(?! Backups)', value) and key not in historical}
    assert not named, f'{language}: write {{APP}} instead of the app name: {sorted(named)}'
    assert not any('HDmanager' in value for value in strings[language].values()), language
    assert not any('WQManager' in value or 'HDmanager' in value for value in share_strings[language].values())
assert 'WQManager' not in (SOURCE / 'WQMConsentStore.m').read_text()
for path in list(SOURCE.glob('*.[mh]')) + list(SHARE.glob('*.[mh]')):
    if path.name != 'WQMProjectLinks.h':
        assert 'HDmanager' not in path.read_text(), f'use WQM_APP_NAME in {path.name}'
print('Project configuration and localization checks passed')
