import 'dart:convert';
import 'dart:io';

/// The required Rust checks compare these files byte-for-byte to the live producers.
Map<String, dynamic> independentAdapterCorpus(String name) {
  final file = File('../fixtures/hash-domains-v1/adapter-contracts/$name');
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

/// Fresh public payment facts for display tests that do not need the envelope.
Map<String, dynamic> firstPaymentMember(String name) {
  final review = independentReviewCapture(name);
  final members = review['content']['members'] as List;
  return members.first['review'] as Map<String, dynamic>;
}

/// Unmodified payment envelope from the public Rust signing fixture.
Map<String, dynamic> coinRoundCapture(String name) => jsonDecode(
  File('../fixtures/hash-domains-v1/adapter-contracts/coin-$name.json')
      .readAsStringSync(),
) as Map<String, dynamic>;
