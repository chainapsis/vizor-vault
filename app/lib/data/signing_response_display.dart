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
    required TransactionReview review,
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
      const keys = {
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
      final account = (review.fields['account_commitment'] as List)
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      if (source is! Map<String, dynamic> ||
          source.length != keys.length ||
          !source.keys.every(keys.contains) ||
          source['ok'] != true ||
          source['kind'] != 'signingResponse' ||
          source['protocolVersion'] is! int ||
          source['protocolVersion'] != 1 ||
          !isPrivateOperationId(source['requestId']) ||
          source['accountCommitment'] != account ||
          source['requestDigest'] != review.requestDigest ||
          source['reviewHash'] != review.reviewHash ||
          source['effectHash'] != review.effectHash) {
        throw const NativeFailure('invalid_response_display');
      }
      final rawFrames = source['frames'];
      if (rawFrames is! List || rawFrames.isEmpty || rawFrames.length > 6) {
        throw const NativeFailure('invalid_response_display');
      }
      for (final value in rawFrames) {
        frames.add(QrFrame.fromNative(value));
      }
      return SigningResponseDisplay._(
        source['requestId'] as String,
        List.unmodifiable(frames),
      );
    } catch (_) {
      for (final frame in frames) {
        frame.close();
      }
      throw const NativeFailure('invalid_response_display');
    } finally {
      owned.fillRange(0, owned.length, 0);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final frame in frames) {
      frame.close();
    }
  }
}
