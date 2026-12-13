import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/credential_terminal_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const base = WalletContextIdentity(WalletContextKind.base, '1');
  const hidden = WalletContextIdentity(WalletContextKind.passphrase, '2');
  const replacement = WalletContextIdentity(WalletContextKind.passphrase, '3');
  const id = 'abababababababababababababababababababababababababababababababab';
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  final changed = throwsA(
    isA<NativeFailure>().having((e) => e.code, 'code', 'vault_context_changed'),
  );

  test(
    'receipt requires exact kind and nonzero uint64 generation for an identity',
    () {
      expect(WalletContextIdentity.parse(hidden.fields), hidden);
      expect(
        WalletContextIdentity.parse(
          const WalletContextIdentity.unavailable().fields,
        ).available,
        isFalse,
      );
      for (final fields in [
        {'kind': 'base', 'generation': '0'},
        {'kind': 'passphrase', 'generation': '02'},
        {'kind': 'base', 'generation': '18446744073709551616'},
        {'kind': 'base', 'generation': 1},
        {'kind': 'unavailable', 'generation': '1'},
        {'kind': 'base', 'generation': '1', 'extra': true},
      ]) {
        expect(
          () => WalletContextIdentity.parse(fields),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('late value cannot change kind, reuse an old hidden generation, or outlive the displayed context', () {
    WalletContextIdentity? selected = hidden;
    final call = WalletContextCall(() => selected);
    expect(call.arguments({'id': id}), {
      'id': id,
      'contextKind': 'passphrase',
      'contextGeneration': '2',
    });
    expect(call.unwrap({'context': hidden.fields, 'value': true}), {
      'value': true,
    });
    for (final receipt in [
      base,
      replacement,
      const WalletContextIdentity.unavailable(),
    ]) {
      expect(() => call.unwrap({'context': receipt.fields}), changed);
    }
    selected = replacement;
    expect(() => call.unwrap({'context': hidden.fields}), changed);
    selected = null;
    expect(
      () => WalletContextCall(() => selected),
      throwsA(
        isA<NativeFailure>().having((e) => e.code, 'code', 'vault_cancelled'),
      ),
    );
  });

  for (final receipt in [base, replacement]) {
    test(
      'every wallet data entry refuses native ${receipt.kind.name} generation ${receipt.generation} under the hidden label',
      () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect((call.arguments as Map)['contextKind'], 'passphrase');
          expect((call.arguments as Map)['contextGeneration'], '2');
          final value = {'context': receipt.fields};
          return (call.arguments as Map).containsKey('operation')
              ? terminalCredentialReply(call, value)
              : value;
        });
        final accounts = PlatformAccountClient(
          selectedContext: () => hidden,
          credentialOperations: const TerminalCredentialRunner(),
        );
        final addresses = PlatformAddressCheckClient(
          selectedContext: () => hidden,
        );
        final scans = PlatformUnifiedScanClient(selectedContext: () => hidden);
        final signing = PlatformSigningRoundClient(
          selectedContext: () => hidden,
          credentialOperations: const TerminalCredentialRunner(),
        );
        await expectLater(accounts.revealReceiveAddress(id), changed);
        await expectLater(accounts.reveal(id), changed);
        await expectLater(accounts.revealQuantumSafeAccount(id), changed);
        await expectLater(addresses.start(id), changed);
        await expectLater(addresses.verify(id, id), changed);
        await expectLater(
          scans.start(id, purpose: UnifiedScanPurpose.any),
          changed,
        );
        await expectLater(signing.start(id), changed);
        await expectLater(
          signing.finish(
            id,
            SharedRoundBinding.fromNative({'reviewId': id, 'binding': id}),
          ),
          changed,
        );
      },
    );
  }

  test('a completed native read is rejected if Flutter adopted another context while waiting', () async {
    var selected = hidden;
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (_) => pending.future);
    final client = PlatformAddressCheckClient(selectedContext: () => selected);
    final read = client.verify(id, id);
    selected = replacement;
    pending.complete({'context': hidden.fields});
    await expectLater(read, changed);
  });
}
