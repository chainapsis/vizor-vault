import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/ui/account_avatar_controller.dart';

import 'support/account_avatar_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Matcher failure(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('six stable local IDs and bounded bundled paths only', () {
    expect(AccountAvatar.values.map((v) => v.name), [
      'pine',
      'mountain',
      'moon',
      'reeds',
      'cairn',
      'fern',
    ]);
    for (final avatar in AccountAvatar.values) {
      expect(AccountAvatar.fromId(avatar.name), avatar);
      expect(
        avatar.assetPath,
        'assets/artwork/profile-avatars/${avatar.name}.webp',
      );
    }
    for (final id in ['', '../pine', 'Pine', 'https://example.com']) {
      expect(AccountAvatar.fromId(id), isNull);
    }
  });
  test(
    'exact native methods and ACK for every ID in both network replies',
    () async {
      for (final network in PresentationNetwork.values) {
        final store = PlatformAccountAvatarStore(expectedNetwork: network);
        AccountAvatar? selected;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'vaultAvatarRead') {
            expect(call.arguments, {'version': 1});
          } else {
            expect(call.method, 'vaultAvatarWrite');
            final args = call.arguments as Map;
            expect(args.keys.toSet(), {'version', 'avatar'});
            selected = AccountAvatar.fromId(args['avatar'] as String);
          }
          return {
            'version': 1,
            'network': network.wireValue,
            'avatar': selected?.name,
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
    final store = PlatformAccountAvatarStore(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    for (final reply in <Object?>[
      null,
      {},
      {'version': true, 'network': 0, 'avatar': 'pine'},
      {'version': 1.0, 'network': 0, 'avatar': 'pine'},
      {'version': 2, 'network': 0, 'avatar': 'pine'},
      {'version': 1, 'network': false, 'avatar': 'pine'},
      {'version': 1, 'network': 2, 'avatar': 'pine'},
      {'version': 1, 'network': 0, 'avatar': 1},
      {'version': 1, 'network': 0, 'avatar': ''},
      {'version': 1, 'network': 0, 'avatar': 'tree'},
      {'version': 1, 'network': 0, 'avatar': '../pine'},
      {'version': 1, 'network': 0, 'avatar': 'pine', 'path': 'secret'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(store.load(), failure('invalid_avatar_response'));
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'network': 1, 'avatar': 'pine'},
    );
    await expectLater(store.load(), failure('vault_network_mismatch'));
  });
  test('save requires matching non-null native acknowledgement', () async {
    final store = PlatformAccountAvatarStore(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    for (final reply in [null, 'fern']) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': 1, 'network': 0, 'avatar': reply},
      );
      await expectLater(
        store.save(AccountAvatar.moon),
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
      store.save(AccountAvatar.moon),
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
    final read = PlatformAccountAvatarStore().load();
    await Future<void>.delayed(Duration.zero);
    await verifyNativeSignerNetwork();
    pending.complete({
      'version': 1,
      'network': original.network - 1,
      'avatar': 'fern',
    });
    await expectLater(read, failure('vault_network_mismatch'));
  });

  test('draft commits after ACK and repeated saves cannot queue', () async {
    final store = MemoryAvatarStore()..stored = AccountAvatar.pine;
    final ctrl = AccountAvatarController(store, canUse: () => true);
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    final saving = ctrl.save(AccountAvatar.fern);
    expect(ctrl.value, AccountAvatar.pine);
    expect(ctrl.saving, isTrue);
    await expectLater(
      ctrl.save(AccountAvatar.moon),
      failure('vault_unavailable'),
    );
    expect(store.saves, 1);
    pending.complete();
    await saving;
    expect(ctrl.value, AccountAvatar.fern);
    expect(ctrl.saving, isFalse);
  });
  test(
    'failed ACK keeps previous image and permits an explicit retry',
    () async {
      final store = MemoryAvatarStore()..stored = AccountAvatar.pine;
      final ctrl = AccountAvatarController(store, canUse: () => true);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      store.onSave = (_) async => throw const NativeFailure('vault_storage');
      await expectLater(
        ctrl.save(AccountAvatar.fern),
        failure('vault_storage'),
      );
      expect(ctrl.value, AccountAvatar.pine);
      expect(ctrl.saving, isFalse);
      store.onSave = null;
      await ctrl.save(AccountAvatar.fern);
      expect(ctrl.value, AccountAvatar.fern);
    },
  );
  test(
    'hidden or unavailable mode masks base cache and issues no load or write',
    () async {
      var allowed = true;
      final store = MemoryAvatarStore()..stored = AccountAvatar.fern;
      final ctrl = AccountAvatarController(store, canUse: () => allowed);
      addTearDown(ctrl.dispose);
      await ctrl.load();
      expect(ctrl.value, AccountAvatar.fern);
      allowed = false;
      expect(ctrl.value, isNull);
      await ctrl.load();
      await expectLater(
        ctrl.save(AccountAvatar.pine),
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
    pending.complete(AccountAvatar.fern);
    await loading;
    expect(ctrl.value, isNull);
    allowed = true;
    expect(ctrl.value, isNull);
    store.onLoad = () async => AccountAvatar.moon;
    await ctrl.load();
    expect(ctrl.value, AccountAvatar.moon);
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
      final saving = ctrl.save(AccountAvatar.fern);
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
      store.onLoad = () async => AccountAvatar.moon;
      await ctrl.load();
      first.complete(AccountAvatar.fern);
      await old;
      expect(ctrl.value, AccountAvatar.moon);
      final last = Completer<AccountAvatar?>();
      store.onLoad = () => last.future;
      final late = ctrl.load();
      ctrl.dispose();
      last.complete(AccountAvatar.pine);
      await late;
      expect(ctrl.value, isNull);
    },
  );
  test(
    'credential retention retires stale reads and keeps inactive caches masked',
    () async {
      var allowed = true;
      final store = MemoryAvatarStore()..stored = AccountAvatar.moon;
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
      expect(ctrl.value, AccountAvatar.moon);
      pending.complete(AccountAvatar.fern);
      await stale;
      expect(ctrl.value, AccountAvatar.moon);
      expect(store.loads, 2);
      ctrl.invalidate();
      expect(ctrl.value, isNull);
    },
  );
}
