import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

const independentNativeReviewPaths = [
  'mixed.json',
  'owned-external.json',
  'owned-transparent.json',
  'payments/external-ironwood.json',
  'payments/owned-transparent.json',
  'payments/transparent-script-hash.json',
  'payments/transparent.json',
  'plain-t-mainnet.json',
  'sapling-consolidation.json',
  'sapling-self.json',
];

const _root = '../fixtures/independent-native-reviews';
const _manifestHash =
    'c527b4237116ab9f6e9ca64a8eee6b0be41458696312e92b9b307eed545623f3';

/// Bytes that matched their pinned checksum in this test process.
final _checkedBytes = <(String, String), Uint8List>{};

/// Hashes a file on its first read. Later reads must return those same bytes, which is
/// the same check without starting another process.
String _pinnedText(String path, String checksum, {int? length}) {
  final file = File(path);
  final checked = _checkedBytes[(path, checksum)];
  if (checked == null) {
    final result = Process.runSync('python3', [
      '-c',
      'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
      file.path,
    ]);
    if (result.exitCode != 0 || (result.stdout as String).trim() != checksum) {
      throw StateError('Independent native review is missing or changed');
    }
  }
  final bytes = file.readAsBytesSync();
  if (checked != null && !listEquals(bytes, checked)) {
    throw StateError('Independent native review is missing or changed');
  }
  if (length != null && bytes.length != length) {
    throw StateError('Independent native review length changed');
  }
  _checkedBytes[(path, checksum)] = bytes;
  return utf8.decode(bytes);
}

/// Public synthetic producer DTOs, without owner, binding or network rewrites.
/// These files are parser/UI inputs, not native admission or funding evidence.
final class IndependentNativeReviewFixture {
  IndependentNativeReviewFixture._(this.path, this.entry, this.source)
    : review = jsonDecode(source) as Map<String, dynamic>,
      _decodedSource = jsonEncode(jsonDecode(source));

  final String path;
  final Map<String, dynamic> entry;
  final String source;
  final Map<String, dynamic> review;
  final String _decodedSource;

  String get ownerId => review['operation_id'] as String;
  String get binding => review['review_binding'] as String;
  String get network => review['network'] as String;

  void verifyUnchanged() {
    if (_pinnedText(
              '$_root/$path',
              entry['sha256'] as String,
              length: entry['bytes'] as int,
            ) !=
            source ||
        jsonEncode(review) != _decodedSource) {
      throw StateError(
        'Independent native review was modified by its consumer',
      );
    }
  }
}

IndependentNativeReviewFixture independentNativeReview(String path) {
  // Full keys distinguish Mainnet TEX from Testnet Sapling owned-transparent.
  if (!independentNativeReviewPaths.contains(path)) {
    throw ArgumentError.value(path, 'path');
  }
  final manifest = jsonDecode(
    _pinnedText('$_root/manifest.json', _manifestHash),
  ) as Map<String, dynamic>;
  final entries = (manifest['reviews'] as List).cast<Map<String, dynamic>>();
  final keys = entries.map((entry) => entry['path']).toSet();
  if (manifest['synthetic_only'] != true ||
      entries.length != independentNativeReviewPaths.length ||
      keys.length != independentNativeReviewPaths.length ||
      !independentNativeReviewPaths.every(keys.contains)) {
    throw StateError('Independent native review manifest changed');
  }
  final entry = entries.singleWhere((entry) => entry['path'] == path);
  final capture = IndependentNativeReviewFixture._(
    path,
    entry,
    _pinnedText(
      '$_root/$path',
      entry['sha256'] as String,
      length: entry['bytes'] as int,
    ),
  );
  for (final field in [
    'schema_version',
    'profile',
    'purpose',
    'network',
    'request_digest',
    'review_binding',
  ]) {
    if (capture.review[field] != entry[field]) {
      throw StateError('Independent native review identity changed');
    }
  }
  capture.verifyUnchanged();
  return capture;
}
