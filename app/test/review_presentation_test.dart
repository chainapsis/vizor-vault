import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';

void main() {
  test('review heights retain every digit with source grouping', () {
    expect(formatBlockHeight(0), '0');
    expect(formatBlockHeight(999), '999');
    expect(formatBlockHeight(1000), '1,000');
    expect(formatBlockHeight(3140040), '3,140,040');
    expect(formatBlockHeight(4294967295), '4,294,967,295');
  });

  test(
    'mixed RTL memo isolates complete numeric groups and visible escapes',
    () {
      const text = r'שלום 123 456 \u200b 78.90';
      expect(
        memoDirectionalText(text),
        'שלום \u2066123 456\u2069 \u2066\\u200b\u2069 \u206678.90\u2069',
      );
      expect(memoDirectionalText('rent 123 456'), 'rent 123 456');
      expect(memoDirectionalText('مرحبا ١٢٣ ٤٥٦'), 'مرحبا \u2066١٢٣ ٤٥٦\u2069');
    },
  );

  for (final (address, expected) in <(String, List<String>)>[
    ('u1abcd0123x', ['u1ab', 'cd01', '23x']),
    ('utest1abcd0123x', ['utes', 't1ab', 'cd01', '23x']),
    ('uregtest1abcd0123x', ['ureg', 'test', '1abc', 'd012', '3x']),
    ('zs1abcd0123x', ['zs1a', 'bcd0', '123x']),
    ('ztestsapling1abcd0123x', ['ztes', 'tsap', 'ling', '1abc', 'd012', '3x']),
    (
      'zregtestsapling1abcd0123x',
      ['zreg', 'test', 'sapl', 'ing1', 'abcd', '0123', 'x'],
    ),
    ('t1AbCdef0123', ['t1Ab', 'Cdef', '0123']),
    ('tmAbCdef0123', ['tmAb', 'Cdef', '0123']),
    ('tex1abcd0123x', ['tex1', 'abcd', '0123', 'x']),
    ('textest1abcd0123x', ['text', 'est1', 'abcd', '0123', 'x']),
    ('texregtest1abcd0123x', ['texr', 'egte', 'st1a', 'bcd0', '123x']),
    ('UTEST1abcd0123x', ['UTES', 'T1ab', 'cd01', '23x']),
    ('not1aKnownPrefix', ['not1', 'aKno', 'wnPr', 'efix']),
  ]) {
    test(
      'complete shared review groups preserve every character: $address',
      () {
        final groups = reviewAddressGroups(' $address\n');
        expect(groups, expected);
        expect(groups.join(), address);
        expect(() => groups.add('changed'), throwsUnsupportedError);
      },
    );
  }

  group('formatReviewZecAmount', () {
    test('matches your wallet app exact min-zero formatting vectors', () {
      const vectors = <int, String>{
        0: '0',
        1: '0.00000001',
        10: '0.0000001',
        100000000: '1',
        100000010: '1.0000001',
        123450000: '1.2345',
        123456789: '1.23456789',
        2100000000000000: '21000000',
      };

      for (final MapEntry(key: zatoshi, value: expected) in vectors.entries) {
        expect(
          formatReviewZecAmount(zatoshi),
          expected,
          reason: '$zatoshi zat',
        );
      }
    });

    test(
      'rejects negative input instead of presenting a signed review amount',
      () {
        expect(() => formatReviewZecAmount(-1), throwsArgumentError);
      },
    );
  });

  group('compactReviewAddress', () {
    test('trims and preserves addresses through eighteen characters', () {
      expect(compactReviewAddress('  abc123  '), 'abc123');
      expect(compactReviewAddress('123456789012345678'), '123456789012345678');
    });

    test(
      'uses the shared seven-character compact presentation above eighteen',
      () {
        expect(
          compactReviewAddress('  1234567890123456789  '),
          '1234567…3456789',
        );
        expect(
          compactReviewAddress('u1abcdef0123456789uvwxyz'),
          'u1abcde…9uvwxyz',
        );
      },
    );
  });
}
