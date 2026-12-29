import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';

import 'device.dart';

/// The simulator adopts only complete, native-verified rounds. Desktop IDs
/// correlate Flutter presentations. The native review lease never leaves Rust.
class DesktopRound implements SigningRoundClient, QrPresentationClient {
  static const _window = MethodChannel('vault.simulator/request');
  DesktopRound(this.device, Reply scanned, this.prompt) {
    final binding = scanned['binding'];
    if (scanned['event'] != 'reviewed' || !isPrivateOperationId(binding)) {
      throw const DeviceFailure();
    }
    final raw = jsonDecode(scanned['review_json'] as String);
    ready = SharedRoundReviewReady.fromNativeReply({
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
  }

  final Device device;
  final Future<Reply?> Function(SharedRoundReviewReady) prompt;
  final owner = newPrivateOperationId();
  final handle = newPrivateOperationId();
  late final SharedRoundReviewReady ready;
  SharedSpendResponse? _response;
  bool _adopted = false;
  bool _presented = false;
  bool _retired = false;
  bool _finishing = false;

  void _check(bool valid) {
    if (!valid || _retired || device.closed) {
      throw const NativeFailure('inactive');
    }
  }

  void adopt(SharedRequestController controller, int expected) {
    final session = SharedSpendScanSession.fromUnifiedReply({
      'version': 1,
      'id': owner,
      'handle': handle,
      'phase': 'scanning',
      'replacementCandidate': false,
      'signingRound': true,
    }, owner);
    final adoption = controller.prepareUnifiedSelection(
      session,
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': expected,
        'expectedFragments': expected,
      }),
      confirmPresentation: () async {
        _presented = !_retired && identical(controller.review, ready);
      },
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
  }

  @override
  void prepareAdoptedSession(SharedSpendScanSession session) {
    _check(!_adopted && session.id == owner && session.handle == handle);
    _adopted = true;
  }

  @override
  Future<SharedRoundScanOutcome> acknowledgeRoundScanHidden(
    String id,
    String handle,
  ) async {
    _check(_adopted && id == owner && this.handle == handle);
    return SharedRoundReviewed(ready);
  }

  @override
  Future<SharedSpendResponse> finish(
    String id,
    SharedRequestBinding binding,
  ) async {
    _check(
      id == owner &&
          identical(binding, ready.binding) &&
          _presented &&
          !_finishing &&
          _response == null,
    );
    _finishing = true;
    try {
      final receipt = await prompt(ready);
      if (receipt == null) throw const NativeFailure('cancelled');
      _check(id == owner && identical(binding, ready.binding));
      return _admit(receipt);
    } finally {
      _finishing = false;
    }
  }

  SharedSpendResponse _admit(Reply receipt) {
    _check(receipt['event'] == 'response_ready');
    final response = SharedSpendResponse.fromNativeReply(owner, {
      'version': 1,
      'id': owner,
      'displayId': newPrivateOperationId(),
      'phase': 'response',
      'frameCount': receipt['frame_count'],
      'coarserFrameCounts': receipt['coarser'],
      'repairFrameCount': receipt['repair'],
    });
    _check(response.frameCount == ready.review.projectedResponseFragments);
    return _response = response;
  }

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) async {
    final count = response.countForSlot(index);
    _check(id == owner && identical(_response, response) && count != null);
    final coarse = index >= response.primarySlots;
    final slot = coarse ? index - response.primarySlots : index;
    final frame = await device.matrix(coarse ? 1 : 0, slot, index);
    try {
      _check(identical(_response, response));
      return SharedSpendResponseFrame.fromNativeReply(response, index, {
        'version': 1,
        'id': owner,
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
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    _check(_response?.displayId == id);
    await _window.invokeMethod<void>('begin', id);
  }

  @override
  Future<void> end(String id) async {
    await _window.invokeMethod<void>('end', id);
  }

  @override
  Future<void> concealResponse(String id, String displayId) async {
    _check(id == owner && _response?.displayId == displayId);
  }

  @override
  Future<SharedSpendResponse> redisplayResponse(String id) async {
    _check(id == owner && _response != null);
    return _admit(await device.redisplay());
  }

  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) async {
    if (!identical(ready.binding, binding)) {
      throw const NativeFailure('inactive');
    }
    await terminate(id);
    return false;
  }

  @override
  Future<void> terminate(String id) async {
    if (owner != id) throw const NativeFailure('inactive');
    if (_retired) return;
    _retired = true;
    if (device.closed) return;
    if (_finishing) {
      await device.cancel();
    } else if (_response != null) {
      await device.done();
    } else {
      await device.reject();
    }
  }

  @override
  Future<SigningScanCancelOutcome> cancel(String id, {String? handle}) async {
    if (handle != null && handle != this.handle) {
      throw const NativeFailure('inactive');
    }
    await terminate(id);
    return const SigningScanCancelOutcome(
      status: SigningScanCancelStatus.revoked,
      retained: false,
    );
  }

  // There is no independent camera or event stream once the file input has
  // been adopted. Starting another scan requires leaving this screen.
  @override
  Stream<SharedSpendEvent> get events => const Stream.empty();

  @override
  Future<SharedSpendScanSession> start(String id) async =>
      throw const NativeFailure('inactive');
}

class SigningPage extends StatefulWidget {
  const SigningPage({super.key, required this.round, required this.expected});
  final DesktopRound round;
  final int expected;

  @override
  State<SigningPage> createState() => _SigningPageState();
}

class _SigningPageState extends State<SigningPage> {
  late final controller = SharedRequestController(
    widget.round,
    waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
    expectedNetwork: SpendNetwork.testnet,
  );
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    widget.round.adopt(controller, widget.expected);
  }

  Future<void> _exit({bool done = false}) async {
    if (_leaving) return;
    setState(() => _leaving = true);
    if (done) {
      await controller.finishResponsePresentation(completedNormally: true);
    } else {
      await controller.close(terminal: true);
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _exit();
    },
    child: _leaving
        ? const Scaffold()
        : SharedRequestScreen(
            controller: controller,
            presentationService: widget.round,
            walletName: 'Test vault',
            accountAvatar: const AccountAvatarImage(),
            onExit: _exit,
            onResponseDone: () => _exit(done: true),
          ),
  );
}
