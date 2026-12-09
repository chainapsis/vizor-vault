import 'support/wallet_context_fixture.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = 'ab' * 32;

  test('privacy revocation requires exact version, kind, id and keys', () {
    for (final kind in ['account', 'addressScan', 'unifiedScan']) {
      final valid = <String, Object?>{'version': 1, 'kind': kind, 'id': id};
      expect(PrivacyRevocation.parse(valid)?.id, id);
      for (final version in [null, true, '1', 1.0, 0, 2]) {
        expect(PrivacyRevocation.parse({...valid, 'version': version}), isNull);
      }
      for (final badId in [
        null,
        1,
        id.toUpperCase(),
        '$id\n',
        ' $id',
        '${id}0',
        id.substring(1),
      ]) {
        expect(PrivacyRevocation.parse({...valid, 'id': badId}), isNull);
      }
      expect(PrivacyRevocation.parse({...valid, 'extra': true}), isNull);
      expect(PrivacyRevocation.parse({...valid}..remove('version')), isNull);
      expect(
        PrivacyRevocation.parse({...valid, 'kind': kind.toUpperCase()}),
        isNull,
      );
    }
    for (final kind in [null, 1, 'unknown', 'reviewScan']) {
      expect(
        PrivacyRevocation.parse({'version': 1, 'kind': kind, 'id': id}),
        isNull,
      );
    }
    expect(PrivacyRevocation.parse(null), isNull);
    expect(PrivacyRevocation.parse([]), isNull);
  });

  test('one native handler ignores malformed and retired revocations across services', () async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> event(Object? value, {String method = 'privacyRevoked'}) =>
        messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method, value)),
          (_) {},
        );
    final accounts = <String>[], addresses = <String>[], unified = <String>[];
    final subscriptions = <StreamSubscription<String>>[
      PlatformAccountClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(accounts.add),
      PlatformAddressCheckClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(addresses.add),
      PlatformUnifiedScanClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(unified.add),
    ];
    addTearDown(() async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });
    PlatformAccountClient(selectedContext: fixtureWalletContext);
    PlatformAddressCheckClient(selectedContext: fixtureWalletContext);
    PlatformUnifiedScanClient(selectedContext: fixtureWalletContext);
    for (final kind in ['account', 'addressScan', 'unifiedScan']) {
      await event({'version': 1, 'kind': kind, 'id': id});
    }
    for (final invalid in [
      null,
      {'version': true, 'kind': 'account', 'id': id},
      {'version': 1.0, 'kind': 'addressScan', 'id': id},
      {'version': '1', 'kind': 'unifiedScan', 'id': id},
      {'version': 2, 'kind': 'account', 'id': id},
      {'version': 1, 'kind': 'unknown', 'id': id},
      {'version': 1, 'kind': 'reviewScan', 'id': id},
      {'version': 1, 'kind': 'addressScan', 'id': '$id\n'},
      {'version': 1, 'kind': 'unifiedScan', 'id': id.toUpperCase()},
      {'version': 1, 'kind': 'account', 'id': id, 'extra': true},
    ]) {
      await event(invalid);
    }
    await event({'version': 1, 'kind': 'account', 'id': id}, method: 'unknown');
    expect(accounts, [id]);
    expect(addresses, [id]);
    expect(unified, [id]);
  });
}
