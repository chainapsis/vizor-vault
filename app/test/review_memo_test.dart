import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/review_memo.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

List<int> paddedText(String value) {
  final encoded = utf8.encode(value);
  return [...encoded, ...List<int>.filled(512 - encoded.length, 0)];
}

void main() {
  test(
    'invisible memo paint never changes exact bytes or account validation',
    () {
      final input = 'memo\u00ad\u200b\u200c\u200d\u2060\ufeff\u{e0061}';
      final bytes = paddedText(input);
      final memo = ReviewMemo(bytes: bytes, kind: ReviewMemoKind.text);
      expect(
        memo.decodedText,
        r'memo\u00ad\u200b\u200c\u200d\u2060\ufeff\ue0061',
      );
      expect(memo.bytes, bytes);
      expect(memo.hex.length, 1024);
      expect(
        AccountDisplayName.fromLocalInput('local\u200bname').customLabel,
        'local\u200bname',
      );
      expect(
        () => AccountDisplayName.fromLocalInput('local\u202ename'),
        throwsFormatException,
      );
    },
  );

  test('empty memo requires f6 followed by zero padding', () {
    final bytes = [0xf6, ...List<int>.filled(511, 0)];
    final memo = ReviewMemo(bytes: bytes, kind: ReviewMemoKind.empty);

    expect(memo.kind, ReviewMemoKind.empty);
    expect(memo.displayText, 'Empty memo');
    expect(memo.bytes, bytes);
    expect(memo.hex, 'f6${List.filled(511, '00').join()}');
  });

  test('text memo strips padding and escapes control and bidi codepoints', () {
    final memo = ReviewMemo(
      bytes: paddedText('hello\n\u202eworld\u2066'),
      kind: ReviewMemoKind.text,
    );

    expect(memo.displayText, r'hello\u000a\u202eworld\u2066');
    expect(memo.hex.length, 1024);
    expect(memo.hex, startsWith('68656c6c6f0a'));
    expect(memo.hex, endsWith('00'));
  });

  test('arbitrary memo preserves every byte and exposes exact full hex', () {
    final bytes = List<int>.generate(512, (index) => index % 256)..[0] = 0xf5;
    final memo = ReviewMemo(bytes: bytes, kind: ReviewMemoKind.arbitrary);

    expect(memo.displayText, 'Binary memo');
    expect(memo.bytes, bytes);
    expect(memo.hex.length, 1024);
    expect(
      memo.hex,
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
    );
  });

  test('copies input bytes and exposes an unmodifiable view', () {
    final input = paddedText('memo');
    final memo = ReviewMemo(bytes: input, kind: ReviewMemoKind.text);
    input[0] = 0xf5;

    expect(memo.bytes.first, 0x6d);
    expect(() => memo.bytes[0] = 0, throwsUnsupportedError);
    expect(memo.displayText, 'memo');
  });

  test('rejects invalid length and byte range without echoing payloads', () {
    for (final bytes in [
      List<int>.filled(511, 0),
      List<int>.filled(513, 0),
      [0, ...List<int>.filled(510, 0), -1],
      [0, ...List<int>.filled(510, 0), 256],
    ]) {
      expect(
        () => ReviewMemo(bytes: bytes, kind: ReviewMemoKind.text),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Invalid review memo bytes',
          ),
        ),
      );
    }
  });

  test('rejects every supplied kind that disagrees with classification', () {
    final empty = [0xf6, ...List<int>.filled(511, 0)];
    final text = paddedText('memo');
    final arbitrary = [0xf5, ...List<int>.filled(511, 0)];

    for (final mismatch in [
      (empty, ReviewMemoKind.text),
      (text, ReviewMemoKind.arbitrary),
      (arbitrary, ReviewMemoKind.empty),
    ]) {
      expect(
        () => ReviewMemo(bytes: mismatch.$1, kind: mismatch.$2),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Invalid review memo kind',
          ),
        ),
      );
    }
  });

  test('rejects invalid UTF-8 classified as text without exposing bytes', () {
    final invalid = [0xc3, 0x28, ...List<int>.filled(510, 0)];

    expect(
      () => ReviewMemo(bytes: invalid, kind: ReviewMemoKind.text),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Invalid review text memo encoding',
        ),
      ),
    );
  });
}
