import 'dart:convert';
import 'dart:io';

const _captureHashes = {
  'ordinary-send-review.json':
      'b020a575d8a7570980a894667bb6e48a7dd5dd7fd10c27167b75761983557784',
  'batch-review.json':
      '0e242c609e7b1a35793cc1a21296d1c0ca9c177b35c1cbb66dae2060f2bdfe14',
  'voting-review.json':
      'eb8f19155d1ad4495e47e10d59f5510f888ab47372d1587cabf59f294f6c9bcb',
  'pq-review.json':
      'da3bc291e736920b373cd3e4e9c34c11ca0c780b258accb8776df515724c8fcf',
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
