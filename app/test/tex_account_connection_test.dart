import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/account_service.dart';
import 'package:haze/data/native_service.dart';
import 'package:haze/data/recovery_service.dart';
import 'package:haze/data/vault_service.dart';
import 'package:haze/ui/app_controller.dart';
import 'package:haze/ui/haze_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';

// Presentation-schema fixture only. These reused matrices encode the ordinary
// account; canonical TEX QR pixels require the native/app acceptance lane.
Map<String, dynamic> texDisplayFixture() => fixture()
  ..remove('seedFingerprint')
  ..addAll({
    'kind': 'texAccountExtension',
    'capabilities': 1,
    'texContextCommitment': List.filled(64, 'a').join(),
  });

AccountDisplay texDisplay() => AccountDisplay.fromNative(
  texDisplayFixture(),
  profile: AccountRevealProfile.linkedTex,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('TEX presentation requires its exact schema and selected profile', () {
    final display = texDisplay();
    expect(display.profile, AccountRevealProfile.linkedTex);
    expect(display.seedFingerprint, isNull);
    expect(display.texContextCommitment, List.filled(64, 'a').join());
    display.close();
    expect(display.isClosed, isTrue);
    expect(display.frames.first.isDark(0, 0), isFalse);
    expect(
      () => AccountDisplay.fromNative(texDisplayFixture()),
      throwsA(isA<NativeFailure>()),
    );
    expect(
      () => AccountDisplay.fromNative(
        fixture(),
        profile: AccountRevealProfile.linkedTex,
      ),
      throwsA(isA<NativeFailure>()),
    );
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (v) => v['capabilities'] = 0,
      (v) => v['capabilities'] = 1.0,
      (v) => v['capabilities'] = 3,
      (v) => v['seedFingerprint'] = List.filled(64, 'b').join(),
      (v) => v['texContextCommitment'] = List.filled(64, 'A').join(),
      (v) => v['texContextCommitment'] = '${v['texContextCommitment']}\n',
      (v) => v['network'] = 'mainnet',
      (v) => v['accountIndex'] = 1,
    ]) {
      final source = texDisplayFixture();
      mutate(source);
      expect(
        () => AccountDisplay.fromNative(
          source,
          profile: AccountRevealProfile.linkedTex,
        ),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test(
    'TEX reveal uses a distinct version-id channel and rejects a crossed reply',
    () async {
      final id = List.filled(64, 'c').join();
      var crossed = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'revealTexAccount');
        expect(call.arguments, {'version': 1, 'id': id});
        return {
          'version': 1,
          'id': id,
          'display': Uint8List.fromList(
            utf8.encode(jsonEncode(crossed ? fixture() : texDisplayFixture())),
          ),
        };
      });
      final service = PlatformAccountService();
      (await service.reveal(
        id,
        profile: AccountRevealProfile.linkedTex,
      )).close();
      crossed = true;
      await expectLater(
        service.reveal(id, profile: AccountRevealProfile.linkedTex),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  for (final crossed in [false, true]) {
    test(
      'profile selection resets consent, freezes on read and conceals before cleanup: crossed=$crossed',
      () async {
        final account = RecordingAccountService();
        final signer = HazeController(CustodyObservationNative());
        final pending = Completer<AccountDisplay>();
        final hidden = Completer<void>();
        final app = AppController(
          signer,
          accountService: account,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          waitForHiddenFrame: () => hidden.future,
        );
        addTearDown(() async {
          if (!hidden.isCompleted) hidden.complete();
          app.dispose();
          signer.dispose();
          await account.privacy.close();
        });
        await app.refreshInventory();
        app.openAccountReveal();
        app.acknowledgeAccount(true);
        app.selectAccountRevealProfile(AccountRevealProfile.linkedTex);
        expect(app.accountAcknowledged, isFalse);
        await app.revealAccount();
        expect(account.reveals, isEmpty);
        app.acknowledgeAccount(true);
        account.onReveal = () => pending.future;
        final reading = app.revealAccount();
        await Future<void>.delayed(Duration.zero);
        app.selectAccountRevealProfile(AccountRevealProfile.viewing);
        expect(app.accountRevealProfile, AccountRevealProfile.linkedTex);
        expect(account.revealProfiles, [AccountRevealProfile.linkedTex]);
        final display = crossed
            ? AccountDisplay.fromNative(fixture())
            : texDisplay();
        pending.complete(display);
        if (crossed) hidden.complete();
        await reading;
        if (crossed) {
          expect(app.accountDisplay, isNull);
          expect(display.isClosed, isTrue);
          expect(account.cancellations, account.reveals);
        } else {
          expect(app.accountDisplay, same(display));
          final closing = app.closeAccountReveal();
          expect(display.isClosed, isTrue);
          expect(app.accountDisplay, isNull);
          expect(account.cancellations, isEmpty);
          hidden.complete();
          await closing;
          expect(account.cancellations, account.reveals);
          app.openAccountReveal();
          expect(app.accountRevealProfile, AccountRevealProfile.viewing);
        }
      },
    );
  }
}
