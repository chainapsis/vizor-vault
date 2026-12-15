import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'independent_native_review_fixtures.dart';
import 'shared_spend_fixture_service.dart';

/// Lossless current producer review. Consumers must not rewrite its identity,
/// ownership or opaque outputs. A mutable display projection must clone it.
Map<String, dynamic> currentPaymentRound(String path) {
  final fixture = independentNativeReview(path);
  expect(fixture.review['schema_version'], 1);
  addTearDown(fixture.verifyUnchanged);
  return fixture.review;
}

/// Authors a synthetic current presentation DTO from historical member facts.
/// The old envelope is never accepted or upgraded. This does not establish
/// native admission; current producer/ownership tests use currentPaymentRound.
Map<String, dynamic> syntheticHistoricalPaymentRound(String path) {
  final source = jsonDecode(
    File('../fixtures/app/$path').readAsStringSync(),
  ) as Map<String, dynamic>;
  expect(source['schema_version'], 2);
  final original = jsonEncode(source);
  final member =
      source['content']['members'][0]['review'] as Map<String, dynamic>;
  expect(member['schema_version'], 3);
  final result = signingRoundReviewFixture(
    'ab' * 32,
    jsonDecode(jsonEncode(member)) as Map<String, dynamic>,
  );
  expect(jsonEncode(source), original);
  addTearDown(() => expect(jsonEncode(source), original));
  return result;
}
