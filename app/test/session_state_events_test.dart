import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/native/session_state.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';

Map<String, Object> snapshot({String revision = '1', String kind = 'base'}) => {
  'version': 1,
  'revision': revision,
  'selection': kind == 'unavailable' ? 'locked' : 'open',
  'hidden': kind == 'passphrase' ? 'open' : 'none',
  'context': {'kind': kind, 'generation': kind == 'unavailable' ? '0' : '1'},
  'fault': 'none',
  'lockFailed': false,
  'addition': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final client = PlatformPrivacyEventClient.instance;

  test(
    'session snapshot accepts exact nonsecret kinds and bounded counters',
    () {
      for (final kind in ['unavailable', 'base', 'passphrase']) {
        expect(
          SessionState.parse(snapshot(kind: kind))?.context.kind.name,
          kind,
        );
      }
      expect(
        SessionState.parse(snapshot(revision: '9223372036854775807')),
        isNotNull,
      );
      for (final value in <Object?>[
        null,
        {},
        {...snapshot(), 'version': true},
        {...snapshot(), 'revision': 1},
        snapshot(revision: '0'),
        snapshot(revision: '-1'),
        snapshot(revision: '01'),
        snapshot(revision: '9223372036854775808'),
        {...snapshot(), 'selection': 'unlocking'},
        {...snapshot(), 'hidden': 'other'},
        {...snapshot(), 'fault': 'unknown'},
        {...snapshot(), 'lockFailed': 1},
        {...snapshot(), 'addition': null},
        {...snapshot(), 'wallet': 'forbidden'},
        {
          ...snapshot(),
          'context': {'kind': 'base', 'generation': '0'},
        },
        {
          ...snapshot(),
          'context': {'kind': 'base', 'generation': '18446744073709551616'},
        },
        {
          ...snapshot(),
          'context': {'kind': 'passphrase', 'generation': '1'},
        },
        {...snapshot(), 'fault': 'storage'},
      ]) {
        expect(SessionState.parse(value), isNull, reason: '$value');
      }
    },
  );

  test(
    'sessionState and privacyCover arrive on one handler in native order',
    () async {
      final secret = PlatformCredentialOperationClient();
      addTearDown(secret.dispose);
      final order = <String>[];
      final session = PlatformSessionStateEvents.instance.sessionStates.listen(
        (state) => order.add('session:${state.revision}'),
      );
      final cover = secret.privacyCovers.listen((_) => order.add('cover'));
      addTearDown(session.cancel);
      addTearDown(cover.cancel);
      const codec = StandardMethodCodec();
      Future<void> send(String method, Object? fields) =>
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .handlePlatformMessage(
                credentialChannelName,
                codec.encodeMethodCall(MethodCall(method, fields)),
                (_) {},
              );
      await send('sessionState', snapshot(revision: '7'));
      await send('privacyCover', {
        'version': 1,
        'coverEpoch': 1,
        'selectionEpoch': 1,
        'state': 'open',
      });
      await send('sessionState', {...snapshot(), 'unexpected': true});
      expect(order, ['session:7', 'cover']);
    },
  );

  test('a snapshot arriving after a wallet call left rejects the captured old reply', () async {
    final secret = PlatformCredentialOperationClient();
    addTearDown(secret.dispose);
    SessionState? adopted;
    final subscription = PlatformSessionStateEvents.instance.sessionStates
        .listen((state) => adopted = state);
    addTearDown(subscription.cancel);
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> send(Map<String, Object> value) =>
        messenger.handlePlatformMessage(
          credentialChannelName,
          codec.encodeMethodCall(MethodCall('sessionState', value)),
          (_) {},
        );
    await send(snapshot(kind: 'passphrase'));
    final original = adopted!.context;
    final pending = Completer<Map<String, Object>>();
    final sent = Completer<void>();
    const native = MethodChannel('com.keplr.vizor.vault/native');
    messenger.setMockMethodCallHandler(native, (call) {
      if (call.method == 'verifyVaultAddress') {
        sent.complete();
        return pending.future;
      }
      return Future<Object?>.value(null);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    final reading = PlatformAddressCheckClient(
      selectedContext: () => adopted?.context,
    ).verify('ab' * 32, 'cd' * 32);
    await sent.future;
    await send(snapshot(revision: '2', kind: 'base'));
    final rejected = expectLater(
      reading,
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'vault_context_changed',
        ),
      ),
    );
    pending.complete({'context': original.fields});
    await rejected;
  });

  test(
    'native screenshot-shield event accepts only the exact version map',
    () async {
      var blocked = 0;
      final subscription = client.screenshotsBlocked.listen((_) => blocked++);
      addTearDown(subscription.cancel);
      const codec = StandardMethodCodec();
      Future<void> send(Object? arguments) => TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger
          .handlePlatformMessage(
            'com.keplr.vizor.vault/native',
            codec.encodeMethodCall(MethodCall('screenshotBlocked', arguments)),
            (_) {},
          );
      await send({'version': 1});
      expect(blocked, 1);
      for (final value in <Object?>[
        null,
        {},
        {'version': 2},
        {'version': true},
        {'version': 1, 'screen': 'home'},
      ]) {
        await send(value);
      }
      expect(blocked, 1);
    },
  );
}
