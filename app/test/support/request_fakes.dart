import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:seal/data/camera_service.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/data/review.dart';
import 'package:seal/data/signing_response_display.dart';

class RequestCamera implements CameraService {
  int permissions = 0;
  Future<bool> Function()? onPermission;
  @override
  Future<bool> requestPermission() async {
    permissions++;
    return onPermission == null ? true : await onPermission!();
  }
}

class RecordingReviewScanService implements ReviewScanService {
  final privacy = StreamController<String>.broadcast(sync: true);
  final starts = <String>[];
  final startProfiles = <ReviewScanProfile>[];
  final cancellations = <String>[];
  final acknowledgements = <String>[];
  final approvals = <String>[];
  Future<SigningResponseDisplay> Function(String, TransactionReview)? onApprove;
  Future<ReviewScanSession> Function(String)? onStart;
  Future<void> Function(String)? onCancel;
  Future<void> Function(String)? onAcknowledge;
  @override
  Stream<String> get privacyRevocations => privacy.stream;
  @override
  Future<SigningResponseDisplay> approve(
    String id,
    TransactionReview review,
  ) async {
    approvals.add(id);
    return onApprove == null
        ? responseDisplayFixture(id, review)
        : await onApprove!(id, review);
  }

  @override
  Future<ReviewScanSession> start(
    String id, [
    ReviewScanProfile profile = ReviewScanProfile.ordinary,
  ]) async {
    starts.add(id);
    startProfiles.add(profile);
    return onStart == null
        ? session(id, starts.length, profile: profile)
        : await onStart!(id);
  }

  static ReviewScanSession session(
    String id,
    int ordinal, {
    ReviewScanProfile profile = ReviewScanProfile.ordinary,
  }) => ReviewScanSession.fromReply(
    {
      'version': 1,
      'id': id,
      'handle': ordinal.toRadixString(16).padLeft(64, '0'),
      if (profile == ReviewScanProfile.multipleRecipientV1)
        'profile': profile.wireName,
    },
    id,
    profile,
  );
  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call(id);
  }

  @override
  Future<void> acknowledgeHidden(String id) async {
    acknowledgements.add(id);
    await onAcknowledge?.call(id);
  }
}

Map<String, dynamic> responseDisplayFields(TransactionReview review) => {
  'ok': true,
  'kind': 'signingResponse',
  'protocolVersion': 1,
  'requestId': 'a' * 64,
  'accountCommitment': (review.fields['account_commitment'] as List)
      .cast<int>()
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join(),
  'requestDigest': review.requestDigest,
  'reviewHash': review.reviewHash,
  'effectHash': review.effectHash,
  'frames': (jsonDecode(
    File('../fixtures/native-vault/response-display.json').readAsStringSync(),
  ) as Map<String, dynamic>)['frames'],
};

SigningResponseDisplay responseDisplayFixture(
  String id,
  TransactionReview review,
) => SigningResponseDisplay.fromReply(
  {
    'version': 1,
    'id': id,
    'display': Uint8List.fromList(
      utf8.encode(jsonEncode(responseDisplayFields(review))),
    ),
  },
  id: id,
  review: review,
);

Map<String, dynamic> requestReviewFixture(String handle) {
  final manifest = jsonDecode(
    File('../fixtures/native-vault/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return {
    'ok': true,
    'handle': handle,
    'review': jsonDecode(
      File('../fixtures/native-vault/review.json').readAsStringSync(),
    ),
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}
