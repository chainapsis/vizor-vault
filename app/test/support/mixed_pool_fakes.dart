import 'dart:convert';
import 'dart:io';

// Public core-derived data in a test envelope; the handle is a test identity.
Map<String, dynamic> mixedPoolReviewFixture([String? handle]) {
  final directory = '../fixtures/native-vault-mixed-pool';
  final manifest = jsonDecode(
    File('$directory/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final bindings = manifest['bindings'] as Map<String, dynamic>;
  return {
    'ok': true,
    'profile': 'mixed_pool_v1',
    'handle': handle ?? 'b' * 64,
    'reviewHash': bindings['review_hash'],
    'requestDigest': bindings['request_digest'],
    'effectHash': bindings['effect_hash'],
    'review': jsonDecode(File('$directory/review.json').readAsStringSync()),
  };
}
