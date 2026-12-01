import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/state/account_avatar_controller.dart';

import 'support/account_avatar_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Matcher failure(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  setUp(() => WalletSelectionController.observe('0100000000000000'));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('fifteen stable local IDs and bounded bundled paths only', () {
    expect(AccountAvatar.values.map((v) => v.id), [
      '01',
      '02',
      '03',
      '04',
      '05',
      '06',
      '07',
      '08',
      '09',
      '10',
      '11',
      '12',
      '13',
      '14',
      '15',
    ]);
    for (final avatar in AccountAvatar.values) {
      expect(AccountAvatar.fromId(avatar.id), avatar);
      expect(
        avatar.assetPath,
        'assets/artwork/profile-avatars/profile_picture_${avatar.id}.webp',
      );
    }
    for (final id in ['', '00', '16', '../01', 'Profile 01', 'pine']) {
      expect(AccountAvatar.fromId(id), isNull);
    }
  });
  test(
    'exact native methods and ACK for every ID in both network replies',
    () async {
      for (final network in PresentationNetwork.values) {
        final store = PlatformAccountAvatarClient(expectedNetwork: network);
        AccountAvatar? selected;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'vaultAvatarRead') {
            expect(call.arguments, {'version': 2});
          } else {
            expect(call.method, 'vaultAvatarWrite');
            final args = call.arguments as Map;
            expect(args.keys.toSet(), {'version', 'avatar', 'session'});
            selected = AccountAvatar.fromId(args['avatar'] as String);
          }
          return {
            'version': 2,
            'network': network.wireValue,
            'avatar': selected?.id,
            'session': '0100000000000000',
          };
        });
        expect(await store.load(), isNull);
        for (final id in AccountAvatar.values) {
          await store.save(id);
          expect(await store.load(), id);
        }
      }
    },
  );
  test('malformed native replies cannot publish an image', () async {
    final store = PlatformAccountAvatarClient(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    for (final reply in <Object?>[
      null,
      {},
      {
        'version': true,
        'network': 0,
        'avatar': '01',
        'session': '0100000000000000',
      },
      {
        'version': 2.0,
        'network': 0,
        'avatar': '01',
        'session': '0100000000000000',
      },
      {
        'version': 3,
        'network': 0,
        'avatar': '01',
        'session': '0100000000000000',
      },
      {
        'version': 2,
        'network': false,
        'avatar': '01',
        'session': '0100000000000000',
      },
      {
        'version': 2,
        'network': 2,
        'avatar': '01',
        'session': '0100000000000000',
      },
      {'version': 2, 'network': 0, 'avatar': 1, 'session': '0100000000000000'},
      {'version': 2, 'network': 0, 'avatar': '', 'session': '0100000000000000'},
      {
        'version': 2,
        'network': 0,
        'avatar': '01',
        'path': 'secret',
        'session': '0100000000000000',
      },
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(store.load(), failure('invalid_avatar_response'));
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 2,
        'network': 1,
        'avatar': '01',
        'session': '0100000000000000',
      },
    );
    await expectLater(store.load(), failure('vault_network_mismatch'));
  });
  test(
    'bounded unknown read IDs are unselected and never written on load',
    () async {
      final store = PlatformAccountAvatarClient(
        expectedNetwork: PresentationNetwork.mainnet,
      );
      for (final id in ['x', '00', '16', 'next', 'future-x', '../01']) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'vaultAvatarRead');
          return {
            'version': 2,
            'network': 0,
            'avatar': id,
            'session': '0100000000000000',
          };
        });
        expect(await store.load(), isNull);
      }
      for (final id in ['x' * 9, 'a\u0000', 'é']) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => {
            'version': 2,
            'network': 0,
            'avatar': id,
            'session': '0100000000000000',
          },
        );
        await expectLater(store.load(), failure('invalid_avatar_response'));
      }
    },
  );
  test('save requires matching non-null native acknowledgement', () async {
    final store = PlatformAccountAvatarClient(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    for (final reply in [null, '06']) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'version': 2,
          'network': 0,
          'avatar': reply,
          'session': '0100000000000000',
        },
      );
      await expectLater(
        store.save(AccountAvatar.profile03),
        failure('invalid_avatar_response'),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(
        code: 'private_native_error',
        message: 'private detail',
      ),
    );
    await expectLater(
      store.save(AccountAvatar.profile03),
      failure('avatar_unavailable'),
    );
  });
  test('native reply cannot survive a selected-network epoch change', () async {
    final pending = Completer<Object?>();
    final original = signerNetworkState;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'networkState') {
        return {
          'version': 1,
          'network': original.network,
          'epoch': original.epoch + 1,
        };
      }
      return pending.future;
    });
    final read = PlatformAccountAvatarClient().load();
    await Future<void>.delayed(Duration.zero);
    await verifyNativeSignerNetwork();
    pending.complete({
      'version': 2,
      'network': original.network - 1,
      'avatar': '06',
      'session': '0100000000000000',
    });
    await expectLater(read, failure('vault_network_mismatch'));
  });

  test('draft commits after ACK and repeated saves cannot queue', () async {
    final store = MemoryAvatarStore()..stored = AccountAvatar.profile01;
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    final saving = ctrl.save(AccountAvatar.profile06);
    expect(ctrl.value, AccountAvatar.profile01);
    expect(ctrl.saving, isTrue);
    await expectLater(
      ctrl.save(AccountAvatar.profile03),
      failure('vault_unavailable'),
    );
    expect(store.saves, 1);
    pending.complete();
    await saving;
    expect(ctrl.value, AccountAvatar.profile06);
    expect(ctrl.saving, isFalse);
  });
  test(
    'failed ACK keeps previous image and permits an explicit retry',
    () async {
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile01;
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      store.onSave = (_) async => throw const NativeFailure('vault_storage');
      await expectLater(
        ctrl.save(AccountAvatar.profile06),
        failure('vault_storage'),
      );
      expect(ctrl.value, AccountAvatar.profile01);
      expect(ctrl.saving, isFalse);
      store.onSave = null;
      await ctrl.save(AccountAvatar.profile06);
      expect(ctrl.value, AccountAvatar.profile06);
    },
  );
  test(
    'storage read failure stays unacknowledged until an explicit write ACK',
    () async {
      final store = MemoryAvatarStore()
        ..onLoad = () async => throw const NativeFailure('vault_storage');
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      expect(ctrl.value, isNull);
      expect(ctrl.available, isFalse);
      expect(ctrl.replacementRequired, isTrue);

      await ctrl.save(AccountAvatar.profile15);
      expect(ctrl.value, AccountAvatar.profile15);
      expect(ctrl.available, isTrue);
      expect(ctrl.replacementRequired, isFalse);
      expect(store.stored, AccountAvatar.profile15);
    },
  );
  test(
    'replacement write failure and context loss never publish a draft',
    () async {
      var allowed = true;
      final store = MemoryAvatarStore()
        ..onLoad = () async => throw const NativeFailure('vault_storage');
      final ctrl = AccountAvatarController(store, canUse: () => allowed);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      store.onSave = (_) async => throw const NativeFailure('vault_storage');
      await expectLater(
        ctrl.save(AccountAvatar.profile15),
        failure('vault_storage'),
      );
      expect(ctrl.value, isNull);
      expect(ctrl.available, isFalse);
      expect(ctrl.replacementRequired, isTrue);

      final pending = Completer<void>();
      store.onSave = (_) => pending.future;
      final saving = ctrl.save(AccountAvatar.profile15);
      allowed = false;
      ctrl.invalidate();
      pending.complete();
      await expectLater(saving, failure('vault_inactive'));
      expect(ctrl.value, isNull);
      expect(ctrl.available, isFalse);
      expect(ctrl.replacementRequired, isFalse);
    },
  );
  test(
    'hidden or unavailable mode masks base cache and issues no load or write',
    () async {
      var allowed = true;
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
      final ctrl = AccountAvatarController(store, canUse: () => allowed);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      expect(ctrl.value, AccountAvatar.profile06);
      allowed = false;
      expect(ctrl.value, isNull);
      await ctrl.load();
      await expectLater(
        ctrl.save(AccountAvatar.profile01),
        failure('vault_unavailable'),
      );
      expect(store.loads, 1);
      expect(store.saves, 0);
      expect(ctrl.available, isFalse);
    },
  );
  test('late load cannot leak into hidden or replacement context', () async {
    var allowed = true;
    final store = MemoryAvatarStore();
    final pending = Completer<AccountAvatar?>();
    store.onLoad = () => pending.future;
    final ctrl = AccountAvatarController(store, canUse: () => allowed);
    addTearDown(ctrl.dispose);
    final loading = ctrl.load();
    allowed = false;
    ctrl.invalidate();
    pending.complete(AccountAvatar.profile06);
    await loading;
    expect(ctrl.value, isNull);
    allowed = true;
    expect(ctrl.value, isNull);
    store.onLoad = () async => AccountAvatar.profile03;
    await ctrl.load();
    expect(ctrl.value, AccountAvatar.profile03);
  });
  test(
    'late save never publishes into a new generation even after return to base',
    () async {
      final store = MemoryAvatarStore();
      final pending = Completer<void>();
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      store.onSave = (_) => pending.future;
      final saving = ctrl.save(AccountAvatar.profile06);
      ctrl.invalidate();
      pending.complete();
      await expectLater(saving, failure('vault_inactive'));
      expect(ctrl.value, isNull);
      expect(ctrl.available, isFalse);
    },
  );
  test(
    'newer read wins and disposed controller ignores a late result',
    () async {
      final store = MemoryAvatarStore();
      final first = Completer<AccountAvatar?>();
      store.onLoad = () => first.future;
      final ctrl = AccountAvatarController(store, canUse: () => true);
      final old = ctrl.load();
      store.onLoad = () async => AccountAvatar.profile03;
      await ctrl.load();
      first.complete(AccountAvatar.profile06);
      await old;
      expect(ctrl.value, AccountAvatar.profile03);
      final last = Completer<AccountAvatar?>();
      store.onLoad = () => last.future;
      final late = ctrl.load();
      ctrl.dispose();
      last.complete(AccountAvatar.profile01);
      await late;
      expect(ctrl.value, isNull);
    },
  );
  test(
    'credential retention retires stale reads and keeps inactive caches masked',
    () async {
      var allowed = true;
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile03;
      final ctrl = AccountAvatarController(store, canUse: () => allowed);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      final pending = Completer<AccountAvatar?>();
      store.onLoad = () => pending.future;
      final stale = ctrl.load();
      allowed = false;
      ctrl.invalidate(preservePresentation: true);
      expect(ctrl.value, isNull);
      allowed = true;
      expect(ctrl.value, AccountAvatar.profile03);
      pending.complete(AccountAvatar.profile06);
      await stale;
      expect(ctrl.value, AccountAvatar.profile03);
      expect(store.loads, 2);
      ctrl.invalidate();
      expect(ctrl.value, isNull);
    },
  );
}
