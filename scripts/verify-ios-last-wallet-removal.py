#!/usr/bin/env python3
"""Keep the real-Keychain remove/cold-restore/cold-PIN-open journey on an owned Simulator."""
import argparse
import json
from pathlib import Path
import plistlib
import runpy
import secrets
import subprocess

ROOT = Path(__file__).resolve().parents[1]
IOS = runpy.run_path(str(ROOT / 'scripts/signing-ui-ios.py'))
SELECTOR = 'RunnerAppUITests/AppFlowUITests/testSystemKeychainLastWalletRemovalStartsAtWelcome'
PACKAGE = 'com.keplr.vizor.vault.e2e'
PROFILE = 'ios-keychain-device-passcode'  # Frozen profile ID; no OS-auth claim.
EMPTY = {'version': 1, 'state': 'empty', 'recoveryEligible': False}


def validate_journey(rows, run_id):
    if len(rows) != 3 or len({r.get('pid') for r in rows}) != 3:
        raise ValueError('Three distinct actual app processes required')
    phases = {}
    for row in rows:
        if row.get('schema') != 'vault.ios-system-keychain.inventory.v2' or row.get('runId') != run_id or \
                row.get('retainedRootProtectionProfile') != PROFILE:
            raise ValueError('Unexpected source/run/root profile evidence')
        flags = (row.get('resumingAfterLastRemoval'), row.get('resumingStoredWallet'))
        if type(row.get('pid')) is not int or row['pid'] <= 0 or any(type(f) is not bool for f in flags):
            raise ValueError('Invalid process/phase witness types')
        if flags not in ((False, False), (True, False), (False, True)) or flags in phases:
            raise ValueError('Missing or duplicated journey phase')
        phases[flags] = row
        history = row.get('history')
        if not isinstance(history, list) or not history:
            raise ValueError('Missing actual observation history')
        if not any(h.get('inventory', {}).get('profile') == PROFILE for h in history):
            raise ValueError('Committed wallet did not use retained root protection')
        key = row['keychain']
        if key.get('systemSecurityFramework') is not True or key.get('queryOrAttributesRewritten') is not False or \
                key.get('rootBytesRetainedByHarness') is not False:
            raise ValueError('System Keychain replaced or weakened')
        attrs = key.get('latestAttributes', {})
        if not all(attrs.get(n) is True for n in ('serviceMatches', 'accountMatches', 'accessibleMatches')):
            raise ValueError('Root identity/WhenUnlockedThisDeviceOnly contract changed')
        if key.get('deletions') != 0:
            raise ValueError('Retained root was deleted')
        if flags != (False, False) and (key.get('additions') != 0 or key.get('fixturePreparation') is not None):
            raise ValueError('Resumed store was reset or root replaced')
    if set(phases) != {(False, False), (True, False), (False, True)}:
        raise ValueError('Missing journey phase')
    if phases[(False, False)]['keychain'].get('additions') != 1:
        raise ValueError('Initial actual root creation not observed')
    resumed = phases[(True, False)]['history']
    first_locked = next(i for i, h in enumerate(resumed) if h['inventory'].get('state') == 'locked')
    if not any(h['inventory'] == EMPTY for h in resumed[:first_locked]):
        raise ValueError('Cold canonical Welcome did not precede ordinary restore')
    final = phases[(False, True)]
    if final['history'][0]['inventory'].get('state') != 'locked' or final['keychain'].get('protectedReads', 0) < 1:
        raise ValueError('New process did not reopen the restored wallet through real root retrieval')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--resource-manifest', type=Path, required=True)
    parser.add_argument('--resource-owner', required=True)
    parser.add_argument('--derived-data', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    simulator, resources_sha = IOS['parse_destination'](args.destination, args.resource_manifest, args.resource_owner)
    source = IOS['source_identity']()
    if source['dirty']:
        raise RuntimeError('Kept lane requires committed clean source')
    args.output.mkdir(parents=True, exist_ok=False)
    def execute(name, command):
        with (args.output / (name + '.log')).open('xb') as log:
            result = subprocess.run([str(a) for a in command], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError(name + ' failed; first result preserved')
    execute('compile', IOS['build_command'](args.destination, args.derived_data))
    built = IOS['resolve_build'](args.derived_data)
    IOS['verify_adhoc_signatures'](built, args.output / 'signatures')
    manifest = next((args.derived_data / 'Build/Products').glob('*.xctestrun'))
    run_id = secrets.token_hex(32)
    selected = args.output / 'selected.xctestrun'
    IOS['inject_manifest'](manifest, selected, SELECTOR, run_id, secrets.token_hex(32))
    value = plistlib.loads(selected.read_bytes())
    for name in ('EnvironmentVariables', 'TestingEnvironmentVariables'):
        value['RunnerAppUITests'][name]['VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID'] = run_id
    selected.write_bytes(plistlib.dumps(value))
    # Only isolated test apps are reset before the FIRST process. The UI test
    # launches its next two processes without uninstall/clear or Keychain edits.
    for package in (PACKAGE, PACKAGE + '.uitests.xctrunner'):
        subprocess.run(['xcrun', 'simctl', 'uninstall', simulator, package], capture_output=True)
    result = args.output / 'result.xcresult'
    execute('test', ['xcodebuild', 'test-without-building', '-xctestrun', selected,
                    '-destination', args.destination, '-parallel-testing-enabled', 'NO',
                    '-collect-test-diagnostics', 'never', '-only-testing:' + SELECTOR,
                    '-resultBundlePath', result])
    summary = IOS['strict_json_from_command'](['xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', result, '--compact'])
    tests = IOS['strict_json_from_command'](['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', result, '--compact'])
    counts = IOS['xcresult_counts'](summary, tests, simulator, SELECTOR.split('/')[-1])
    container = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', simulator, PACKAGE, 'data'], text=True).strip())
    rows = []
    for file in sorted((container / 'Documents').glob('vault-system-keychain-inventory-*.json')):
        row = json.loads(file.read_text())
        rows.append(row)
        (args.output / file.name).write_text(json.dumps(row, indent=2) + '\n')
    validate_journey(rows, run_id)
    IOS['collect_attachments'](result, SELECTOR.split('/')[-1], args.output)
    if IOS['source_identity']() != source:
        raise RuntimeError('Source changed during real-Keychain journey')
    IOS['verify_resource_manifest_unchanged'](args.resource_manifest, resources_sha)
    receipt = {'schema': 'vault.ios.actual-keychain.last-removal.v2', 'status': 'PASS',
               'source': source, 'counts': counts, 'resourcesSha256': resources_sha,
               'processes': rows, 'retainedRootProtectionProfile': PROFILE,
               'ordinaryRestoreCompleted': True, 'restoredWalletColdPINOpenedHome': True,
               'physicalDataProtectionEstablished': False, 'physicalDevicesUsed': False}
    (args.output / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print('PASS: real Keychain last removal, cold ordinary restore, PIN, lock/open and cold opened Home')


if __name__ == '__main__':
    main()
