import 'dart:convert';
import 'dart:io';

import 'package:vault/data/linked_tex_review.dart';

const linkedTexFixtureHandle =
    'edededededededededededededededededededededededededededededededed';

Map<String, dynamic> linkedTexReviewFields() {
  final fields = jsonDecode(
    File(
      '../crates/vault-mobile/test-fixtures/linked-tex-native-vault/review.json',
    ).readAsStringSync(),
  ) as Map<String, dynamic>;
  fields['recipient_tex_address'] =
      'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00';
  return fields;
}

Map<String, dynamic> linkedTexReviewResult({
  String handle = linkedTexFixtureHandle,
  int remainingMs = 120000,
}) {
  final manifest = jsonDecode(
    File(
      '../crates/vault-mobile/test-fixtures/linked-tex-native-vault/manifest.json',
    ).readAsStringSync(),
  ) as Map<String, dynamic>;
  final bindings = Map<String, dynamic>.from(manifest['bindings'] as Map);
  return {
    'profile': LinkedTexReview.profileName,
    'binding': {
      'profile': LinkedTexReview.profileName,
      'handle': handle,
      'linkedDigest': bindings['linked_digest'],
      'reviewHash': bindings['review_hash'],
    },
    'review': linkedTexReviewFields(),
    'lifetime': {'kind': 'timed', 'remainingMs': remainingMs},
  };
}
