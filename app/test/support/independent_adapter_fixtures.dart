import 'dart:convert';
import 'dart:io';

const _captureHashes = {
  'ordinary-send-review.json':
      'c1b439e1b3cd388651b1c274d9ded1cd0db8e3423f0e9f17c65dc0381104564b',
  'batch-review.json':
      '6ed45f633165b935096a3bd27f624a6739f8cc09b57a45f80cdc917893ef5dc2',
  'voting-review.json':
      'de8b5faa0f0be7c4e68d053600f502a6557221eb24568c3aae7ee6c1f4339cee',
  'pq-review.json':
      '020a3cc28c6cd83ee085f010d8c643ba98c53b6ec856cb9dec7ff3bfe338b33b',
};

/// Lossless current producer captures. A missing dependency/export is an error;
/// historical review JSON is never upgraded or substituted for these bytes.
Map<String, dynamic> independentAdapterCorpus(String name) {
  final expected = _captureHashes[name];
  if (expected == null) throw ArgumentError.value(name, 'name');
  final file = File('../fixtures/independent-adapter-contracts/$name');
  final checksum = Process.runSync('python3', [
    '-c',
    'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
    file.path,
  ]);
  if (checksum.exitCode != 0 ||
      (checksum.stdout as String).trim() != expected) {
    throw StateError(
      'Current public adapter capture is missing or changed: $name',
    );
  }
  final corpus = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  if (corpus['public_fixture'] != true ||
      (corpus['normalized_fields'] as List).isNotEmpty) {
    throw StateError('Adapter capture provenance changed: $name');
  }
  return corpus;
}

Map<String, dynamic> independentReviewCapture(
  String name, {
  String? family,
  String caseId = 'valid',
}) {
  final corpus = independentAdapterCorpus(name);
  final selected = family == null
      ? corpus
      : (corpus['families'] as List).cast<Map<String, dynamic>>().singleWhere(
          (value) => value['family'] == family,
        );
  return (selected['cases'] as List).cast<Map<String, dynamic>>().singleWhere(
        (value) => value['id'] == caseId,
      )['review']
      as Map<String, dynamic>;
}
