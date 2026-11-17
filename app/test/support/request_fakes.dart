import 'dart:convert';
import 'dart:io';

import 'package:vault/data/camera_service.dart';
import 'package:vault/data/signer_network.dart';

class RequestCamera implements CameraService {
  int permissions = 0;
  Future<bool> Function()? onPermission;
  @override
  Future<bool> requestPermission() async {
    permissions++;
    return onPermission == null ? true : await onPermission!();
  }
}

Map<String, dynamic> requestReviewFixture(String handle) {
  final manifest = jsonDecode(
    File('../fixtures/native-vault/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final review = jsonDecode(
    File('../fixtures/native-vault/native-review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  review['network'] = kSignerNetwork;
  return {
    'ok': true,
    'lifetime': {'kind': 'timed', 'remainingMs': 120000},
    'handle': handle,
    'review': review,
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}
