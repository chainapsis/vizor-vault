import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:characters/characters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';

final class MemoryAccountDisplayNameStore implements AccountDisplayNameClient {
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
      final name = AccountDisplayName.fromLocalInput('');
      expect(name, AccountDisplayName.defaultAccount0);
      expect(name.homeLabel, 'Account 0');
      expect(name.signingLabel, 'Account 0');
      expect(name.customLabel, isNull);
    });

    test('preserves a Korean custom alias for display only', () {
      final name = AccountDisplayName.fromLocalInput('로완 금고');

      expect(name.customLabel, '로완 금고');
      expect(name.homeLabel, '로완 금고');
      expect(name.signingLabel, '로완 금고');
      expect(name.isDefault, isFalse);
    });

    final fixture = jsonDecode(
      File('../fixtures/app/vault_name_policy_v1.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final vector in fixture['vectors'] as List<dynamic>) {
      test('shared name vector: ${vector['id']}', () {
        expect(fixture['unicode_version'], '16.0.0');
        final input = vector['input'] as String;
        expect(input.characters.length, vector['graphemes']);
        expect(utf8.encode(input).length, vector['utf8_bytes']);
        // Preflight must pass every name Rust accepts. Only Rust decides NFC.
        if (vector['rust_valid'] as bool) {
          final name = AccountDisplayName.fromLocalInput(input);
          expect(name.customLabel ?? '', input);
          expect(CredentialVaultLabel(input, 1).name, input);
        }
        final storedLabel = vector['stored_rust_label'] as String?;
        if (storedLabel != null) {
          expect(
            AccountDisplayName.fromStoredName(input).customLabel ?? '',
            storedLabel,
          );
        }
      });
    }

    test(
      'checks byte and character limits and hidden suffixes before display',
      () {
        expect(
          () => AccountDisplayName.fromLocalInput('a' * 21),
          throwsFormatException,
        );
        expect(
          () => AccountDisplayName.fromLocalInput('q${'\u0301' * 64}'),
          throwsFormatException,
        );
        for (final suffix in ['\u200c', '\u2028', '\ue000', '\u{10ffff}']) {
          expect(
            () => AccountDisplayName.fromStoredName('${'a' * 20}$suffix'),
            throwsFormatException,
          );
        }
      },
    );

    test('leaves NFC decisions to Rust and preserves the submitted text', () {
      for (final input in ['e\u0301', 'Cafe\u0301', '\u1100\u1161']) {
        expect(AccountDisplayName.fromLocalInput(input).customLabel, input);
      }
    });

    test('rejects controls and malformed UTF-16', () {
      for (final input in [
        'name\n',
        'a\ud800b',
        'a\udfffb',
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
    });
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

    test(
      'wallet retirement invalidates late name reads and publications',
      () async {
        final read = Completer<AccountDisplayName?>();
        store.onLoad = () => read.future;
        final loading = controller.load();
        await settle();
        controller.invalidate();
        read.complete(AccountDisplayName.fromLocalInput('Old wallet'));
        await loading;
        expect(controller.value, AccountDisplayName.defaultAccount0);
      },
    );

    test('queued mutations never start against a different wallet', () async {
      final read = Completer<AccountDisplayName?>();
      store.onLoad = () => read.future;
      final loading = controller.load();
      final saving = controller.saveLocalInput('Old wallet');
      final clearing = controller.clear();
      await settle();
      controller.invalidate();
      read.complete(null);
      await loading;
      await expectLater(saving, throwsStateError);
      await expectLater(clearing, throwsStateError);
      expect(store.saveCalls, 0);
      expect(store.clearCalls, 0);
      expect(controller.value, AccountDisplayName.defaultAccount0);
    });

    test(
      'in-flight old mutation cannot publish after wallet retirement',
      () async {
        final write = Completer<void>();
        store.onSave = (_) => write.future;
        final saving = controller.saveLocalInput('Old wallet');
        await settle();
        controller.invalidate();
        write.complete();
        await saving;
        expect(controller.value, AccountDisplayName.defaultAccount0);
      },
    );

    test('loads a vault-scoped alias exactly once', () async {
      store.stored = AccountDisplayName.fromLocalInput('Cold vault');

      await controller.load();

      expect(store.loadCalls, 1);
      expect(controller.homeLabel, 'Cold vault');
      expect(controller.signingLabel, 'Cold vault');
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

      expect(controller.homeLabel, 'Travel vault');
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
      expect(controller.homeLabel, 'Existing');
      expect(store.stored!.homeLabel, 'Existing');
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

      expect(controller.homeLabel, 'New name');
      expect(store.stored!.homeLabel, 'New name');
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

        expect(started, ['First']);
        expect(store.saveCalls, 1);

        first.complete();
        await savingFirst;
        await settle();
        expect(started, ['First', 'Second']);
        expect(controller.homeLabel, 'First');

        second.complete();
        await savingSecond;

        expect(store.saveCalls, 2);
        expect(controller.homeLabel, 'Second');
        expect(store.stored!.homeLabel, 'Second');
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
      expect(controller.homeLabel, 'Second');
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
      expect(controller.homeLabel, 'Keep me');
      expect(store.stored!.homeLabel, 'Keep me');
    });

    test(
      'empty save input clears instead of storing a default label',
      () async {
        await controller.saveLocalInput('Stored');
        final savesBefore = store.saveCalls;

        await controller.saveLocalInput('');

        expect(store.saveCalls, savesBefore);
        expect(store.clearCalls, 1);
        expect(store.stored, isNull);
        expect(controller.homeLabel, 'Account 0');
      },
    );
  });
}
