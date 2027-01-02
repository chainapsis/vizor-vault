import 'dart:convert';

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'device.dart';
import 'pin.dart';
import 'scan.dart';

/// The same controller and immutable binding as the mobile app. Capture is
/// drained before the native review, and approval requires a rendered review.
final class DesktopSigning implements SigningRoundClient {
  DesktopSigning(this.device, this.scan, this.credentials);
  final Device device;
  final DesktopScan scan;
  final DesktopCredentials credentials;
  SharedSpendScanSession? _session;
  SharedRoundReviewReady? _review;
  SharedSpendResponse? _response;
  bool _finishing = false;
  bool _closing = false;

  void _check(bool valid) {
    if (!valid || _closing || device.closed) {
      throw const NativeFailure('inactive');
    }
  }

  @override
  void prepareAdoptedSession(SharedSpendScanSession session) {
    _check(identical(session, scan.selection?.session) && _session == null);
    _session = session;
  }

  @override
  Future<SharedRoundScanOutcome> acknowledgeRoundScanHidden(
    String owner,
    String handle,
  ) async {
    _check(
      _session?.id == owner && _session?.handle == handle && _review == null,
    );
    final scanned = await scan.review(owner, handle);
    _check(_session?.id == owner && _session?.handle == handle);
    final binding = scanned['binding'];
    if (scanned['event'] != 'reviewed' || !isPrivateOperationId(binding)) {
      throw const DeviceFailure();
    }
    final raw = jsonDecode(scanned['review_json'] as String);
    final ready = SharedRoundReviewReady.fromNativeReply({
      'version': 1,
      'id': owner,
      'ownerId': owner,
      'outcome': 'reviewed',
      'phase': 'reviewing',
      'reviewId': newPrivateOperationId(),
      'binding': binding,
      'review': raw,
    }, owner);
    if (ready.network != SpendNetwork.testnet ||
        ready.accountCommitmentHex != device.commitment ||
        raw['purpose'] != scanned['purpose']) {
      throw const DeviceFailure();
    }
    _review = ready;
    return SharedRoundReviewed(ready);
  }

  @override
  Future<SharedSpendResponse> finish(
    String id,
    SharedRequestBinding binding,
  ) async {
    final review = _review;
    _check(
      id == _session?.id &&
          review != null &&
          identical(binding, review.binding) &&
          scan.presented &&
          !_finishing &&
          _response == null,
    );
    _finishing = true;
    try {
      await device.beginSigning(review!.binding.reviewHash);
      _check(identical(_review, review) && scan.presented);
      final receipt = await credentials.request(
        CredentialFlow.signing,
        device.sign,
        id: id,
      );
      _check(identical(_review, review) && scan.presented);
      return _admit(receipt);
    } finally {
      _finishing = false;
    }
  }

  SharedSpendResponse _admit(Reply receipt) {
    _check(receipt['event'] == 'response_ready');
    final response = SharedSpendResponse.fromNativeReply(_session!.id, {
      'version': 1,
      'id': _session!.id,
      'displayId': newPrivateOperationId(),
      'phase': 'response',
      'canonicalBytes': receipt['canonical_bytes'],
      'frameCount': receipt['frame_count'],
      'coarserFrameCounts': receipt['coarser'],
      'repairFrameCount': receipt['repair'],
    });
    _check(response.matchesProjection(_review!.review));
    return _response = response;
  }

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) async {
    final count = response.countForSlot(index);
    _check(
      id == _session?.id && identical(_response, response) && count != null,
    );
    final coarse = index >= response.primarySlots;
    final slot = coarse ? index - response.primarySlots : index;
    final frame = await device.matrix(coarse ? 1 : 0, slot, index);
    try {
      _check(identical(_response, response));
      return SharedSpendResponseFrame.fromNativeReply(response, index, {
        'version': 1,
        'id': id,
        'displayId': response.displayId,
        'index': index,
        'count': count,
        'size': frame.side,
        'modules': frame.modules,
      });
    } finally {
      frame.modules.fillRange(0, frame.modules.length, 0);
    }
  }

  @override
  Future<void> concealResponse(String id, String displayId) async {
    _check(id == _session?.id && _response?.displayId == displayId);
  }

  @override
  Future<SharedSpendResponse> redisplayResponse(String id) async {
    _check(id == _session?.id && _response != null);
    return _admit(await device.redisplay());
  }

  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) async {
    if (!identical(_review?.binding, binding)) {
      throw const NativeFailure('inactive');
    }
    await terminate(id);
    return false;
  }

  @override
  Future<void> terminate(String id) async {
    if (_session?.id != id || _closing) return;
    _closing = true;
    try {
      await scan.release(id, discard: _review == null);
      if (device.closed) return;
      if (_finishing) {
        await device.cancel();
      } else if (_response != null) {
        await device.done();
      } else if (_review != null) {
        await device.reject();
      }
    } finally {
      _session = null;
      _review = null;
      _response = null;
      _closing = false;
    }
  }

  @override
  Future<SigningScanCancelOutcome> cancel(String id, {String? handle}) async {
    if (handle != null && _session != null && handle != _session?.handle) {
      throw const NativeFailure('inactive');
    }
    await terminate(id);
    return const SigningScanCancelOutcome(
      status: SigningScanCancelStatus.revoked,
      retained: false,
    );
  }

  // The unified scanner owns all capture, progress and selected-state hints.
  @override
  Stream<SharedSpendEvent> get events => const Stream.empty();

  @override
  Future<SharedSpendScanSession> start(String id) async =>
      throw const NativeFailure('inactive');
}
