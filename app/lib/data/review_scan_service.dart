import 'package:flutter/services.dart';

import 'native_service.dart';
import 'custody_fault.dart';
import 'privacy_events.dart';
import 'review.dart';
import 'signing_response_display.dart';

enum ReviewScanProfile {
  ordinary('ordinary_v1'),
  multipleRecipientV1('multiple_recipient_v1'),
  mixedPoolV1('mixed_pool_v1'),
  linkedTexV1('linked_tex_v1'),
  independentTransactionBatchV1('independent_transaction_batch_v1');

  const ReviewScanProfile(this.wireName);
  final String wireName;

  static ReviewScanProfile? fromWire(Object? value) => switch (value) {
    'ordinary_v1' => ordinary,
    'multiple_recipient_v1' => multipleRecipientV1,
    'mixed_pool_v1' => mixedPoolV1,
    'linked_tex_v1' => linkedTexV1,
    'independent_transaction_batch_v1' => independentTransactionBatchV1,
    _ => null,
  };
}

class ReviewScanSession {
  const ReviewScanSession._(this.id, this.handle, this.profile);
  final String id;
  final String handle;
  final ReviewScanProfile profile;

  factory ReviewScanSession.fromReply(
    Map<String, dynamic>? value,
    String id,
    ReviewScanProfile profile,
  ) {
    final expectedKeys = profile == ReviewScanProfile.ordinary
        ? const {'version', 'id', 'handle'}
        : const {'version', 'id', 'handle', 'profile'};
    if (!isPrivateOperationId(id) ||
        value == null ||
        value.length != expectedKeys.length ||
        !value.keys.every(expectedKeys.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        (profile != ReviewScanProfile.ordinary &&
            ReviewScanProfile.fromWire(value['profile']) != profile) ||
        !isPrivateOperationId(value['handle'])) {
      throw const NativeFailure('invalid_scan_session');
    }
    return ReviewScanSession._(id, value['handle'] as String, profile);
  }
}

abstract interface class ReviewScanService {
  Stream<String> get privacyRevocations;
  Future<ReviewScanSession> start(
    String id, [
    ReviewScanProfile profile = ReviewScanProfile.ordinary,
  ]);
  Future<SigningResponseDisplay> approve(String id, ReviewedOperation review);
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
  Future<ReviewScanSession> start(
    String id, [
    ReviewScanProfile profile = ReviewScanProfile.ordinary,
  ]) async {
    try {
      if (!isPrivateOperationId(id)) {
        throw const NativeFailure('invalid_scan_session');
      }
      final value = await _channel.invokeMapMethod<String, dynamic>(
        switch (profile) {
          ReviewScanProfile.ordinary => 'startVaultReviewScan',
          ReviewScanProfile.multipleRecipientV1 =>
            'startVaultMultipleRecipientReviewScan',
          ReviewScanProfile.mixedPoolV1 => 'startVaultMixedPoolReviewScan',
          ReviewScanProfile.linkedTexV1 => 'startVaultLinkedTexReviewScan',
          ReviewScanProfile.independentTransactionBatchV1 =>
            'startVaultIndependentTransactionBatchReviewScan',
        },
        {'version': 1, 'id': id},
      );
      return ReviewScanSession.fromReply(value, id, profile);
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
    ReviewedOperation review,
  ) async {
    try {
      if (!isPrivateOperationId(id)) {
        throw const NativeFailure('invalid_scan_session');
      }
      final (method, arguments) = switch (review) {
        LinkedTexReview review => (
          'approveVaultLinkedTexReview',
          <String, dynamic>{
            'version': 1,
            'id': id,
            'handle': review.handle,
            'profile': LinkedTexReview.profileName,
            'linkedDigest': review.linkedDigest,
            'reviewHash': review.reviewHash,
          },
        ),
        MixedPoolReview review => (
          'approveVaultMixedPoolReview',
          <String, dynamic>{
            'version': 1,
            'id': id,
            'handle': review.handle,
            'profile': MixedPoolReview.profileName,
            'requestDigest': review.requestDigest,
            'reviewHash': review.reviewHash,
            'effectHash': review.effectHash,
          },
        ),
        TransactionReview review => (
          'approveVaultReview',
          <String, dynamic>{
            'version': 1,
            'id': id,
            'handle': review.handle,
            'requestDigest': review.requestDigest,
            'reviewHash': review.reviewHash,
            'effectHash': review.effectHash,
          },
        ),
        IndependentBatchReview review => (
          'approveVaultIndependentTransactionBatchReview',
          <String, dynamic>{
            'version': 1,
            'id': id,
            'handle': review.handle,
            'profile': IndependentBatchReview.profileName,
            'batchDigest': review.batchDigest,
            'reviewHash': review.reviewHash,
          },
        ),
      };
      final value = await _channel.invokeMapMethod<String, dynamic>(
        method,
        arguments,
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
