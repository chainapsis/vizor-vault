import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';

void main() {
  test('historical mixed fixture keeps provenance and is refused', () {
    const filename = 'signing_round_one_time_mixed_review.json';
    final file = File('../fixtures/app/$filename');
    final source = file.readAsStringSync();
    final provenance = jsonDecode(
      File(
        '../fixtures/app/signing_round_one_time_mixed_review.provenance.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;
    final publication = jsonDecode(
      File('../fixtures/app/wire-compaction-provenance.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final projection = (publication['files'] as List).cast<Map>().singleWhere(
      (entry) => entry['path'] == 'app/test/fixtures/$filename',
    );
    final checksum = Process.runSync('python3', [
      '-c',
      'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
      file.path,
    ]);
    const expected =
        '5f6f1fa128fa942cd4862a815f880188c3bcc07f315052332b192b3574076656';
    expect(checksum.exitCode, 0);
    expect((checksum.stdout as String).trim(), expected);
    expect(provenance['sha256'], expected);
    expect(provenance['source'], 'wire-compaction-provenance.json');
    expect(provenance['publicFixturesOnly'], isTrue);
    expect(publication['publicFixturesOnly'], isTrue);
    expect(publication['factsEdited'], isFalse);
    expect(projection['sha256'], expected);
    expect(projection['bytes'], file.lengthSync());
    final old = jsonDecode(source) as Map<String, dynamic>;
    expect(old['schema_version'], 2);
    expect(
      () => NativeSigningRoundReview.fromNative(
        old,
        expectedBinding: old['review_binding'] as String,
      ),
      throwsFormatException,
    );
    expect(file.readAsStringSync(), source);
  });

  test('historical owned-transparent continuation is refused', () {
    final source = jsonDecode(
      File('../fixtures/app/signing_round_owned_transparent_review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(source['schema_version'], 2);
    expect(
      () => NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      ),
      throwsFormatException,
    );
  });
}
