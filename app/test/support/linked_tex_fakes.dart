import 'dart:convert';
import 'dart:io';

// Public core-derived data; the scan handle is a synthetic test identity.
Map<String, dynamic> linkedTexReviewFixture([String? handle]) {
  const directory =
      '../crates/haze-mobile/test-fixtures/linked-tex-native-vault';
  final manifest =
      jsonDecode(File('$directory/manifest.json').readAsStringSync()) as Map;
  return {
    'ok': true,
    'profile': 'linked_tex_v1',
    'handle': handle ?? 'b' * 64,
    'linkedDigest': manifest['bindings']['linked_digest'],
    'reviewHash': manifest['bindings']['review_hash'],
    'review': jsonDecode(File('$directory/review.json').readAsStringSync()),
  };
}
