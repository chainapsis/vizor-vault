#!/usr/bin/env python3
"""Environment regressions: blocked targets, lock state, real frames and fresh containers."""
import argparse
import copy
import json
from pathlib import Path
import plistlib
import re
import runpy
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
PREFLIGHT = runpy.run_path(str(ROOT / 'scripts/capture-preflight.py'))
GLOBALS = PREFLIGHT['preflight'].__globals__
Error = PREFLIGHT['PreflightError']
IOS = '01234567-89AB-CDEF-0123-456789ABCDEF'


class CapturePreflightTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.resources = self.root / 'resources.json'
        self.resources.write_text(json.dumps({'owner': 'capture-test',
            'ios_simulator': {'id': IOS, 'name': 'Owned fresh Simulator'},
            'android_emulator': {'port': 5586, 'name': 'owned-capture-avd'}}))
        self.events = []
        self.user_state = 'User #0: state=RUNNING_UNLOCKED'
        self.policy = 'mIsShowing=false\nmInputRestricted=false'
        self.power = 'mWakefulness=Awake\nDisplay Power: com.android.server.power.PowerManagerService$1@c40754a'
        self.display = 'Display Power Controllers: size=1\nDisplay Power Controller:\n  mDisplayId=0\n  mScreenState=ON'
        self.night = 'no'

    def android_command(self, arguments, **kwargs):
        values = [str(value) for value in arguments]
        self.events.append(values)
        self.assertEqual(values[:3], ['adb', '-s', 'emulator-5586'])
        tail = values[3:]
        if tail == ['emu', 'avd', 'name']: return 'owned-capture-avd\nOK'
        if tail == ['shell', 'getprop', 'ro.kernel.qemu']: return '1'
        if tail == ['shell', 'getprop', 'sys.boot_completed']: return '1'
        if tail == ['shell', 'am', 'get-current-user']: return '0'
        if tail == ['shell', 'dumpsys', 'activity', 'users']: return self.user_state
        if tail == ['shell', 'dumpsys', 'window', 'policy']: return self.policy
        if tail == ['shell', 'dumpsys', 'power']: return self.power
        if tail == ['shell', 'dumpsys', 'display']: return self.display
        if tail[:4] == ['shell', 'cmd', 'uimode', 'night']:
            if len(tail) == 5:
                self.night = tail[4]
                return ''
            return 'Night mode: ' + self.night
        self.fail(f'unexpected device command: {tail}')

    def android(self, appearance='light'):
        return PREFLIGHT['preflight']('android', device='emulator-5586',
            appearance=appearance, resources=self.resources, owner='capture-test',
            output=self.root / appearance)

    def test_protected_and_physical_devices_are_rejected_before_any_tool(self):
        with mock.patch.dict(GLOBALS, {'command': mock.Mock()}) as _:
            tool = GLOBALS['command']
            for kind, device in [('android', 'emulator-5694'), ('android', 'R5CT50JG7VX'),
                                 ('android', 'booted'), ('android', 'Rowan iPhone'),
                                 ('ios', '26E79999-0000-0000-0000-000000000000'),
                                 ('ios', '3f1414eb-0a27-48f5-918b-2b8523f1743f'),
                                 ('ios', 'booted'), ('ios', 'all')]:
                with self.subTest(device=device), self.assertRaises(Error):
                    PREFLIGHT['owned_device'](kind, device, self.resources, 'capture-test')
            tool.assert_not_called()

    def test_wrong_owner_or_device_is_rejected_without_commands(self):
        with mock.patch.dict(GLOBALS, {'command': mock.Mock()}):
            for owner, serial in [('other', 'emulator-5586'), ('capture-test', 'emulator-5588')]:
                with self.subTest(owner=owner, serial=serial), self.assertRaises(Error):
                    PREFLIGHT['owned_device']('android', serial, self.resources, owner)
            GLOBALS['command'].assert_not_called()

    def test_android_light_and_dark_are_set_and_read_back(self):
        with mock.patch.dict(GLOBALS, {'command': self.android_command}):
            for appearance in ('light', 'dark'):
                self.assertEqual(self.android(appearance)['status'], 'PASS')
                self.assertEqual(self.night, 'yes' if appearance == 'dark' else 'no')
        self.assertFalse(any('input' in event for event in self.events))

    def test_android_locked_user_keyguard_and_screen_off_stop_before_capture(self):
        for attribute, value, reason in [
            ('user_state', 'User #0: state=RUNNING_LOCKED', 'OS is locked'),
            ('user_state', 'User #10: state=RUNNING_UNLOCKED', 'OS is locked'),
            ('policy', 'mIsShowing=true', 'OS is locked'),
            ('policy', 'mIsShowing=false\nmInputRestricted=true', 'OS is locked'),
            ('power', 'mWakefulness=Asleep', 'screen is not'),
            ('display', 'Display Power Controller:\n mDisplayId=0\n mScreenState=OFF', 'screen is not'),
            ('display', 'Display Power Controller:\n mDisplayId=1\n mScreenState=ON', 'screen is not')]:
            with self.subTest(attribute=attribute, value=value):
                original = getattr(self, attribute)
                setattr(self, attribute, value)
                with tempfile.TemporaryDirectory() as output, mock.patch.dict(
                    GLOBALS, {'command': self.android_command}):
                    target = Path(output) / 'first-failure'
                    with self.assertRaisesRegex(Error, reason):
                        PREFLIGHT['preflight']('android', device='emulator-5586', appearance='dark',
                            resources=self.resources, owner='capture-test', output=target)
                    receipt = json.loads((target / 'receipt.json').read_text())
                    self.assertEqual(receipt['status'], 'FAIL')
                    self.assertIn(reason, receipt['reason'])
                    self.assertFalse(receipt['inputValuesCaptured'])
                setattr(self, attribute, original)

    def test_android_wrong_appearance_readback_fails(self):
        def command(arguments, **kwargs):
            result = self.android_command(arguments, **kwargs)
            return 'Night mode: no' if list(arguments)[-4:] == ['shell', 'cmd', 'uimode', 'night'] else result
        with mock.patch.dict(GLOBALS, {'command': command}), self.assertRaisesRegex(Error, 'appearance readback'):
            self.android('dark')

    def test_no_keyboard_notification_or_safe_area_only_frame_is_not_a_keyboard(self):
        valid = {'nonce': 'one', 'inputValuesCaptured': False, 'firstResponder': True,
                 'keyboardDidShowCount': 1, 'keyboardFrameInWindow': [0, 495, 375, 317],
                 'safeAreaBottom': 34, 'localKeyboard': True}
        self.assertEqual(PREFLIGHT['validate_keyboard'](valid, 'one'), valid)
        for update in [{'keyboardDidShowCount': 0}, {'keyboardFrameInWindow': [0, 778, 375, 34]},
                       {'keyboardFrameInWindow': [0, 724, 375, 88]},
                       {'firstResponder': False}, {'nonce': 'stale'}, {'inputValuesCaptured': True},
                       {'localKeyboard': False}, {'keyboardFrameInWindow': [0, 0, 0, 317]},
                       {'safeAreaBottom': None}, {'keyboardFrameInWindow': [0, 0, 375, float('nan')]}]:
            with self.subTest(update=update), self.assertRaises(Error):
                PREFLIGHT['validate_keyboard'](dict(copy.deepcopy(valid), **update), 'one')

    def test_container_is_rediscovered_after_each_installation(self):
        first, second = self.root / 'first-install', self.root / 'second-install'
        first.mkdir(); second.mkdir()
        query = mock.Mock(side_effect=[str(first), str(second)])
        with mock.patch.dict(GLOBALS, {'command': query}):
            self.assertEqual(PREFLIGHT['ios_app_container'](IOS), first)
            self.assertEqual(PREFLIGHT['ios_app_container'](IOS), second)
        self.assertEqual(query.call_count, 2)
        self.assertTrue(all(call.args[0][2] == 'get_app_container' for call in query.call_args_list))

    def test_probe_compiler_and_plist_match_the_product_deployment_floor(self):
        project = (ROOT / 'app/ios/Runner.xcodeproj/project.pbxproj').read_text()
        versions = set(re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);', project))
        self.assertEqual(len(versions), 1, 'Review capture compatibility when product targets differ')
        minimum = versions.pop()
        output = self.root / 'probe-build'
        output.mkdir()
        data = self.root / 'probe-data'
        (data / 'Documents').mkdir(parents=True)
        nonce = 'deploymenttest'
        packet = {'nonce': nonce, 'inputValuesCaptured': False, 'firstResponder': True,
                  'keyboardDidShowCount': 1, 'keyboardFrameInWindow': [0, 495, 375, 317],
                  'safeAreaBottom': 34, 'localKeyboard': True}
        commands = []
        def command(arguments, **kwargs):
            args = [str(a) for a in arguments]
            commands.append(args)
            if args[1] == "swiftc":
                Path(args[-1]).write_bytes(b"probe")
            if args[1] == '--sdk': return '/public-simulator-sdk'
            if args[1:3] == ['simctl', 'get_app_container']: return str(data)
            if args[1:3] == ['simctl', 'launch']:
                (data / 'Documents/capture-preflight.json').write_text(json.dumps(packet))
            return ''
        (self.root / "scripts").mkdir()
        (self.root / "scripts/capture-keyboard-probe.swift").write_text("probe")
        with mock.patch.dict(GLOBALS, {'command': command, 'SCRIPT': self.root / 'scripts'}), \
                mock.patch.object(GLOBALS['secrets'], 'token_hex', return_value=nonce), \
                mock.patch.object(GLOBALS['platform'], 'machine', return_value='arm64'):
            PREFLIGHT['keyboard_probe'](IOS, output)
        compiler = next(args for args in commands if args[1] == 'swiftc')
        self.assertEqual(compiler[compiler.index('-target') + 1],
                         f'arm64-apple-ios{minimum}-simulator')
        info = plistlib.loads((output / 'KeyboardProbe.app/Info.plist').read_bytes())
        self.assertEqual(info['MinimumOSVersion'], minimum)

    def test_ios_installs_then_resolves_both_containers_and_checks_keyboard(self):
        app = self.root / 'Public.app'
        app.mkdir()
        (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': PREFLIGHT['PACKAGE']}))
        events = []
        def command(args, **kwargs):
            args = [str(a) for a in args]; events.append(args)
            if args[2:5] == ['list', 'devices', 'available']:
                return json.dumps({'devices': {'runtime': [{'udid': IOS, 'name': 'Owned fresh Simulator', 'state': 'Booted'}]}})
            if args[2] == 'ui': return 'dark' if len(args) == 5 else ''
            if args[2] == 'install': return ''
            self.fail(str(args))
        def container(*args, **kwargs):
            self.assertTrue(any(event[2] == 'install' for event in events))
            return self.root
        probe = mock.Mock(return_value={'observed': True})
        with mock.patch.dict(GLOBALS, {'command': command, 'ios_app_container': container, 'keyboard_probe': probe}):
            result = PREFLIGHT['preflight']('ios', device=IOS, appearance='dark',
                resources=self.resources, owner='capture-test', output=self.root / 'ios', app=app)
        self.assertEqual(result['status'], 'PASS')
        self.assertEqual(set(result['checks']['containersAfterInstall']), {'app', 'data'})
        probe.assert_called_once()

    def test_android_driver_environment_failure_prevents_build_install_and_instrumentation(self):
        adapter = runpy.run_path(str(ROOT / 'scripts/signing-ui-android.py'))
        namespace = adapter['run_case'].__globals__
        args = argparse.Namespace(case_id='android-ordinary-completion', output=self.root / 'adapter',
            resource_manifest=self.resources, resource_owner='capture-test', serial='emulator-5586',
            avd='owned-capture-avd', build_only=False, prebuilt=None)
        build, install, invoke = mock.Mock(), mock.Mock(), mock.Mock()
        wait = mock.Mock()
        with mock.patch.dict(namespace, {
            'load_resources': lambda *_: ({'owner': 'capture-test'}, 'hash'),
            'source_identity': lambda: {'dirty': False}, 'find_android_tools': lambda: ('adb', 'aapt'),
            'validate_owned_emulator': lambda *_: (['adb'], {}),
            'wait_for_package_manager': wait,
            'prepare_build': build, 'install_build': install, 'run_instrumentation': invoke,
        }), mock.patch.dict(adapter['CAPTURE_PREFLIGHT'], {
            'preflight': mock.Mock(side_effect=Error('screen is not on')),
        }):
            with self.assertRaisesRegex(Error, 'screen is not on'):
                adapter['run_case'](args)
        wait.assert_called_once_with(['adb'])
        build.assert_not_called(); install.assert_not_called(); invoke.assert_not_called()

    def test_fixed_adapters_refuse_protected_targets_before_inventory(self):
        ios = runpy.run_path(str(ROOT / 'scripts/signing-ui-ios.py'))
        with mock.patch.dict(ios['parse_destination'].__globals__, {'checked': mock.Mock()}):
            with self.assertRaises(ios['CAPTURE_PREFLIGHT']['PreflightError']):
                ios['parse_destination']('platform=iOS Simulator,id=3F1414EB-0A27-48F5-918B-2B8523F1743F', self.resources, 'capture-test')
            ios['parse_destination'].__globals__['checked'].assert_not_called()
        android = runpy.run_path(str(ROOT / 'scripts/signing-ui-android.py'))
        with self.assertRaises(android['CAPTURE_PREFLIGHT']['PreflightError']):
            android['load_resources'](self.resources, 'capture-test', 'emulator-5694', 'owned-capture-avd')

    def test_android_screen_timeout_during_build_stops_before_native_capture(self):
        adapter = runpy.run_path(str(ROOT / 'scripts/signing-ui-android.py'))
        args = argparse.Namespace(case_id='android-ordinary-completion', output=self.root / 'adapter',
            resource_manifest=self.resources, resource_owner='capture-test', serial='emulator-5586',
            avd='owned-capture-avd', build_only=False, prebuilt=None)
        build = mock.Mock(return_value=({}, Path('app.apk'), Path('test.apk')))
        install = mock.Mock(return_value=({}, {}))
        invoke = mock.Mock()
        wait = mock.Mock()
        preflight = mock.Mock(side_effect=[{'status': 'PASS'}, Error('screen is not on')])
        with mock.patch.dict(adapter['run_case'].__globals__, {
            'load_resources': lambda *_: ({'owner': 'capture-test'}, 'hash'),
            'source_identity': lambda: {'dirty': False}, 'find_android_tools': lambda: ('adb', 'aapt'),
            'validate_owned_emulator': lambda *_: (['adb'], {}),
            'wait_for_package_manager': wait,
            'prepare_build': build, 'install_build': install, 'run_instrumentation': invoke,
        }), mock.patch.dict(adapter['CAPTURE_PREFLIGHT'], {'preflight': preflight}):
            with self.assertRaisesRegex(Error, 'screen is not on'):
                adapter['run_case'](args)
        wait.assert_called_once_with(['adb'])
        self.assertEqual(preflight.call_count, 2)
        build.assert_called_once(); install.assert_called_once(); invoke.assert_not_called()

    def test_ios_driver_preflight_failure_stops_before_the_ui_capture_process(self):
        adapter = runpy.run_path(str(ROOT / 'scripts/signing-ui-ios.py'))
        build = {'verifierSha256': 'd', 'appSha256': 'a',
                 'testArtifactSha256': 'b', 'xctestrunSha256': 'c'}
        built = dict(build, app=self.root / 'Public.app', runner=self.root / 'Runner.app',
                     manifest=self.root / 'base.xctestrun')
        args = argparse.Namespace(case_id='ios-ordinary-completion',
            destination='platform=iOS Simulator,id=' + IOS,
            resource_manifest=self.resources, resource_owner='capture-test',
            derived_data=self.root / 'derived', output=self.root / 'ios-adapter',
            prebuilt=None, build_only=False)
        execute, reset = mock.Mock(), mock.Mock()
        with mock.patch.dict(adapter['run_case'].__globals__, {
            'validate_manifest_contract': lambda *_: None,
            'parse_destination': lambda *_: (IOS, 'resources-hash'),
            'source_identity': lambda: {'dirty': False},
            'prepare_build': lambda *_: build, 'resolve_build': lambda *_: built,
            'digest': lambda *_: 'd', 'packaged_fixture_contract': lambda *_: {},
            'packaged_voting_reviews': lambda *_: 'reviews',
            'inject_manifest': lambda *_: 'effective-hash',
            'test_command': lambda *_: ['xcodebuild'], 'reset_fixture_installation': reset,
            'verify_resource_manifest_unchanged': lambda *_: None, 'execute': execute,
        }), mock.patch.dict(adapter['CAPTURE_PREFLIGHT'], {
            'preflight': mock.Mock(side_effect=Error('software keyboard missing')),
        }):
            with self.assertRaisesRegex(Error, 'software keyboard missing'):
                adapter['run_case'](args)
        reset.assert_not_called()
        execute.assert_not_called()


if __name__ == '__main__':
    unittest.main()
