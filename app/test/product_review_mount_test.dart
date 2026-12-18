import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A review or its dock built by a test can show a layout the product never
/// does. Tests reach both through `pumpProductReview`.
Iterable<String> directMounts(String path, String source) => [
  for (final (index, line) in source.split('\n').indexed)
    if (RegExp(r'(?<![\w<])(SigningIntentReview|ReviewApprovalDock)(\.new)?\(')
        .hasMatch(line.split('//').first))
      '$path:${index + 1}',
];

void main() {
  test('the mount check finds a hand-built review and dock', () {
    expect(
      directMounts(
        'sample.dart',
        'child: SigningIntentReview(\n'
            'bottom: ReviewApprovalDock(\n'
            'find.byType(ReviewApprovalDock)\n'
            'tester.widget<SigningIntentReview>(finder)\n',
      ),
      ['sample.dart:1', 'sample.dart:2'],
    );
  });

  test('no test mounts a review or its dock directly', () {
    final found = [
      for (final file in Directory(
        'test',
      ).listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') &&
            !file.path.endsWith('product_review_mount_test.dart'))
          ...directMounts(file.path, file.readAsStringSync()),
    ];
    expect(found, isEmpty, reason: 'Use pumpProductReview instead');
  });
}
