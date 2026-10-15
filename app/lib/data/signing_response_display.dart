import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_service.dart';
import 'privacy_events.dart';
import 'qr_frame.dart';
import 'review.dart';

class SigningResponseDisplay {
  SigningResponseDisplay._(this.requestId, this.frames);
  final String requestId;
  final List<QrFrame> frames;
  bool _closed = false;
  bool get isClosed => _closed;

  factory SigningResponseDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
    required ReviewedOperation review,
  }) {
    final raw = value?['display'];
    if (!isPrivateOperationId(id) ||
        value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'display'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        raw is! Uint8List ||
        raw.isEmpty ||
        raw.length > 96 * 1024) {
      throw const NativeFailure('invalid_response_display');
    }
    final owned = Uint8List.fromList(raw);
    final frames = <QrFrame>[];
    try {
      final source = jsonDecode(utf8.decode(owned));
      const ordinaryKeys = {
        'ok',
        'kind',
        'protocolVersion',
        'requestId',
        'accountCommitment',
        'requestDigest',
        'reviewHash',
        'effectHash',
        'frames',
      };
      const batchKeys = {
        'ok',
        'kind',
        'protocolVersion',
        'profile',
        'batchId',
        'accountCommitment',
        'batchDigest',
        'reviewHash',
        'itemCount',
        'frames',
      };
      const mixedKeys = {...ordinaryKeys, 'profile'};
      const linkedKeys = {
        'ok',
        'kind',
        'protocolVersion',
        'profile',
        'requestId',
        'accountCommitment',
        'texContextCommitment',
        'linkedDigest',
        'reviewHash',
        'frames',
      };
      // The native owner verifies the TEX context against the committed linked
      // request. Dart compares the immutable parent bindings and account.
      final valid = switch (review) {
        LinkedTexReview review =>
          source is Map<String, dynamic> &&
              source.length == linkedKeys.length &&
              source.keys.every(linkedKeys.contains) &&
              source['ok'] == true &&
              source['kind'] == 'linkedTexResponse' &&
              source['protocolVersion'] is int &&
              source['protocolVersion'] == 1 &&
              source['profile'] == LinkedTexReview.profileName &&
              isPrivateOperationId(source['requestId']) &&
              isPrivateOperationId(source['texContextCommitment']) &&
              source['accountCommitment'] == review.accountCommitmentHex &&
              source['linkedDigest'] == review.linkedDigest &&
              source['reviewHash'] == review.reviewHash,
        MixedPoolReview review =>
          source is Map<String, dynamic> &&
              source.length == mixedKeys.length &&
              source.keys.every(mixedKeys.contains) &&
              source['ok'] == true &&
              source['kind'] == 'signingResponse' &&
              source['protocolVersion'] is int &&
              source['protocolVersion'] == 1 &&
              source['profile'] == MixedPoolReview.profileName &&
              isPrivateOperationId(source['requestId']) &&
              source['accountCommitment'] == review.accountCommitmentHex &&
              source['requestDigest'] == review.requestDigest &&
              source['reviewHash'] == review.reviewHash &&
              source['effectHash'] == review.effectHash,
        TransactionReview review =>
          source is Map<String, dynamic> &&
              source.length == ordinaryKeys.length &&
              source.keys.every(ordinaryKeys.contains) &&
              source['ok'] == true &&
              source['kind'] == 'signingResponse' &&
              source['protocolVersion'] is int &&
              source['protocolVersion'] == 1 &&
              isPrivateOperationId(source['requestId']) &&
              source['accountCommitment'] ==
                  _accountCommitment(review.fields) &&
              source['requestDigest'] == review.requestDigest &&
              source['reviewHash'] == review.reviewHash &&
              source['effectHash'] == review.effectHash,
        IndependentBatchReview review =>
          source is Map<String, dynamic> &&
              source.length == batchKeys.length &&
              source.keys.every(batchKeys.contains) &&
              source['ok'] == true &&
              source['kind'] == 'independentBatchResponse' &&
              source['protocolVersion'] is int &&
              source['protocolVersion'] == 1 &&
              source['profile'] == IndependentBatchReview.profileName &&
              source['batchId'] == review.batchIdHex &&
              source['accountCommitment'] == review.accountCommitmentHex &&
              source['batchDigest'] == review.batchDigest &&
              source['reviewHash'] == review.reviewHash &&
              source['itemCount'] is int &&
              source['itemCount'] == review.items.length,
      };
      if (!valid) {
        throw const NativeFailure('invalid_response_display');
      }
      final rawFrames = source['frames'];
      if (rawFrames is! List || rawFrames.isEmpty || rawFrames.length > 6) {
        throw const NativeFailure('invalid_response_display');
      }
      for (final value in rawFrames) {
        frames.add(QrFrame.fromNative(value));
      }
      return SigningResponseDisplay._(switch (review) {
        LinkedTexReview() => source['requestId'] as String,
        MixedPoolReview() => source['requestId'] as String,
        TransactionReview() => source['requestId'] as String,
        IndependentBatchReview() => source['batchId'] as String,
      }, List.unmodifiable(frames));
    } catch (_) {
      for (final frame in frames) {
        frame.close();
      }
      throw const NativeFailure('invalid_response_display');
    } finally {
      owned.fillRange(0, owned.length, 0);
    }
  }

  static String _accountCommitment(Map<String, dynamic> fields) =>
      (fields['account_commitment'] as List)
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();

  void close() {
    if (_closed) return;
    _closed = true;
    for (final frame in frames) {
      frame.close();
    }
  }
}
