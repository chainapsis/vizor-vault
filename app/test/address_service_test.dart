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
  Map<String, dynamic> reply({String ownership = 'external'}) => {
    'version': 1,
    'id': id,
    'verification': {
      'handle': handle,
      'network': kSignerNetwork,
      'accountIndex': 0,
      'ownership': ownership,
      'address': addressFields()['address'],
    },
  };

  test(
    'address channel carries only version and id for keyless start and protected verification',
    () async {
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
      await expectLater(
        service.start('invalid'),
        throwsA(isA<NativeFailure>()),
      );
      expect(methods, hasLength(2));
    },
  );

  test(
    'all six public native results preserve external internal and not-owned distinctions',
    () {
      for (final (name, expected) in [
        ('default_external', AddressOwnership.external),
        ('rotated_external', AddressOwnership.external),
        ('maximum_diversifier', AddressOwnership.external),
        ('internal_change', AddressOwnership.internal),
        ('other_account', AddressOwnership.notOwned),
        ('same_seed_account_one', AddressOwnership.notOwned),
      ]) {
        final value = addressResult(id, handle, name: name);
        expect(value.ownership, expected);
        expect(value.address, addressFields(name)['address']);
        value.close();
        expect(value.isClosed, isTrue);
        expect(value.address, isEmpty);
      }
    },
  );

  test(
    'address result refuses wrong identity scope profile schema and altered address text',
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
            'network': kSignerNetwork == 'mainnet' ? 'testnet' : 'mainnet',
          },
        },
        {
          ...reply(),
          'verification': {...reply()['verification'], 'ownership': 'verified'},
        },
        {
          ...reply(),
          'verification': {
            ...reply()['verification'],
            'address': (addressFields()['address'] as String).toUpperCase(),
          },
        },
        {
          ...reply(),
          'verification': {
            ...reply()['verification'],
            'address': 'zcash:${addressFields()['address']}',
          },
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
    'cancel and hidden acknowledgement remain independent of pending authentication',
    () async {
      final service = PlatformAddressService(),
          pending = Completer<Map<String, dynamic>>();
      final methods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        expect(call.arguments, {'version': 1, 'id': id});
        if (call.method == 'verifyVaultAddress') return pending.future;
        return {
          'version': 1,
          'status':
              call.method == 'cancelVaultAddressScan' ? 'revoked' : 'closed',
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
    },
  );

  test(
    'one native privacy handler routes address events without replacing other purposes',
    () async {
      final addresses = <String>[],
          accounts = <String>[],
          requests = <String>[];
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
            MethodCall('privacyRevoked', {
              'version': 1,
              'kind': kind,
              'id': id,
            }),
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
    },
  );
}
