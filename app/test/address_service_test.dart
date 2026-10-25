import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/review_scan_service.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/data/signer_network.dart';

import 'support/address_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32, handle = 'cd' * 32;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
      'transparentState': 'absent',
      'unsupportedMask': 0,
      'searchLimit': 0,
      'address': addressFields()['address'],
      ...overrides,
    },
  };

  test('address channel carries only version and id for keyless start and protected verification', () async {
    final service = PlatformAddressService();
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      expect(call.arguments, {'version': 1, 'id': id});
      return call.method == 'startVaultAddressScan'
          ? {
              'version': 1,
              'id': id,
              'handle': handle,
              'lifetime': {'kind': 'untimed'},
            }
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
          'lifetime': {'kind': 'untimed'},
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
          AddressVerdict.ownedMixed,
          {
            'verdict': 'ownedMixed',
            'receiverMask': 3,
            'orchardState': 'ownedReceive',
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
            'transparentState': 'notFoundInWindow',
            'searchLimit': 256,
          },
        ),
        (
          AddressVerdict.partial,
          {
            'verdict': 'partial',
            'receiverMask': 5,
            'orchardState': 'ownedReceive',
            'unsupportedMask': 4,
          },
        ),
        (
          AddressVerdict.mixedMismatch,
          {
            'verdict': 'mixedMismatch',
            'receiverMask': 5,
            'orchardState': 'foreign',
            'unsupportedMask': 4,
          },
        ),
        (
          AddressVerdict.unsupported,
          {
            'verdict': 'unsupported',
            'addressKind': 'Sapling',
            'receiverMask': 4,
            'orchardState': 'absent',
            'unsupportedMask': 4,
          },
        ),
        (
          AddressVerdict.wrongNetwork,
          {
            'verdict': 'wrongNetwork',
            'detectedNetwork': foreignNetwork,
            'orchardState': 'notChecked',
          },
        ),
        (
          AddressVerdict.unavailableNetwork,
          {
            'verdict': 'unavailableNetwork',
            'detectedNetwork': 'regtest',
            'orchardState': 'notChecked',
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
        {'verdict': 'ownedReceive', 'receiverMask': 5, 'unsupportedMask': 4},
        {
          'verdict': 'wrongNetwork',
          'detectedNetwork': foreignNetwork,
          'orchardState': 'ownedReceive',
        },
        {
          'verdict': 'inconclusive',
          'addressKind': 'P2PKH',
          'receiverMask': 2,
          'orchardState': 'absent',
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
    final service = PlatformAddressService(),
        pending = Completer<Map<String, dynamic>>();
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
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
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'status': 'revoked'},
    );
    await expectLater(
      service.acknowledgeHidden(id),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('one native privacy handler routes address events without replacing other purposes', () async {
    final addresses = <String>[], accounts = <String>[], requests = <String>[];
    final unified = <String>[];
    final subscriptions = [
      PlatformAddressService().privacyRevocations.listen(addresses.add),
      PlatformAccountService().privacyRevocations.listen(accounts.add),
      PlatformReviewScanService().privacyRevocations.listen(requests.add),
      PlatformUnifiedScanService().privacyRevocations.listen(unified.add),
    ];
    const codec = StandardMethodCodec();
    for (final kind in [
      'addressScan',
      'account',
      'reviewScan',
      'unifiedScan',
    ]) {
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
    expect(requests, [id]);
    expect(unified, [id]);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  });
}
