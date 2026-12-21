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
CREATED_QUIZ_SELECTOR = 'RunnerAppUITests/AppFlowUITests/testSystemKeychainCreatedQuizAndColdPINOpen'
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


def validate_created_quiz(rows, run_id):
    if len(rows) != 2 or len({row.get('pid') for row in rows}) != 2:
        raise ValueError('Two distinct actual app processes required')
    for row in rows:
        if row.get('schema') != 'vault.ios-system-keychain.inventory.v2' or row.get('runId') != run_id or \
                row.get('retainedRootProtectionProfile') != PROFILE or \
                row.get('resumingAfterLastRemoval') is not False or type(row.get('pid')) is not int:
            raise ValueError('Unexpected created-quiz witness')
        key = row['keychain']
        attrs = key['latestAttributes']
        if key.get('systemSecurityFramework') is not True or key.get('queryOrAttributesRewritten') is not False or \
                key.get('rootBytesRetainedByHarness') is not False or key.get('deletions') != 0 or \
                not all(attrs.get(name) is True for name in ('serviceMatches', 'accountMatches', 'accessibleMatches')):
            raise ValueError('System Keychain root contract changed')
        if row['inventory'].get('state') != 'locked' or row['inventory'].get('profile') != PROFILE:
            raise ValueError('No committed wallet with the selected profile')
    initial = next((row for row in rows if row.get('resumingStoredWallet') is False), None)
    resumed = next((row for row in rows if row.get('resumingStoredWallet') is True), None)
    if initial is None or resumed is None or initial.get('completedCreatedQuizWordCount') != 24 or \
            initial['keychain'].get('additions') != 1 or initial['history'][0]['inventory'] != EMPTY:
        raise ValueError('Actual unoccupied root did not establish all 24 created words')
    key = resumed['keychain']
    if resumed['history'][0]['inventory'].get('state') != 'locked' or key.get('additions') != 0 or \
            key.get('fixturePreparation') is not None or key.get('protectedReads', 0) < 1:
        raise ValueError('The newly created wallet did not cold-open with the same root')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--resource-manifest', type=Path, required=True)
    parser.add_argument('--resource-owner', required=True)
    parser.add_argument('--derived-data', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--created-quiz', action='store_true')
    parser.add_argument("--prebuilt", type=Path)
    args = parser.parse_args()
    lock = runpy.run_path(str(ROOT / "scripts/device_lock.py"))["adapter_lock"]
    with lock("ios", args.destination.removeprefix("platform=iOS Simulator,id="), "removal-ios"):
        run(args)


def run(args):
    selector = CREATED_QUIZ_SELECTOR if args.created_quiz else SELECTOR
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
    if not args.prebuilt:
        execute('compile', IOS['build_command'](args.destination, args.derived_data))
    built = IOS['resolve_build'](args.derived_data)
    if args.prebuilt:
        receipt = IOS["strict_json"](args.prebuilt / "build-receipt.json")
        build = receipt["build"]
        if (receipt["source"] != source or build["source"] != source or build["exitCode"] != 0
                or not IOS["prebuilt_command_matches"](build["command"], args.destination, args.derived_data.absolute())
                or any(built[key] != build[key] for key in ("appSha256", "testArtifactSha256", "xctestrunSha256"))):
            raise RuntimeError("Stale last-removal products")
    IOS['verify_adhoc_signatures'](built, args.output / 'signatures')
    manifest = next((args.derived_data / 'Build/Products').glob('*.xctestrun'))
    run_id = secrets.token_hex(32)
    selected = args.output / 'selected.xctestrun'
    IOS['inject_manifest'](manifest, selected, selector, run_id, secrets.token_hex(32))
    value = plistlib.loads(selected.read_bytes())
    for name in ('EnvironmentVariables', 'TestingEnvironmentVariables'):
        value['RunnerAppUITests'][name]['VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID'] = run_id
    if args.created_quiz:
        target = value['RunnerAppUITests']
        target['SystemAttachmentLifetime'] = 'keepNever'
        for name in ('EnvironmentVariables', 'TestingEnvironmentVariables'):
            target[name]['VAULT_CREATED_QUIZ_EFFECTIVE_XCTESTRUN'] = str(selected.absolute())
    selected.write_bytes(plistlib.dumps(value))
    # Only isolated test apps are reset before the FIRST process. The UI test
    # launches its next two processes without uninstall/clear or Keychain edits.
    for package in (PACKAGE, PACKAGE + '.uitests.xctrunner'):
        subprocess.run(['xcrun', 'simctl', 'uninstall', simulator, package], capture_output=True)
    result = args.output / 'result.xcresult'
    execute('test', ['xcodebuild', 'test-without-building', '-xctestrun', selected,
                    '-destination', args.destination, '-parallel-testing-enabled', 'NO',
                    '-collect-test-diagnostics', 'never', '-only-testing:' + selector,
                    '-resultBundlePath', result])
    summary = IOS['strict_json_from_command'](['xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', result, '--compact'])
    tests = IOS['strict_json_from_command'](['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', result, '--compact'])
    counts = IOS['xcresult_counts'](summary, tests, simulator, selector.split('/')[-1])
    container = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', simulator, PACKAGE, 'data'], text=True).strip())
    rows = []
    for file in sorted((container / 'Documents').glob('vault-system-keychain-inventory-*.json')):
        row = json.loads(file.read_text())
        rows.append(row)
        (args.output / file.name).write_text(json.dumps(row, indent=2) + '\n')
    if args.created_quiz:
        validate_created_quiz(rows, run_id)
    else:
        validate_journey(rows, run_id)
        IOS['collect_attachments'](result, selector.split('/')[-1], args.output)
    if IOS['source_identity']() != source:
        raise RuntimeError('Source changed during real-Keychain journey')
    IOS['verify_resource_manifest_unchanged'](args.resource_manifest, resources_sha)
    receipt = {'schema': 'vault.ios.actual-keychain.last-removal.v2', 'status': 'PASS',
               'source': source, 'counts': counts, 'resourcesSha256': resources_sha,
               'processes': rows, 'retainedRootProtectionProfile': PROFILE,
               'ordinaryRestoreCompleted': True, 'restoredWalletColdPINOpenedHome': True,
               'physicalDataProtectionEstablished': False, 'physicalDevicesUsed': False}
    if args.created_quiz:
        receipt['schema'] = 'vault.ios.actual-keychain.created-quiz.v1'
        receipt.pop('ordinaryRestoreCompleted')
        receipt.pop('restoredWalletColdPINOpenedHome')
        receipt['createdQuizCompletedForAll24Words'] = True
        receipt['createdWalletColdPINOpenedHome'] = True
        receipt['generatedWordCaptures'] = False
    (args.output / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print('PASS: real Keychain creation quiz, PIN and cold opened Home' if args.created_quiz else
          'PASS: real Keychain last removal, cold ordinary restore, PIN, lock/open and cold opened Home')


if __name__ == '__main__':
    main()
