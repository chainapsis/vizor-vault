import 'dart:convert';
import 'dart:io';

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
