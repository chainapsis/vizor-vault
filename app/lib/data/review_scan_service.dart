import 'package:flutter/services.dart';

import 'native_service.dart';
import 'custody_fault.dart';
import 'privacy_events.dart';
import 'review.dart';
import 'signing_response_display.dart';

class ReviewScanSession {
  const ReviewScanSession._(this.id, this.handle);
  final String id;
  final String handle;

  factory ReviewScanSession.fromReply(Map<String, dynamic>? value, String id) {
    if (!isPrivateOperationId(id) ||
        value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'handle'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        !isPrivateOperationId(value['handle'])) {
      throw const NativeFailure('invalid_scan_session');
    }
    return ReviewScanSession._(id, value['handle'] as String);
  }
}

abstract interface class ReviewScanService {
  Stream<String> get privacyRevocations;
  Future<ReviewScanSession> start(String id);
  Future<SigningResponseDisplay> approve(String id, TransactionReview review);
  Future<void> cancel(String id);
  Future<void> acknowledgeHidden(String id);
}

class PlatformReviewScanService implements ReviewScanService {
  PlatformReviewScanService() : _privacy = PlatformPrivacyEvents.instance;
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final PlatformPrivacyEvents _privacy;

  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.reviewScan);

  @override
  Future<ReviewScanSession> start(String id) async {
    try {
      if (!isPrivateOperationId(id)) {
        throw const NativeFailure('invalid_scan_session');
      }
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'startVaultReviewScan',
        {'version': 1, 'id': id},
      );
      return ReviewScanSession.fromReply(value, id);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (failure) {
      throw _stable(failure.code);
    } catch (_) {
      throw const NativeFailure('scan_unavailable');
    }
  }

  @override
  Future<SigningResponseDisplay> approve(
    String id,
    TransactionReview review,
  ) async {
    try {
      if (!isPrivateOperationId(id)) {
        throw const NativeFailure('invalid_scan_session');
      }
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'approveVaultReview',
        {
          'version': 1,
          'id': id,
          'handle': review.handle,
          'requestDigest': review.requestDigest,
          'reviewHash': review.reviewHash,
          'effectHash': review.effectHash,
        },
      );
      return SigningResponseDisplay.fromReply(value, id: id, review: review);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (failure) {
      throw _stable(failure.code);
    } catch (_) {
      throw const NativeFailure('signing_unavailable');
    }
  }

  @override
  Future<void> cancel(String id) =>
      _close('cancelVaultReviewScan', id, const {'revoked', 'absent'});

  @override
  Future<void> acknowledgeHidden(String id) => _close(
    'acknowledgeVaultReviewScanHidden',
    id,
    const {'closed', 'absent'},
  );

  Future<void> _close(String method, String id, Set<String> statuses) async {
    try {
      if (!isPrivateOperationId(id)) throw const NativeFailure('scan_cleanup');
      final value = await _channel.invokeMapMethod<String, dynamic>(method, {
        'version': 1,
        'id': id,
      });
      if (value == null ||
          value.length != 2 ||
          !value.keys.every(const {'version', 'status'}.contains) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          !statuses.contains(value['status'])) {
        throw const NativeFailure('scan_cleanup');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (failure) {
      throw _stable(failure.code);
    } catch (_) {
      throw const NativeFailure('scan_cleanup');
    }
  }

  static NativeFailure _stable(String code) =>
      CustodyFault.fromCode(code) ??
      NativeFailure(
        const {
              'vault_inactive',
              'vault_busy',
              'vault_expired',
              'vault_denied',
              'vault_cancelled',
              'vault_unavailable',
              'vault_camera_permission',
              'vault_storage',
              'vault_native',
            }.contains(code)
            ? code
            : 'scan_unavailable',
      );
}
