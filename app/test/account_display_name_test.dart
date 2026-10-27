import 'package:vault/ui/copy/model_copy.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';

final class MemoryAccountDisplayNameStore implements AccountDisplayNameStore {
  AccountDisplayName? stored;
  int loadCalls = 0;
  int saveCalls = 0;
  int clearCalls = 0;
  Future<AccountDisplayName?> Function()? onLoad;
  Future<void> Function(AccountDisplayName name)? onSave;
  Future<void> Function()? onClear;

  @override
  Future<AccountDisplayName?> load() async {
    loadCalls++;
    final handler = onLoad;
    return handler == null ? stored : handler();
  }

  @override
  Future<void> save(AccountDisplayName name) async {
    saveCalls++;
    final handler = onSave;
    if (handler != null) await handler(name);
    stored = name;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    final handler = onClear;
    if (handler != null) await handler();
    stored = null;
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('AccountDisplayName', () {
    test('empty local input uses the Account 0 labels', () {
      for (final input in ['', '   ']) {
        final name = AccountDisplayName.fromLocalInput(input);
        expect(name, AccountDisplayName.defaultAccount0);
        expect(name.homeLabel, 'Account 0');
        expect(name.signingLabel, 'Account 0');
        expect(name.customLabel, isNull);
      }
    });

    test('trims and preserves a Korean custom alias for display only', () {
      final name = AccountDisplayName.fromLocalInput('  로완 금고  ');

      expect(name.customLabel, '로완 금고');
      expect(name.homeLabel, '로완 금고 (Account 0)');
      expect(name.signingLabel, '로완 금고 (Account 0)');
      expect(name.isDefault, isFalse);
    });

    test('allows 48 single-byte code points and rejects the 49th', () {
      final accepted = List.filled(48, 'a').join();
      final rejected = '${accepted}a';

      expect(AccountDisplayName.fromLocalInput(accepted).customLabel, accepted);
      expect(
        () => AccountDisplayName.fromLocalInput(rejected),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'accepts 128 UTF-8 bytes and rejects the next multibyte character',
      () {
        final emojiBoundary = List.filled(32, '😀').join();
        final emojiOverLimit = '$emojiBoundary😀';
        final koreanBoundary = List.filled(42, '한').join();
        final koreanOverLimit = '$koreanBoundary한';

        expect(
          AccountDisplayName.fromLocalInput(emojiBoundary).customLabel,
          emojiBoundary,
        );
        expect(
          AccountDisplayName.fromLocalInput(koreanBoundary).customLabel,
          koreanBoundary,
        );
        expect(
          () => AccountDisplayName.fromLocalInput(emojiOverLimit),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              AccountDisplayName.tooLongFormatError,
            ),
          ),
        );
        expect(
          () => AccountDisplayName.fromLocalInput(koreanOverLimit),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              AccountDisplayName.tooLongFormatError,
            ),
          ),
        );
      },
    );

    test(
      'rejects controls, line breaks, and bidi controls before trimming',
      () {
        for (final input in [
          'name\n',
          '\tname',
          'name\u007f',
          'name\u009f',
          'name\u061c',
          'name\u200e',
          'name\u202e',
          'name\u2066',
        ]) {
          expect(
            () => AccountDisplayName.fromLocalInput(input),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                'Invalid account display name',
              ),
            ),
          );
        }
      },
    );
  });

  group('AccountDisplayNameController', () {
    late MemoryAccountDisplayNameStore store;
    late AccountDisplayNameController controller;

    setUp(() {
      store = MemoryAccountDisplayNameStore();
      controller = AccountDisplayNameController(store);
    });

    tearDown(() {
      controller.dispose();
    });

    test('loads a vault-scoped alias exactly once', () async {
      store.stored = AccountDisplayName.fromLocalInput('Cold vault');

      await controller.load();

      expect(store.loadCalls, 1);
      expect(controller.homeLabel, 'Cold vault (Account 0)');
      expect(controller.signingLabel, 'Cold vault (Account 0)');
      expect(controller.busy, isFalse);
    });

    test('does not publish a name before its save succeeds', () async {
      final pending = Completer<void>();
      store.onSave = (_) => pending.future;

      final saving = controller.saveLocalInput('Travel vault');
      await settle();

      expect(store.saveCalls, 1);
      expect(controller.homeLabel, 'Account 0');
      expect(controller.busy, isTrue);

      pending.complete();
      await saving;

      expect(controller.homeLabel, 'Travel vault (Account 0)');
      expect(controller.busy, isFalse);
    });

    test('failed save preserves the last committed name', () async {
      await controller.saveLocalInput('Existing');
      store.onSave = (_) async => throw StateError('storage failed');

      await expectLater(
        controller.saveLocalInput('Replacement'),
        throwsStateError,
      );

      expect(store.saveCalls, 2);
      expect(controller.homeLabel, 'Existing (Account 0)');
      expect(store.stored!.homeLabel, 'Existing (Account 0)');
      expect(controller.busy, isFalse);
    });

    test('a stale load cannot replace a newer queued save', () async {
      final pendingLoad = Completer<AccountDisplayName?>();
      final pendingSave = Completer<void>();
      store.onLoad = () => pendingLoad.future;
      store.onSave = (_) => pendingSave.future;

      final loading = controller.load();
      final saving = controller.saveLocalInput('New name');
      pendingLoad.complete(AccountDisplayName.fromLocalInput('Stale name'));
      await loading;

      expect(controller.homeLabel, 'Account 0');
      expect(store.saveCalls, 1);

      pendingSave.complete();
      await saving;

      expect(controller.homeLabel, 'New name (Account 0)');
      expect(store.stored!.homeLabel, 'New name (Account 0)');
    });

    test(
      'concurrent saves execute in order and commit exactly once each',
      () async {
        final first = Completer<void>();
        final second = Completer<void>();
        final started = <String>[];
        store.onSave = (name) {
          started.add(name.homeLabel);
          return started.length == 1 ? first.future : second.future;
        };

        final savingFirst = controller.saveLocalInput('First');
        final savingSecond = controller.saveLocalInput('Second');
        await settle();

        expect(started, ['First (Account 0)']);
        expect(store.saveCalls, 1);

        first.complete();
        await savingFirst;
        await settle();
        expect(started, ['First (Account 0)', 'Second (Account 0)']);
        expect(controller.homeLabel, 'First (Account 0)');

        second.complete();
        await savingSecond;

        expect(store.saveCalls, 2);
        expect(controller.homeLabel, 'Second (Account 0)');
        expect(store.stored!.homeLabel, 'Second (Account 0)');
      },
    );

    test('a failed write does not block the next serialized write', () async {
      var attempt = 0;
      store.onSave = (_) async {
        attempt++;
        if (attempt == 1) throw StateError('first failed');
      };

      final first = controller.saveLocalInput('First');
      final second = controller.saveLocalInput('Second');

      await expectLater(first, throwsStateError);
      await second;

      expect(store.saveCalls, 2);
      expect(controller.homeLabel, 'Second (Account 0)');
    });

    test('clear drains an accepted save before removing the alias', () async {
      final pendingSave = Completer<void>();
      store.onSave = (_) => pendingSave.future;

      final saving = controller.saveLocalInput('Temporary');
      final clearing = controller.clear();
      await settle();

      expect(store.saveCalls, 1);
      expect(store.clearCalls, 0);
      expect(controller.homeLabel, 'Account 0');

      pendingSave.complete();
      await saving;
      await clearing;

      expect(store.saveCalls, 1);
      expect(store.clearCalls, 1);
      expect(store.stored, isNull);
      expect(controller.homeLabel, 'Account 0');
      expect(controller.busy, isFalse);
    });

    test('failed clear cannot discard the committed alias', () async {
      await controller.saveLocalInput('Keep me');
      store.onClear = () async => throw StateError('clear failed');

      await expectLater(controller.clear(), throwsStateError);

      expect(store.clearCalls, 1);
      expect(controller.homeLabel, 'Keep me (Account 0)');
      expect(store.stored!.homeLabel, 'Keep me (Account 0)');
    });

    test(
      'empty save input clears instead of storing a default label',
      () async {
        await controller.saveLocalInput('Stored');
        final savesBefore = store.saveCalls;

        await controller.saveLocalInput('   ');

        expect(store.saveCalls, savesBefore);
        expect(store.clearCalls, 1);
        expect(store.stored, isNull);
        expect(controller.homeLabel, 'Account 0');
      },
    );
  });
}
