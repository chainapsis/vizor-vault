import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:seal/data/camera_service.dart';
import 'package:seal/data/review_scan_service.dart';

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
  final cancellations = <String>[];
  final acknowledgements = <String>[];
  Future<ReviewScanSession> Function(String)? onStart;
  Future<void> Function(String)? onCancel;
  Future<void> Function(String)? onAcknowledge;
  @override
  Stream<String> get privacyRevocations => privacy.stream;
  @override
  Future<ReviewScanSession> start(String id) async {
    starts.add(id);
    return onStart == null ? session(id, starts.length) : await onStart!(id);
  }

  static ReviewScanSession session(String id, int ordinal) =>
      ReviewScanSession.fromReply({
        'version': 1,
        'id': id,
        'handle': ordinal.toRadixString(16).padLeft(64, '0'),
      }, id);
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
