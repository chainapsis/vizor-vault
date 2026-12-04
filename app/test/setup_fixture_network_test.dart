import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/debug/fixture_network.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<Object?> request(Object? arguments) async {
    final response = Completer<ByteData?>();
    await messenger.handlePlatformMessage(
      'com.keplr.vizor.vault/fixture-network',
      codec.encodeMethodCall(MethodCall('beginSetup', arguments)),
      response.complete,
    );
    return codec.decodeEnvelope((await response.future)!);
  }

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.value();
    }
  }

  tearDown(unbindFixtureNetwork);

  test('Debug setup uses real preparation and leaves Lock choice and ACK to its actor', () async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    bindFixtureNetwork(rig.app);
    final pending = request({'mode': 'create', 'profile': 'android-strongbox'});
    await settle();
    expect(rig.app.setupFlow.publicFrame, isNotNull);
    expect(rig.app.selectedProfile, RecoveryProfile.androidStrongBox);
    expect(rig.recovery.calls, isEmpty);
    expect(rig.app.setupFlow.canContinue, isFalse);
    final frame = rig.app.setupFlow.publicFrame!;
    await rig.app.setupFlow.acknowledgeFrame(frame);
    await rig.app.setupFlow.continueFlow();
    expect(await pending, {'status': 'cancelled'});
    expect(rig.recovery.calls, [
      (RecoveryMode.create, RecoveryProfile.androidStrongBox),
    ]);
  });

  test('Debug setup refuses extra fields, native tokens, unknown modes and iOS profiles', () async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    bindFixtureNetwork(rig.app);
    for (final arguments in <Object?>[
      null,
      {},
      {'mode': 'create'},
      {'mode': 'create', 'profile': 'android-strongbox', 'token': 'synthetic'},
      {'mode': 'unknown', 'profile': 'android-strongbox'},
      {'mode': 'restore', 'profile': 'ios-keychain-device-passcode'},
    ]) {
      await expectLater(
        request(arguments),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'invalid_argument',
          ),
        ),
      );
    }
    expect(rig.app.setupFlow.active, isFalse);
    expect(rig.recovery.calls, isEmpty);
  });

  test('Debug caller cannot override the measured profile or invent addition admission', () async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    bindFixtureNetwork(rig.app);
    await expectLater(
      request({'mode': 'create', 'profile': 'android-tee'}),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'fixture_setup_not_ready',
        ),
      ),
    );
    expect(rig.app.selectedProfile, RecoveryProfile.androidStrongBox);
    expect(rig.app.setupFlow.active, isFalse);
    expect(rig.recovery.calls, isEmpty);
    unbindFixtureNetwork();
    final occupied = RetirementRig();
    addTearDown(occupied.dispose);
    await occupied.app.refreshInventory();
    bindFixtureNetwork(occupied.app);
    await expectLater(
      request({'mode': 'restore', 'profile': 'android-strongbox'}),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'fixture_setup_not_ready',
        ),
      ),
    );
    expect(occupied.app.hasWalletAdditionRoute, isFalse);
    expect(occupied.app.setupFlow.active, isFalse);
    expect(occupied.recovery.calls, isEmpty);
  });
}
