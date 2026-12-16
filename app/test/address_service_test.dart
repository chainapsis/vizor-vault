import 'support/wallet_context_fixture.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';

import 'support/address_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32, handle = 'cd' * 32;
  tearDown(() => mockWalletMethods(messenger, channel, null));
  Map<String, dynamic> reply({
    String verdict = 'ownedReceive',
    Map<String, dynamic> overrides = const {},
  }) => {
    'version': 2,
    'id': id,
    'verification': {
      'handle': handle,
      'accountIndex': 0,
      'verdict': verdict,
      'addressKind': 'UA',
      'activeNetwork': kSignerNetwork,
      'detectedNetwork': kSignerNetwork,
      'receiverMask': 1,
      'orchardState': verdict == 'ownedChange'
          ? 'ownedChange'
          : verdict == 'foreign'
          ? 'foreign'
          : 'ownedReceive',
      'saplingState': 'absent',
      'transparentState': 'absent',
      'unsupportedMask': 0,
      'searchLimit': 0,
      'address': addressFields()['address'],
      ...overrides,
    },
  };

  test('address channel carries only version and id for keyless start and protected verification', () async {
    final service = PlatformAddressCheckClient(
      selectedContext: fixtureWalletContext,
    );
    final methods = <String>[];
    mockWalletMethods(messenger, channel, (call) async {
      methods.add(call.method);
      expect(call.arguments, {'version': 1, 'id': id});
      return call.method == 'startVaultAddressScan'
          ? {'version': 1, 'id': id, 'handle': handle}
          : reply();
    });
    final session = await service.start(id);
    final result = await service.verify(id, session.handle);
    expect(methods, ['startVaultAddressScan', 'verifyVaultAddress']);
    expect(result.address, addressFields()['address']);
    result.close();
    expect(result.address, isEmpty);
    await expectLater(
      service.verify(id, '0' * 64),
      throwsA(isA<NativeFailure>()),
    );
    await expectLater(service.start('invalid'), throwsA(isA<NativeFailure>()));
    expect(methods, hasLength(2));
  });

  test('all six public native results preserve external internal and not-owned distinctions', () {
    for (final (name, expected) in [
      ('default_external', AddressVerdict.ownedReceive),
      ('rotated_external', AddressVerdict.ownedReceive),
      ('maximum_diversifier', AddressVerdict.ownedReceive),
      ('internal_change', AddressVerdict.ownedChange),
      ('other_account', AddressVerdict.foreign),
      ('same_seed_account_one', AddressVerdict.foreign),
    ]) {
      final value = addressResult(id, handle, name: name);
      expect(value.verdict, expected);
      expect(value.address, addressFields(name)['address']);
      value.close();
      expect(value.isClosed, isTrue);
      expect(value.address, isEmpty);
    }
  });

  test('Mainnet fake uses the public native Mainnet address fixture', () async {
    final previous = signerNetworkState;
    var network = 1;
    var epoch = previous.epoch + 1;
    mockWalletMethods(messenger, channel, (call) async {
      expect(call.method, 'networkState');
      return {'version': 1, 'network': network, 'epoch': epoch};
    });
    await verifyNativeSignerNetwork();
    try {
      final fixture = jsonDecode(
        File(
          '../fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json',
        ).readAsStringSync(),
      ) as Map<String, dynamic>;
      for (final entry
          in (fixture['cases'] as List).cast<Map<String, dynamic>>()) {
        expect(
          addressFields(entry['name'] as String)['address'],
          entry['address'],
        );
      }
    } finally {
      network = previous.network;
      epoch++;
      await verifyNativeSignerNetwork();
    }
  });

  test(
    'address result refuses wrong identity scope schema and non-printable text',
    () {
      final invalid = <Map<String, dynamic>>[
        {...reply(), 'version': 1.0},
        {...reply(), 'version': true},
        {...reply(), 'id': handle},
        {...reply(), 'extra': true},
        {
          ...reply(),
          'verification': {...reply()['verification'], 'handle': id},
        },
        {
          ...reply(),
          'verification': {...reply()['verification'], 'accountIndex': 1},
        },
        {
          ...reply(),
          'verification': {...reply()['verification'], 'accountIndex': 0.0},
        },
        {
          ...reply(),
          'verification': {
            ...reply()['verification'],
            'activeNetwork': kSignerNetwork == 'mainnet'
                ? 'testnet'
                : 'mainnet',
          },
        },
        {
          ...reply(),
          'verification': {...reply()['verification'], 'verdict': 'verified'},
        },
        {
          ...reply(),
          'verification': {
            ...reply()['verification'],
            'address': '${addressFields()['address']}\n',
          },
        },
        {
          ...reply(),
          'verification': {...reply()['verification'], 'seed': 'forbidden'},
        },
      ];
      for (final value in invalid) {
        expect(
          () => AddressVerification.fromReply(value, id: id, handle: handle),
          throwsA(isA<NativeFailure>()),
        );
      }
      expect(
        () => AddressScanSession.fromReply({
          'version': 1,
          'id': id,
          'handle': '0' * 64,
        }, id),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  test(
    'closed reducer accepts every domain verdict only with matching evidence',
    () {
      final foreignNetwork = kSignerNetwork == 'mainnet'
          ? 'testnet'
          : 'mainnet';
      final cases = <(AddressVerdict, Map<String, dynamic>)>[
        (
          AddressVerdict.ownedReceive,
          {
            'receiverMask': 2,
            'orchardState': 'absent',
            'transparentState': 'ownedReceive',
            'searchLimit': 256,
          },
        ),
        (
          AddressVerdict.unsupported,
          {
            'verdict': 'unsupported',
            'receiverMask': 8,
            'orchardState': 'absent',
            'unsupportedMask': 8,
          },
        ),
        for (final mask in [2, 8])
          (
            AddressVerdict.wrongNetwork,
            {
              'verdict': 'wrongNetwork',
              'detectedNetwork': foreignNetwork,
              'receiverMask': mask,
              'orchardState': 'absent',
              'transparentState': mask == 2 ? 'notChecked' : 'absent',
              'unsupportedMask': mask & 8,
            },
          ),
        (
          AddressVerdict.ownedMixed,
          {
            'verdict': 'ownedMixed',
            'receiverMask': 3,
            'orchardState': 'ownedReceive',
            'saplingState': 'absent',
            'transparentState': 'ownedChange',
            'searchLimit': 256,
          },
        ),
        (
          AddressVerdict.inconclusive,
          {
            'verdict': 'inconclusive',
            'addressKind': 'P2PKH',
            'receiverMask': 2,
            'orchardState': 'absent',
            'saplingState': 'absent',
            'transparentState': 'notFoundInWindow',
            'searchLimit': 256,
          },
        ),
        (
          AddressVerdict.partial,
          {
            'verdict': 'partial',
            'receiverMask': 9,
            'orchardState': 'ownedReceive',
            'unsupportedMask': 8,
          },
        ),
        (
          AddressVerdict.mixedMismatch,
          {
            'verdict': 'mixedMismatch',
            'receiverMask': 9,
            'orchardState': 'foreign',
            'unsupportedMask': 8,
          },
        ),
        (
          AddressVerdict.foreign,
          {
            'verdict': 'foreign',
            'addressKind': 'Sapling',
            'receiverMask': 4,
            'orchardState': 'absent',
            'saplingState': 'foreign',
          },
        ),
        (
          AddressVerdict.ownedReceive,
          {
            'verdict': 'ownedReceive',
            'addressKind': 'Sapling',
            'receiverMask': 4,
            'orchardState': 'absent',
            'saplingState': 'ownedReceive',
          },
        ),
        (
          AddressVerdict.ownedChange,
          {
            'verdict': 'ownedChange',
            'addressKind': 'Sapling',
            'receiverMask': 4,
            'orchardState': 'absent',
            'saplingState': 'ownedChange',
          },
        ),
        (
          AddressVerdict.wrongNetwork,
          {
            'verdict': 'wrongNetwork',
            'detectedNetwork': foreignNetwork,
            'orchardState': 'notChecked',
            'saplingState': 'absent',
          },
        ),
        (
          AddressVerdict.unavailableNetwork,
          {
            'verdict': 'unavailableNetwork',
            'detectedNetwork': 'regtest',
            'orchardState': 'notChecked',
            'saplingState': 'absent',
          },
        ),
      ];
      for (final (expected, overrides) in cases) {
        final value = AddressVerification.fromReply(
          reply(overrides: overrides),
          id: id,
          handle: handle,
        );
        expect(value.verdict, expected);
        value.close();
      }

      for (final overrides in [
        {
          'verdict': 'unsupported',
          'receiverMask': 8,
          'orchardState': 'absent',
          'unsupportedMask': 0,
        },
        {
          'verdict': 'partial',
          'receiverMask': 10,
          'orchardState': 'absent',
          'transparentState': 'ownedReceive',
          'unsupportedMask': 8,
          'searchLimit': 256,
        },
        {
          'verdict': 'ownedReceive',
          'receiverMask': 5,
          'saplingState': 'foreign',
        },
        {
          'verdict': 'wrongNetwork',
          'detectedNetwork': foreignNetwork,
          'orchardState': 'ownedReceive',
          'saplingState': 'absent',
        },
        {
          'verdict': 'inconclusive',
          'addressKind': 'P2PKH',
          'receiverMask': 2,
          'orchardState': 'absent',
          'saplingState': 'absent',
          'transparentState': 'notFoundInWindow',
          'searchLimit': 0,
        },
      ]) {
        expect(
          () => AddressVerification.fromReply(
            reply(overrides: overrides),
            id: id,
            handle: handle,
          ),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('cancel and hidden acknowledgement remain independent of pending authentication', () async {
    final service = PlatformAddressCheckClient(
          selectedContext: fixtureWalletContext,
        ),
        pending = Completer<Map<String, dynamic>>();
    final methods = <String>[];
    mockWalletMethods(messenger, channel, (call) async {
      methods.add(call.method);
      expect(call.arguments, {'version': 1, 'id': id});
      if (call.method == 'verifyVaultAddress') return pending.future;
      return {
        'version': 1,
        'status': call.method == 'cancelVaultAddressScan'
            ? 'revoked'
            : 'closed',
      };
    });
    final verification = service.verify(id, handle);
    await service.cancel(id);
    await service.acknowledgeHidden(id);
    expect(methods, [
      'verifyVaultAddress',
      'cancelVaultAddressScan',
      'acknowledgeVaultAddressScanHidden',
    ]);
    pending.complete(reply());
    (await verification).close();
    mockWalletMethods(
      messenger,
      channel,
      (_) async => {'version': 1, 'status': 'revoked'},
    );
    await expectLater(
      service.acknowledgeHidden(id),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('one native privacy handler routes address events without replacing other purposes', () async {
    final addresses = <String>[], accounts = <String>[];
    final unified = <String>[];
    final subscriptions = [
      PlatformAddressCheckClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(addresses.add),
      PlatformAccountClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(accounts.add),
      PlatformUnifiedScanClient(selectedContext: fixtureWalletContext)
          .privacyRevocations
          .listen(unified.add),
    ];
    const codec = StandardMethodCodec();
    for (final kind in ['addressScan', 'account', 'unifiedScan']) {
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          MethodCall('privacyRevoked', {'version': 1, 'kind': kind, 'id': id}),
        ),
        (_) {},
      );
    }
    expect(addresses, [id]);
    expect(accounts, [id]);
    expect(unified, [id]);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  });
}
