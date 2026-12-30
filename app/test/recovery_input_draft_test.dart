import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/state/recovery_input_draft.dart';

void main() {
  test('indexed editing clears prefix and every discarded index without refilling an old word', () {
    final draft = RecoveryInputDraft();
    addTearDown(draft.dispose);
    for (var index = 0; index < 24; index++) {
      draft.prefix.replaceRecoveryPrefix(recoveryDictionary[index]);
      draft.acceptTypedWord();
    }
    draft.editFrom(12);
    expect(draft.count, 12);
    expect(draft.wordAt(11), recoveryDictionary[11]);
    expect(draft.wordAt(12), isNull);
    expect(draft.prefix.isEmpty, isTrue);
    for (var index = 12; index < 24; index++) {
      draft.prefix.replaceRecoveryPrefix(recoveryDictionary[0]);
      draft.acceptTypedWord();
    }
    draft.takePayload().encodeOnce((bytes) {
      expect(bytes.skip(24).every((value) => value == 0), isTrue);
      return ByteData(0);
    });
  });

  test('public dictionary has the existing ordered 2048 bounded words', () {
    expect(recoveryDictionary, hasLength(2048));
    expect(recoveryDictionary.toSet(), hasLength(2048));
    expect([...recoveryDictionary]..sort(), recoveryDictionary);
    expect(
      recoveryDictionary.every((w) => RegExp(r'^[a-z]{1,8}$').hasMatch(w)),
      isTrue,
    );
  });

  test(
    'ordered prefix lookup preserves exact, unique and ambiguous matches',
    () {
      final draft = RecoveryInputDraft();
      addTearDown(draft.dispose);
      for (final prefix in [
        'a',
        'ab',
        'abando',
        'act',
        'actr',
        'z',
        'zoo',
        'zzzz',
      ]) {
        draft.prefix.replaceRecoveryPrefix(prefix);
        final expected = [
          for (final (index, word) in recoveryDictionary.indexed)
            if (word.startsWith(prefix)) index,
        ];
        final matches = draft.matches;
        expect(matches.suggestions, expected.take(5));
        final exact = recoveryDictionary.indexOf(prefix);
        expect(
          matches.accepted,
          exact >= 0
              ? exact
              : expected.length == 1
              ? expected.single
              : null,
        );
      }
    },
  );

  test('suggestions are bounded and ambiguous input cannot advance', () {
    final draft = RecoveryInputDraft();
    addTearDown(draft.dispose);
    draft.prefix.replaceRecoveryPrefix('a');
    expect(draft.suggestions, hasLength(5));
    expect(draft.acceptTypedWord(), isFalse);
    expect(draft.invalidPrefix, isTrue);
    expect(draft.count, 0);
    draft.prefix.replaceRecoveryPrefix('abandon');
    expect(draft.invalidPrefix, isFalse);
    expect(draft.acceptTypedWord(), isTrue);
    expect(draft.count, 1);
    expect(draft.prefix.isEmpty, isTrue);
  });

  test(
    'unique prefix completes and Previous removes exactly the last word',
    () {
      final draft = RecoveryInputDraft();
      addTearDown(draft.dispose);
      draft.prefix.replaceRecoveryPrefix('abando');
      expect(draft.acceptTypedWord(), isTrue);
      draft.prefix.replaceRecoveryPrefix('abil');
      expect(draft.chooseSuggestion(0), isTrue);
      expect(draft.count, 2);
      draft.previous();
      expect(draft.count, 1);
      expect(draft.wordAt(1), isNull);
      expect(draft.prefix.isEmpty, isTrue);
      expect(draft.chooseSuggestion(5), isFalse);
    },
  );

  test(
    'word 24 completes local input without submitting or retaining a retry',
    () {
      final draft = RecoveryInputDraft();
      addTearDown(draft.dispose);
      for (var i = 0; i < 24; i++) {
        draft.prefix.replaceRecoveryPrefix(recoveryDictionary[i]);
        expect(draft.acceptTypedWord(), isTrue);
      }
      expect(draft.complete, isTrue);
      expect(draft.retired, isFalse);
      expect(draft.acceptTypedWord(), isFalse);
      final payload = draft.takePayload();
      expect(draft.retired, isTrue);
      expect(draft.count, 0);
      expect(draft.wordAt(0), isNull);
      expect(() => draft.takePayload(), throwsStateError);
      payload.encodeOnce((bytes) {
        expect(bytes.length, 48);
        for (var i = 0; i < 24; i++) {
          expect(bytes[i * 2], 0);
          expect(bytes[i * 2 + 1], i);
        }
        return ByteData(0);
      });
    },
  );

  test('Previous after word 24 creates a fresh editable current prefix', () {
    final draft = RecoveryInputDraft();
    addTearDown(draft.dispose);
    for (var i = 0; i < 24; i++) {
      draft.prefix.replaceRecoveryPrefix(recoveryDictionary[i]);
      draft.acceptTypedWord();
    }
    draft.prefix.retire();
    draft.previous();
    draft.prefix.replaceRecoveryPrefix(recoveryDictionary[23]);
    expect(draft.acceptTypedWord(), isTrue);
    expect(draft.complete, isTrue);
  });

  test('retirement erases selected input and rejects later edits/actions', () {
    final draft = RecoveryInputDraft();
    addTearDown(draft.dispose);
    draft.prefix.replaceRecoveryPrefix('abandon');
    draft.acceptTypedWord();
    draft.prefix.replaceRecoveryPrefix('a');
    draft.retire();
    expect(draft.count, 0);
    expect(draft.wordAt(0), isNull);
    expect(draft.suggestions, isEmpty);
    expect(draft.acceptTypedWord(), isFalse);
    expect(draft.chooseSuggestion(0), isFalse);
    draft.previous();
    expect(draft.count, 0);
  });

  test('payload wipes its owned input after encoding, including failure', () {
    final bytes = Uint8List(48)..[1] = 1;
    final payload = RecoveryWordsPayload(bytes);
    expect(
      () => payload.encodeOnce(
        (_) => throw StateError('Synthetic encoder failure'),
      ),
      throwsStateError,
    );
    expect(bytes.every((b) => b == 0), isTrue);
    expect(
      () => payload.encodeOnce((_) => ByteData(0)),
      throwsA(isA<CredentialFailure>()),
    );
    final invalid = Uint8List(48)..[0] = 8;
    expect(
      () => RecoveryWordsPayload(invalid),
      throwsA(isA<CredentialFailure>()),
    );
    expect(invalid.every((b) => b == 0), isTrue);
  });
}
