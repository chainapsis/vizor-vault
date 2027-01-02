import 'support/sheet_exit.dart';

import 'package:vizor_vault/core/qr/response_limits.dart';

import 'support/response_schedule.dart';

import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultStatusBlock;

import 'support/packed_qr.dart';
import 'support/synthetic_round_amounts.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/signing/review/tex_payment_route.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';

import 'package:vizor_vault/core/design/widgets/vault_status_title.dart';
import 'package:vizor_vault/core/design/widgets/balanced_text.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/review_format.dart' show formatZat;
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/review_memo.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_result.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/signing/review/review_action_amount.dart';
import 'package:vizor_vault/features/signing/review/review_inline_warnings.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart'
    show ReviewMessageRow;
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/features/scanning/widgets/scan_progress_bar.dart';
import 'package:vizor_vault/core/native/widgets/scan_presentation_commit.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/sapling_payment_display_fixtures.dart';
import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';

import 'package:vizor_vault/core/design/theme/tokens.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/native');
const _codec = StandardMethodCodec();
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';
const _vault2090FinancialCapture = bool.fromEnvironment(
  'VAULT2090_FINANCIAL_CAPTURE',
);

final _review = jsonDecode(
  File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _DeniedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => false;
}

final class _PendingCamera implements CameraPermissionClient {
  final reply = Completer<bool>();
  int requests = 0;
  @override
  Future<bool> requestPermission() {
    requests++;
    return reply.future;
  }
}

final class _CameraPreview {
  String? handle;
  void Function(Map<String, dynamic>)? result;

  Widget build(String handle, void Function(Map<String, dynamic>) result) {
    this.handle = handle;
    this.result = result;
    return const ColoredBox(
      key: ValueKey('shared-camera-preview'),
      color: Colors.black,
    );
  }
}

final class _PresentationService implements QrPresentationClient {
  final beginIds = <String>[];
  final endIds = <String>[];
  Completer<void>? gate;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    beginIds.add(id);
    await gate?.future;
  }

  @override
  Future<void> end(String id) async {
    endIds.add(id);
  }
}

IndependentNativeReviewFixture _boundedSaplingCapture() {
  final capture = independentNativeReview('payments/external-ironwood.json');
  final review = NativeSigningRoundReview.fromNative(
    capture.review,
    expectedBinding: capture.binding,
  );
  expect(review.operationId, capture.ownerId);
  expect(review.requestDigest, capture.review['request_digest']);
  expect(review.reviewBinding, capture.binding);
  expect(review.network.name, capture.network);
  expect(review.network.name, 'testnet');
  expect(review.memberCount, 1);
  expect(review.members.single.ordinal, 0);
  expect(review.projectedResponseBytes, 419);
  expect(review.projectedResponseFragments, 1);
  expect(review.pools.map((pool) => pool.pool.name), [
    'transparent',
    'sapling',
    'orchard',
    'ironwood',
  ]);
  expect(
    review.members.single.review.review.poolBalances.map(
      (pool) => pool.pool.name,
    ),
    ['orchard', 'ironwood', 'transparent', 'sapling'],
  );
  capture.verifyUnchanged();
  addTearDown(() {
    capture.verifyUnchanged();
    independentNativeReview('payments/external-ironwood.json')
        .verifyUnchanged();
  });
  return capture;
}

// Immutable captured-controller adoption, separate from controller.start().
final class _BoundedSaplingCaptureRig {
  _BoundedSaplingCaptureRig(this.capture) {
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) {
        expectSync(id == capture.ownerId, isTrue);
        capture.verifyUnchanged();
        return capture.review;
      },
    );
    service.onScanAcknowledge = (id) async {
      expectSync(id == capture.ownerId, isTrue);
      await verification.future;
    };
    service.transformReply = (method, value) {
      return method == 'terminateSigningOperation'
          ? termination.future.then((_) => value)
          : value;
    };
    controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
  }

  final IndependentNativeReviewFixture capture;
  late final RecordingSharedSpendService service;
  late final SharedRequestController controller;
  final verification = Completer<void>();
  final presentation = Completer<void>();
  final termination = Completer<void>();
  var presentationCalls = 0;
  var disposed = false;

  Future<void> adopt(WidgetTester tester) async {
    service.installChannel();
    final session = SharedSpendScanSession.fromUnifiedReply({
      'version': 1,
      'id': capture.ownerId,
      'handle': sharedSpendFixtureHandle,
      'phase': 'scanning',
      'replacementCandidate': false,
      'signingRound': true,
    }, capture.ownerId);
    final adoption = controller.prepareUnifiedSelection(
      session,
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () {
        presentationCalls++;
        return presentation.future;
      },
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await _pumpFrames(tester, count: 12);
    expect(controller.phase, RequestPhase.verifying);
    expect(controller.review, isNull);
    expect(controller.operationId, capture.ownerId);
    expect(controller.stableScanHandle, sharedSpendFixtureHandle);
    expect(service.roundScanAcknowledgements, [capture.ownerId]);
    expect(service.starts, isEmpty);
  }

  Future<void> dispose(WidgetTester tester) async {
    if (disposed) return;
    if (!verification.isCompleted) verification.complete();
    if (!presentation.isCompleted) presentation.complete();
    if (!termination.isCompleted) termination.complete();
    final releasedGates = Future.wait([
      verification.future,
      presentation.future,
      termination.future,
    ]);
    await _pumpFrames(tester, count: 12);
    await releasedGates;
    if (controller.hasOwner) {
      final closing = controller.close(terminal: true);
      await _pumpFrames(tester, count: 12);
      await closing;
    }
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await service.dispose();
    expect(controller.hasOwner, isFalse);
    expect(service.starts, isEmpty);
    expect(verification.isCompleted, isTrue);
    expect(presentation.isCompleted, isTrue);
    expect(termination.isCompleted, isTrue);
    capture.verifyUnchanged();
    disposed = true;
  }
}

Map<String, dynamic> _nativeMigrationReview([
  String scenario = 'migration-full-precision',
]) {
  Object? nativeValue(Object? value) {
    if (value is List &&
        value.isNotEmpty &&
        value.every((byte) => byte is int)) {
      return value
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (value is List) return value.map(nativeValue).toList();
    if (value is Map) {
      return {
        for (final entry in value.entries)
          switch (entry.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final key => key,
          }: nativeValue(
            entry.value,
          ),
      };
    }
    return value;
  }

  return withSyntheticRoundAmounts({
    for (final entry in spendReviewFields(scenario).entries)
      entry.key: nativeValue(entry.value),
    'scope': {'kind': 'single'},
    'review_hash': _review['review_hash'],
  });
}

const _testnetTex = 'textest1zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg36ky5kh';
const _testnetTransparent = 'tmBGbGFCAGzzZKynp1TD1xVFnmLthXdapG6';

Map<String, dynamic> _sameRoundLinkedTexReview(
  Map<String, dynamic> source, {
  String intermediateRole = 'external_payment',
  String finalRole = 'external_payment',
  bool transparentFunding = false,
}) {
  const intermediateZat = 110000;
  const paymentZat = 100000;
  const feeZat = 10000;
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final content = result['content'] as Map<String, dynamic>;
  final template = (content['members'] as List).single;
  final parent = jsonDecode(jsonEncode(template)) as Map<String, dynamic>;
  final child = jsonDecode(jsonEncode(template)) as Map<String, dynamic>;
  final receiverHex = '76a914${List.filled(20, '11').join()}88ac';

  final parentReview = parent['review'] as Map<String, dynamic>;
  final parentInputs = (parentReview['inputs'] as List)
      .cast<Map<String, dynamic>>();
  parentInputs.singleWhere(
    (input) => input['authorization'] == 'required',
  )['value_zat'] = intermediateZat + feeZat;
  parentInputs.singleWhere(
    (input) => input['authorization'] == 'preauthorized_dummy',
  )['value_zat'] = 0;
  parent
    ..['ordinal'] = 0
    ..['review'] = parentReview;
  parentReview
    ..['transparent_inputs'] = <Object>[]
    ..['outputs'] = [
      {
        'pool': 'transparent',
        'action_index': 0,
        'role': intermediateRole,
        'address_kind': 'transparent',
        'receiver_kind': 'transparent',
        'address': 'tm${List.filled(33, '1').join()}',
        'receiver_hex': receiverHex,
        'amount_zat': intermediateZat,
        'memo_hex': null,
        'memo_kind': 'none',
      },
    ]
    ..['pool_balances'] = [
      for (final pool in const ['orchard', 'ironwood', 'transparent'])
        {
          'pool': pool,
          'input_zat': pool == 'ironwood' ? intermediateZat + feeZat : 0,
          'output_zat': pool == 'transparent' ? intermediateZat : 0,
          'net_zat': switch (pool) {
            'ironwood' => intermediateZat + feeZat,
            'transparent' => -intermediateZat,
            _ => 0,
          },
        },
    ]
    ..['external_payment_zat'] = intermediateRole == 'owned_internal'
        ? 0
        : intermediateZat
    ..['external_debit_zat'] =
        (intermediateRole == 'external_payment' ? intermediateZat : 0) + feeZat
    ..['action_counts'] = [
      {'pool': 'transparent', 'actions': 1},
      {'pool': 'orchard', 'actions': 0},
      {'pool': 'ironwood', 'actions': 2},
    ];
  (parentReview['resource_usage'] as Map<String, dynamic>)['total_actions'] = 3;

  final childReview = child['review'] as Map<String, dynamic>;
  child
    ..['ordinal'] = 1
    ..['review'] = childReview;
  childReview
    ..['inputs'] = <Object>[]
    ..['transparent_inputs'] = [
      {
        'action_index': 0,
        'prevout_txid': '12' * 32,
        'prevout_index': 0,
        'value_zat': intermediateZat,
        'pubkey': '02${List.filled(32, '13').join()}',
        'scope': 'internal',
        'child_index': 0,
        'sighash_type': 1,
        'sighash': '14' * 32,
      },
    ]
    ..['outputs'] = [
      {
        'pool': 'transparent',
        'action_index': 0,
        'role': finalRole,
        'address_kind': 'tex',
        'receiver_kind': 'transparent',
        'address': _testnetTex,
        'receiver_hex': receiverHex,
        'amount_zat': paymentZat,
        'memo_hex': null,
        'memo_kind': 'none',
      },
    ]
    ..['pool_balances'] = [
      for (final pool in const ['orchard', 'ironwood', 'transparent'])
        {
          'pool': pool,
          'input_zat': pool == 'transparent' ? intermediateZat : 0,
          'output_zat': pool == 'transparent' ? paymentZat : 0,
          'net_zat': pool == 'transparent' ? feeZat : 0,
        },
    ]
    ..['external_payment_zat'] = finalRole == 'owned_internal' ? 0 : paymentZat
    ..['external_debit_zat'] =
        (finalRole == 'external_payment' ? paymentZat : 0) + feeZat
    ..['required_signatures'] = [
      {'pool': 'transparent', 'action_index': 0},
    ]
    ..['action_counts'] = [
      {'pool': 'transparent', 'actions': 1},
      {'pool': 'orchard', 'actions': 0},
      {'pool': 'ironwood', 'actions': 0},
    ];
  final childResources = childReview['resource_usage'] as Map<String, dynamic>;
  childResources
    ..['total_actions'] = 1
    ..['required_signatures'] = 1;

  final finalIsExternal = finalRole == 'external_payment';
  result['member_count'] = 2;
  content
    ..['presentation'] = {
      'action': finalRole == 'owned_internal' ? 'move' : 'tex_payment',
      'headline_zat': paymentZat,
      'recipient_count': finalRole == 'owned_internal' ? 0 : 1,
    }
    ..['fee_zat'] = feeZat * 2
    ..['total_leaving_zat'] = (finalIsExternal ? paymentZat : 0) + feeZat * 2
    ..['pools'] = [
      {
        'pool': 'transparent',
        'input_zat': intermediateZat,
        'owned_output_zat':
            intermediateZat + (finalIsExternal ? 0 : paymentZat),
        'external_output_zat': finalIsExternal ? paymentZat : 0,
        'net_zat': (finalIsExternal ? 0 : -paymentZat).toString(),
      },
      {
        'pool': 'orchard',
        'input_zat': 0,
        'owned_output_zat': 0,
        'external_output_zat': 0,
        'net_zat': '0',
      },
      {
        'pool': 'ironwood',
        'input_zat': intermediateZat + feeZat,
        'owned_output_zat': 0,
        'external_output_zat': 0,
        'net_zat': '${intermediateZat + feeZat}',
      },
    ]
    ..['verified_intermediates'] = [
      {
        'parent_ordinal': 0,
        'pool': 'transparent',
        'action_index': 0,
        'value_zat': intermediateZat,
      },
    ]
    ..['members'] = [parent, child];
  if (transparentFunding) {
    // Give the transfer the same one-input transparent shape as the payment.
    final funding = jsonDecode(jsonEncode(childReview)) as Map<String, dynamic>;
    funding['transparent_inputs'][0]
      ..['scope'] = 'external'
      ..['value_zat'] = intermediateZat + feeZat;
    for (final balance in funding['pool_balances'] as List) {
      if (balance['pool'] == 'transparent') {
        balance['input_zat'] = intermediateZat + feeZat;
        balance['output_zat'] = intermediateZat;
      }
    }
    for (final key in [
      'outputs',
      'external_payment_zat',
      'external_debit_zat',
    ]) {
      funding[key] = parentReview[key];
    }
    parent['review'] = funding;
    for (final pool in content['pools'] as List) {
      pool['input_zat'] = pool['pool'] == 'transparent'
          ? 2 * intermediateZat + feeZat
          : 0;
      pool['net_zat'] = '${pool['input_zat'] - pool['owned_output_zat']}';
    }
  }
  return withSyntheticRoundAmounts(result);
}

final _transferChangeAddress = 'tm${'2' * 33}';

/// [_sameRoundLinkedTexReview] whose transfer also returns 0.0005 owned
/// internal change before the TEX intermediate output.
Map<String, dynamic> _linkedTexReviewWithTransferChange(
  Map<String, dynamic> source, {
  bool transparentFunding = false,
  bool changeIndexUnusual = false,
}) {
  const changeZat = 50000;
  final result = _sameRoundLinkedTexReview(
    source,
    transparentFunding: transparentFunding,
  );
  final content = result['content'];
  final transfer = content['members'][0]['review'];
  final outputs = transfer['outputs'] as List;
  outputs.single['action_index'] = 1;
  outputs.insert(0, {
    ...outputs.single as Map<String, Object?>,
    'action_index': 0,
    'role': 'owned_internal',
    'address': _transferChangeAddress,
    'amount_zat': changeZat,
  });
  content['verified_intermediates'].single['action_index'] = 1;
  content['members'][1]['review']['transparent_inputs'][0]['prevout_index'] = 1;
  transfer['action_counts'][0]['actions'] = 2;
  transfer['resource_usage']['total_actions'] += 1;
  final pool = transparentFunding ? 'transparent' : 'ironwood';
  final inputs =
      transfer[transparentFunding ? 'transparent_inputs' : 'inputs'] as List;
  inputs.firstWhere((input) => input['value_zat'] > 0)['value_zat'] +=
      changeZat;
  for (final balance in transfer['pool_balances'] as List) {
    if (balance['pool'] == pool) balance['input_zat'] += changeZat;
    if (balance['pool'] == 'transparent') balance['output_zat'] += changeZat;
    balance['net_zat'] = balance['input_zat'] - balance['output_zat'];
  }
  for (final balance in content['pools'] as List) {
    if (balance['pool'] == pool) balance['input_zat'] += changeZat;
    if (balance['pool'] == 'transparent') {
      balance['owned_output_zat'] += changeZat;
    }
    balance['net_zat'] =
        '${balance['input_zat'] - balance['owned_output_zat']}';
  }
  if (changeIndexUnusual) {
    content['change_index_unusual'] = true;
    content['members'][0]['change_index_unusual'] = true;
    transfer['change_index_unusual'] = true;
  }
  return withSyntheticRoundAmounts(result);
}

void _expectApprovalCaptionAndAmount(WidgetTester tester, String exact) {
  final label = find.byKey(const ValueKey('slide-to-approve-label'));
  final paragraphs = find.descendant(
    of: label,
    matching: find.byType(RichText),
    matchRoot: true,
  );
  final visible = StringBuffer();
  final track = tester.getRect(
    find.byKey(const ValueKey('slide-to-approve-control')),
  );
  final clip = find
      .descendant(
        of: find.byKey(const ValueKey('slide-to-approve-control')),
        matching: find.byType(ClipRRect),
      )
      .first;
  final clipShape = tester
      .widget<ClipRRect>(clip)
      .borderRadius
      .resolve(TextDirection.ltr)
      .toRRect(tester.getRect(clip));
  for (final element in paragraphs.evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    visible.write(text);
    for (var index = 0; index < text.length; index++) {
      if (text[index].trim().isEmpty ||
          const ['\uFFFC', '\u200B', '\u2060'].contains(text[index])) {
        continue;
      }
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + 1),
      );
      expect(
        boxes,
        hasLength(1),
        reason: 'Each visible caption character must be laid out',
      );
      final rect = MatrixUtils.transformRect(
        paragraph.getTransformTo(null),
        boxes.single.toRect(),
      );
      expect(rect.left, greaterThanOrEqualTo(track.left - 1));
      expect(rect.right, lessThanOrEqualTo(track.right + 1));
      expect(rect.top, greaterThanOrEqualTo(track.top - 1));
      expect(rect.bottom, lessThanOrEqualTo(track.bottom + 1));
      final inkBounds = rect.deflate(.5);
      for (final corner in [
        inkBounds.topLeft,
        inkBounds.topRight,
        inkBounds.bottomLeft,
        inkBounds.bottomRight,
      ]) {
        expect(
          clipShape.contains(corner),
          isTrue,
          reason: 'Every visible caption glyph must stay inside the actual rounded clip',
        );
      }
    }
  }
  expect(visible.toString().replaceAll('⁠', ''), ScreenCopy.slideToSign);
  final amount = find.descendant(
    of: find.byKey(const ValueKey('review-headline-number')),
    matching: find.byType(RichText),
  );
  final paragraph = tester.renderObject<RenderParagraph>(amount.first);
  final rendered = paragraph.text.toPlainText(includeSemanticsLabels: false);
  expect(rendered.startsWith(exact), isTrue);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: exact.length),
  );
  expect(boxes, isNotEmpty);
  expect(boxes.map((box) => box.top).toSet(), hasLength(1));
  for (final box in boxes) {
    expect(box.left, greaterThanOrEqualTo(-1));
    expect(box.right, lessThanOrEqualTo(paragraph.size.width + 1));
  }
}

Map<String, dynamic> _event(
  String id,
  String phase,
  Map<String, dynamic> result,
) => {
  'version': 1,
  'kind': 'sharedSpend',
  'id': id,
  'phase': phase,
  'result': result,
};

double _contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

Map<String, dynamic> _shieldedRound(
  String mode, {
  SpendNetwork network = SpendNetwork.testnet,
}) {
  final prefix = network == SpendNetwork.mainnet ? 'mainnet_' : '';
  final name = switch (mode) {
    'self' => 'self_upgrade',
    'max' => 'pay_and_upgrade_max',
    'pay' || 'multiple' => 'pay_and_upgrade',
    'pq' => 'pq_shielded',
    'hybrid' => 'hybrid_payment',
    _ => throw ArgumentError.value(mode),
  };
  final envelope = jsonDecode(
    File('../fixtures/app/nu9/$prefix$name.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  // Additional layout case derived from the one-recipient native review.
  if (mode == 'multiple') {
    final content = envelope['content'] as Map<String, dynamic>;
    content.addAll({
      'joinsplits': 2,
      'funded_notes': 2,
      'total_leaving_zat': 220000,
      'moved_to_new_keys_zat': 280000,
    });
    (content['external_outputs'] as List).add({
      'address': 'utest1second',
      'amount_zat': 10000,
      'memo': 'invoice 8',
    });
  }
  return envelope;
}

final class _ScreenRig {
  _ScreenRig({
    this.finishReply,
    this.hiddenFrameGate,
    this.cancelFirstPasscode = false,
    this.failResponseFrame = false,
    this.responseFrameFailure,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.captureOverlay = false,
    Duration Function()? now,
    Map<String, dynamic>? nativeReview,
    CameraPermissionClient? permissionCamera,
    this.roundTransform,
    SpendNetwork? expectedNetwork,
  }) : nativeReview = nativeReview ?? _review {
    mockCredentialMethods(messenger, _channel, _handleCall);
    controller = SharedRequestController(
      PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      ),
      waitForHiddenFrame: () async {
        hiddenFrames++;
        await hiddenFrameGate?.future;
      },
      expectedNetwork: expectedNetwork,
      camera: permissionCamera ?? _AllowedCamera(),
    );
  }

  final Completer<Map<String, dynamic>>? finishReply;
  final Completer<void>? hiddenFrameGate;
  final bool cancelFirstPasscode;
  final bool failResponseFrame;
  final Object? responseFrameFailure;
  final AccountDisplayName accountName;
  final bool captureOverlay;
  final Map<String, dynamic> nativeReview;

  /// Reshapes the one-member round review, e.g. into several transactions.
  final Map<String, dynamic> Function(Map<String, dynamic>)? roundTransform;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final camera = _CameraPreview();
  final presentation = _PresentationService();
  final boundaryKey = GlobalKey();
  late final SharedRequestController controller;
  String? id;
  int hiddenFrames = 0;
  final _reviewReply = Completer<Map<String, dynamic>>();
  int exitCalls = 0;
  bool exitCompleted = false;
  List<Map<String, dynamic>>? captureFrames;

  /// Repair frames look like the frames they follow.
  Map<String, dynamic>? captureFrame(int index) => switch (captureFrames) {
    final frames? => frames[index % frames.length],
    null => null,
  };
  bool expireFirstApproval = false;
  int finishCalls = 0;
  Completer<void>? frameGate;

  Future<Map<String, dynamic>> _finish(String operationId) async {
    finishCalls++;
    if (expireFirstApproval && finishCalls == 1) {
      throw PlatformException(code: 'vault_expired');
    }
    if (cancelFirstPasscode && finishCalls == 1) {
      throw PlatformException(code: 'vault_cancelled');
    }
    return finishReply?.future ??
        {
          'version': 1,
          'id': operationId,
          'phase': 'response',
          'displayId': _display,
          ...responseSchedule(captureFrames?.length ?? 1),
        };
  }

  Future<Object?> _handleCall(MethodCall call) async {
    calls.add(call);
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final operationId = arguments['id'] as String;
    id ??= operationId;
    if (call.method == 'sharedSpendResponseFrame' && frameGate != null) {
      await frameGate!.future;
    }
    return switch (call.method) {
      'startSigningScan' => {
        'version': 1,
        'id': operationId,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
      },
      'acknowledgeSigningScanHidden' => _reviewReply.future,
      'finishSharedSpend' => _finish(operationId),
      'sharedSpendResponseFrame' when failResponseFrame =>
        throw PlatformException(code: 'response_frame_unavailable'),
      'sharedSpendResponseFrame' when responseFrameFailure != null =>
        throw responseFrameFailure!,
      'sharedSpendResponseFrame' => {
        'version': 1,
        'id': operationId,
        'displayId': _display,
        'index': arguments['index'],
        'count':
            ((arguments['index'] as int) <
                ((captureFrames?.length ?? 1) == 1
                    ? 1
                    : captureFrames!.length * 2))
            ? captureFrames?.length ?? 1
            : (captureFrames?.length ?? 1) * 2,
        'size': captureFrame(arguments['index'] as int)?['size'] ?? 21,
        'modules': packedQr(
          (captureFrame(arguments['index'] as int)?['modules'] as String? ??
              '1${List.filled(440, '0').join()}'),
        ),
      },
      'cancelSigningScan' => {
        'version': 1,
        'id': operationId,
        'status': 'revoked',
        'retained': false,
      },
      'cancelSharedSpendReview' => {
        'version': 1,
        'id': operationId,
        'status': 'absent',
        'retained': false,
      },
      'terminateSigningOperation' => {
        'version': 1,
        'id': operationId,
        'status': 'closed',
      },
      'acknowledgeSharedSpendHidden' => {
        'version': 1,
        'id': operationId,
        'status': 'closed',
      },
      _ => throw StateError('Unexpected method ${call.method}'),
    };
  }

  Future<void> emit(Map<String, dynamic> event) =>
      messenger.handlePlatformMessage(
        _channel.name,
        _codec.encodeMethodCall(MethodCall('sharedSpendEvent', event)),
        (_) {},
      );

  Future<void> progress({required int unique, required int expected}) => emit(
    _event(id!, 'scanProgress', {
      'uniqueFragments': unique,
      'expectedFragments': expected,
    }),
  );

  Future<void> scanReady() =>
      emit(_event(id!, 'scanReady', {'handle': _handle}));

  Future<void> reviewReady() async {
    if (!_reviewReply.isCompleted) {
      final review = (roundTransform ?? (round) => round)(
        signingRoundReviewFixture(
          id!,
          nativeReview,
          responseFrames: captureFrames?.length ?? 1,
        ),
      );
      _reviewReply.complete({
        'version': 1,
        'id': id!,
        'outcome': 'reviewed',
        'phase': 'reviewing',
        'ownerId': id!,
        'reviewId': _handle,
        'binding': review['review_binding'],
        'review': review,
      });
    }
    await flush();
  }

  Future<void> flush() async {
    await Future<void>.value();
    await Future<void>.value();
  }

  Future<void> closeFromScreen() async {
    exitCalls++;
    await controller.close();
    exitCompleted = true;
  }

  Future<void> dispose() async {
    if (controller.hasOwner) await controller.close();
    controller.dispose();
    await flush();
    mockCredentialMethods(messenger, _channel, null);
  }
}

Future<void> _pumpFrames(WidgetTester tester, {int count = 3}) async {
  for (var frame = 0; frame < count; frame++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

Future<void> _closeController(
  WidgetTester tester,
  SharedRequestController controller,
) async {
  final closing = controller.close();
  var completed = false;
  unawaited(closing.whenComplete(() => completed = true));
  for (var frame = 0; frame < 20 && !completed; frame++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(completed, isTrue);
  await closing;
}

void _expectPaymentDetailsAccount(WidgetTester tester, String name) {
  final details = find.byType(PaymentDetailsScreen);
  expect(details, findsOneWidget);
  expect(
    find.descendant(of: details, matching: find.text(name)),
    findsOneWidget,
  );
  expect(
    find.descendant(of: details, matching: find.text(ScreenCopy.zcashTestnet)),
    findsOneWidget,
  );
}

Future<void> _expectPaymentAccountOnlyInDetails(
  WidgetTester tester,
  _ScreenRig value,
) async {
  const name = 'Vault 1';
  expect(find.text('$name · ${ScreenCopy.zcashTestnet}'), findsNothing);
  final hero = find.byKey(const ValueKey('review-action-amount'));
  expect(tester.getSemantics(hero).label, isNot(contains(name)));
  expect(
    tester.getSemantics(hero).label,
    isNot(contains(ScreenCopy.zcashTestnet)),
  );
  final frozen = value.controller.review;
  final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
  await tester.ensureVisible(details);
  await tester.pumpAndSettle();
  await tester.tap(details);
  await tester.pumpAndSettle();
  _expectPaymentDetailsAccount(tester, name);
  await tester.tap(find.text('Back to review'));
  await tester.pumpAndSettle();
  expect(value.controller.review, same(frozen));
  expect(value.finishCalls, 0);
}

Future<void> _mountScreen(
  WidgetTester tester,
  _ScreenRig rig, {
  Future<void> Function()? onOpenApplicationSettings,
  bool isPassphraseWallet = false,
  String? walletName,
}) async {
  final screen = SharedRequestScreen(
    controller: rig.controller,
    accountName: rig.accountName,
    walletName: walletName,
    isPassphraseWallet: isPassphraseWallet,
    onExit: rig.closeFromScreen,
    cameraBuilder: rig.camera.build,
    presentationService: rig.presentation,
    onOpenApplicationSettings: onOpenApplicationSettings,
  );
  final app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light),
    darkTheme: buildAppTheme(Brightness.dark),
    themeMode: ThemeMode.system,
    home: rig.captureOverlay
        ? screen
        : RepaintBoundary(key: rig.boundaryKey, child: screen),
  );
  await tester.pumpWidget(
    rig.captureOverlay
        ? RepaintBoundary(key: rig.boundaryKey, child: app)
        : app,
  );
  await _pumpFrames(tester);
}

Future<void> _reachReview(
  WidgetTester tester,
  _ScreenRig rig, {
  bool isPassphraseWallet = false,
  String? walletName,
}) async {
  await rig.controller.start();
  await _mountScreen(
    tester,
    rig,
    isPassphraseWallet: isPassphraseWallet,
    walletName: walletName,
  );
  await rig.scanReady();
  await rig.flush();
  await _pumpFrames(tester);
  await rig.reviewReady();
  await rig.flush();
  await _pumpFrames(tester);
  await _finishScanCompletion(tester);
}

Future<void> _finishScanCompletion(WidgetTester tester) async {
  // Advance real painted frames through the ring pulse, exit and review entry.
  for (var frame = 0; frame < 40; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await _pumpFrames(tester);
}

Future<void> _completeApprovalSlide(
  WidgetTester tester, {
  required int pointer,
}) async {
  final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
  final control = find.byKey(const ValueKey('slide-to-approve-control'));
  final track = tester.getRect(control);
  final knobRect = tester.getRect(knob);
  final gesture = await tester.startGesture(
    tester.getCenter(knob),
    pointer: pointer,
  );
  await gesture.moveTo(
    Offset(track.right - knobRect.width / 2 - 4, track.center.dy),
  );
  await gesture.up();
  await _pumpFrames(tester, count: 6);
}

Future<void> _captureRouteGuidance(
  WidgetTester tester,
  _ScreenRig rig,
  CaptureViewport viewport,
  String scenario,
) async {
  await tester.ensureVisible(
    vaultControl(VaultSemanticIds.reviewTransactionDetails),
  );
  await tester.pump();
  await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
  await tester.pumpAndSettle();
  final page = find.byType(PaymentDetailsScreen);
  expect(page, findsOneWidget);
  expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
  await tester.ensureVisible(find.text(ScreenCopy.signingWith));
  await _pumpFrames(tester);
  expect(find.byType(AddressBlock), findsWidgets);
  await captureDesignSurface(
    tester,
    boundaryKey: rig.boundaryKey,
    scenario: scenario,
    viewport: viewport,
    primaryControls: ['Back to review'],
    evidence: {'singleSendDetails': true, 'routeSummaryRemoved': true},
  );
  await tester.tap(find.text('Back to review'));
  await tester.pumpAndSettle();
}

Future<void> _captureFinancialShieldingSegments(
  WidgetTester tester, {
  required GlobalKey boundaryKey,
  required CaptureViewport viewport,
  required int memberCount,
  required int shieldedValueIncreaseZat,
  required String approvalLabel,
}) async {
  final scrollable = find
      .descendant(
        of: find.byKey(const ValueKey('shared-request-scroll')),
        matching: find.byType(Scrollable),
      )
      .first;
  final position = tester.state<ScrollableState>(scrollable).position;
  final maxScrollExtent = position.maxScrollExtent;
  final segments = <(String, double)>[
    ('top', 0),
    if (maxScrollExtent > 1) ...[
      ('middle', maxScrollExtent / 2),
      ('end', maxScrollExtent),
    ],
  ];
  for (final (segment, offset) in segments) {
    position.jumpTo(offset);
    await _pumpFrames(tester);
    await captureDesignSurface(
      tester,
      boundaryKey: boundaryKey,
      scenario: 'vault2090-shielding-$memberCount-members-$segment',
      viewport: viewport,
      primaryControls: [approvalLabel],
      evidence: {
        'presentationOnly': true,
        'memberCount': memberCount,
        'shieldedValueIncreaseZat': shieldedValueIncreaseZat,
        'companionLabel':
            'Shielded amount ${formatReviewZecAmount(shieldedValueIncreaseZat)}',
        'scrollSegment': segment,
        'scrollOffset': position.pixels,
        'maxScrollExtent': maxScrollExtent,
      },
    );
  }
}

Map<String, dynamic> _paymentFactsRound(
  String scenario,
  Map<String, dynamic> source,
) {
  Map<String, dynamic> member(Map<String, dynamic> r) =>
      r['content']['members'][0]['review'] as Map<String, dynamic>;
  void memo(dynamic output) {
    output['memo_kind'] = 'text';
    output['memo_hex'] = utf8
        .encode('Internal record')
        .map((n) => n.toRadixString(16).padLeft(2, '0'))
        .join()
        .padRight(1024, '0');
  }

  if (scenario == 'transparent-fee') {
    // The transparent input covers only the fee. Orchard funds all of Ironwood.
    final review = _nativeMigrationReview('migration-orchard');
    final transparent = member(
      shieldingRoundForDisplay(source),
    )['transparent_inputs'];
    transparent.single['value_zat'] = 10000;
    review['transparent_inputs'] = transparent;
    review['inputs'][0]['value_zat'] = 990000;
    for (final balance in review['pool_balances']) {
      if (balance['pool'] == 'ironwood') continue;
      final input = balance['pool'] == 'orchard' ? 990000 : 10000;
      balance['input_zat'] = input;
      balance['net_zat'] = input;
    }
    for (final count in review['action_counts']) {
      if (count['pool'] == 'transparent') count['actions'] = 1;
    }
    review['required_signatures'].add({
      'pool': 'transparent',
      'action_index': 0,
    });
    review['resource_usage']['total_actions'] = 3;
    review['resource_usage']['required_signatures'] = 2;
    return signingRoundReviewFixture(sharedSpendFixtureHandle, review);
  }
  if (scenario == 'shield') {
    return shieldingRoundMembersForDisplay(source, count: 2);
  }
  if (scenario == 'tex') {
    final r =
        _sameRoundLinkedTexReview(source)['content']['members'][1]['review']
            as Map<String, dynamic>;
    r['transparent_inputs'][0]['scope'] = 'ephemeral';
    return signingRoundReviewFixture(sharedSpendFixtureHandle, r);
  }
  if (scenario == 'opaque' || scenario == 'opaque-round') {
    final r = shieldingRoundForDisplay(source);
    member(r)['opaque_zero_outputs'] = [
      {'count': 1, 'pool': 'ironwood'},
    ];
    memo(member(r)['outputs'][0]);
    return scenario == 'opaque'
        ? r
        : repeatIndependentRoundMembers(r, count: 2);
  }
  if (scenario == 'owned' || scenario == 'recipients') {
    final r = _nativeMigrationReview('three-mixed-recipients');
    if (scenario == 'owned') {
      for (final o in r['outputs']) {
        o['role'] = o['pool'] == 'transparent' || o['role'] == 'owned_internal'
            ? 'owned_internal'
            : 'owned_external_payment';
      }
      r['external_payment_zat'] = 350000;
      r['external_debit_zat'] = 10000;
    } else {
      r['outputs'][2]['address_kind'] = 'tex';
      r['outputs'][2]['address'] = _testnetTex;
      r['outputs'][2]['receiver_hex'] = '76a914${'11' * 20}88ac';
    }
    return signingRoundReviewFixture(sharedSpendFixtureHandle, r);
  }
  memo(member(source)['outputs'][1]);
  if (scenario == 'single') return source;
  if (scenario == 'single-unbounded') {
    member(source)['expiry_height'] = 0;
    return source;
  }
  final r = jsonDecode(
    jsonEncode(repeatIndependentRoundMembers(source, count: 2)),
  ) as Map<String, dynamic>;
  member(r)['expiry_height'] = 0;
  if (scenario == 'unbounded' || scenario == 'batch-last') {
    r['content']['members'][1]['review']['expiry_height'] = 0;
  }
  if (scenario == 'bounded' || scenario == 'batch-last') {
    member(r)['expiry_height'] = 4134059;
  }
  return withSyntheticRoundAmounts(r);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final rigs = <_ScreenRig>[];

  for (final (code, title, reason) in [
    (
      'invalid_input',
      ScreenCopy.unreadableQrRefusal,
      ScreenCopy.unreadableQrRefusalDetail,
    ),
    (
      'resource_limit',
      ScreenCopy.requestSizeRefusal,
      ScreenCopy.requestSizeRefusalDetail,
    ),
    (
      'unsupported_version',
      ScreenCopy.updateRequestRefusal,
      ScreenCopy.googlePlayUpdate.refusalDetail,
    ),
  ]) {
    testWidgets('split refusal keeps $code and its actions together', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.reset);
      var exits = 0;
      final service = RecordingSharedSpendService();
      service.onStart = (_) async => throw NativeFailure(code);
      service.installChannel();
      final controller = SharedRequestController(
        service,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(service.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () async {
              exits++;
              await controller.close();
            },
            presentationService: _PresentationService(),
          ),
        ),
      );
      final starting = controller.start();
      await _pumpFrames(tester, count: 12);
      await starting;
      await tester.pumpAndSettle();
      final close = vaultControl(VaultSemanticIds.actionCloseRequest);
      final rescan = vaultControl(VaultSemanticIds.actionRetry);
      final guide = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
      for (final target in [
        find.text(title),
        find.text(reason),
        find.text(ScreenCopy.nothingWasSigned),
        close,
        if (code == 'invalid_input') rescan,
        if (code == 'unsupported_version') guide,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      expect(close.hitTestable(), findsOneWidget);
      if (code == 'invalid_input') {
        await tester.tap(rescan);
        await tester.pumpAndSettle();
        expect(service.starts, hasLength(2));
      } else {
        expect(rescan, findsNothing);
        expect(service.starts, hasLength(1));
      }
      if (code == 'unsupported_version') {
        await tester.tap(guide);
        await tester.pumpAndSettle();
        expect(find.text(ScreenCopy.googlePlayUpdate.source), findsOneWidget);
        final done = vaultControl(VaultSemanticIds.offlineUpdateDone);
        expect(tester.getRect(done).right, lessThanOrEqualTo(420));
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
      }
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(exits, 1);
      expect(service.approvals, isEmpty);
    });
  }

  for (final (code, title) in [
    ('unsupported_request', ScreenCopy.unsupportedRequestRefusal),
    ('unsupported_version', ScreenCopy.updateRequestRefusal),
    ('hybrid_not_supported', ScreenCopy.hybridNotSupportedTitle),
    ('unreviewable_memo', ScreenCopy.unreviewableMemoRefusal),
    ('round_continuation_unavailable', ScreenCopy.roundContinuationRefusal),
  ]) {
    testWidgets('refusal $code after an approval attempt keeps its heading', (
      tester,
    ) async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      var attempts = 0;
      // The first approval times out back to review; the retry is refused.
      service.onFinish = (_, _) async =>
          throw NativeFailure(attempts++ == 0 ? 'expired' : code);
      await controller.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: controller.close,
            cameraBuilder: _CameraPreview().build,
            presentationService: _PresentationService(),
          ),
        ),
      );
      service.emitScanReady(controller.operationId!);
      await _finishScanCompletion(tester);
      expect(controller.phase, RequestPhase.reviewing);
      // Approval waits on painted frames; pump while it settles.
      final timedOut = controller.approve();
      await _pumpFrames(tester, count: 12);
      await timedOut;
      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.approvalAttempt, 1);
      final refused = controller.approve();
      await _pumpFrames(tester, count: 12);
      await refused;
      await _pumpFrames(tester, count: 12);
      expect(controller.approvalAttempt, greaterThan(0));
      expect(controller.message?.code, isNotNull);
      expect(find.byType(RequestRefusalPage), findsNothing);
      expect(find.text(title), findsOneWidget);
      expect(find.text(ScreenCopy.paymentCannotBeSigned), findsNothing);
    });
  }

  for (final (code, title, body, retry) in [
    (
      'hybrid_not_supported',
      ScreenCopy.hybridNotSupportedTitle,
      ScreenCopy.hybridNotSupportedDetail,
      false,
    ),
    (
      'unreviewable_memo',
      'Vault can’t review a hidden memo',
      ScreenCopy.unreviewableMemoRefusalDetail,
      false,
    ),
    (
      'invalid_input',
      ScreenCopy.unreadableQrRefusal,
      ScreenCopy.unreadableQrRefusalDetail,
      true,
    ),
    (
      'resource_limit',
      ScreenCopy.requestSizeRefusal,
      'In Vizor Wallet, send a smaller amount or split it into separate requests.',
      false,
    ),
    (
      'external_sapling_recipient',
      ScreenCopy.externalSaplingRecipientRefusal,
      ScreenCopy.externalSaplingRecipientRefusalDetail,
      false,
    ),
    (
      'orchard_inflow',
      ScreenCopy.orchardInflowRefusal,
      ScreenCopy.orchardInflowRefusalDetail,
      false,
    ),
    (
      'sapling_new_funds',
      ScreenCopy.saplingNewFundsRefusal,
      ScreenCopy.saplingNewFundsRefusalDetail,
      false,
    ),
    (
      'unsupported_address',
      ScreenCopy.mixedSaplingRefusal,
      ScreenCopy.mixedSaplingRefusalDetail,
      false,
    ),
    (
      'consensus_branch_expiry',
      'This request expires too early',
      controllerMessageText(
        SharedRequestController.consensusBranchExpiryMessage,
      ),
      false,
    ),
    (
      'expiry_out_of_range',
      ScreenCopy.expiryOutOfRangeRefusal,
      ScreenCopy.expiryOutOfRangeRefusalDetail,
      false,
    ),
    (
      'binding_mismatch',
      ScreenCopy.otherWalletRefusal,
      ScreenCopy.otherWalletRefusalDetail,
      false,
    ),
    (
      'signing_failed',
      ScreenCopy.requestSigningFailed,
      ScreenCopy.prepareNewRequest,
      false,
    ),
    (
      'unsupported_request',
      ScreenCopy.unsupportedRequestRefusal,
      ScreenCopy.prepareNewRequest,
      false,
    ),
    (
      'unsupported_version',
      ScreenCopy.updateRequestRefusal,
      ScreenCopy.googlePlayUpdate.refusalDetail,
      false,
    ),
    (
      'round_continuation_unavailable',
      ScreenCopy.roundContinuationRefusal,
      controllerMessageText(
        const ControllerMessage(
          ControllerMessageCode.roundContinuationUnavailable,
        ),
      ),
      false,
    ),
  ]) {
    testWidgets(
      'local refusal $code shows its cause and the appropriate next action',
      (tester) async {
        var exits = 0;
        final service = RecordingSharedSpendService();
        service.onStart = (_) async => throw NativeFailure(code);
        service.installChannel();
        final controller = SharedRequestController(
          service,
          camera: _AllowedCamera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(service.dispose);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: () async {
                exits++;
                await controller.close();
              },
              presentationService: _PresentationService(),
            ),
          ),
        );
        final starting = controller.start();
        await _pumpFrames(tester, count: 12);
        await starting;
        expect(find.text(title), findsOneWidget);
        if (code == 'unreviewable_memo') {
          expect(find.text(ScreenCopy.unreadableQrRefusal), findsNothing);
        }
        expect(find.text(body), findsOneWidget);
        expect(find.byType(ResultScaffold), findsOneWidget);
        expect(
          find.byType(ResultBadge),
          code == 'unsupported_version' ? findsNothing : findsOneWidget,
        );
        expect(
          find.byType(VaultLogoMetal),
          code == 'unsupported_version' ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(ScreenCopy.nothingWasSigned),
          code == 'signing_failed' ? findsNothing : findsOneWidget,
        );
        expect(find.byType(SlideToApprove), findsNothing);
        expect(controller.approvalAttempt, 0);
        expect(
          find.text(ScreenCopy.scanAgain),
          retry ? findsOneWidget : findsNothing,
        );
        expect(find.text(ScreenCopy.tryAgain), findsNothing);
        expect(
          find.text(
            code == 'unsupported_version'
                ? ScreenCopy.backToHome
                : ScreenCopy.close,
          ),
          findsOneWidget,
        );
        expect(find.text(ScreenCopy.scanNewRequest), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.settingsOfflineUpdate),
          code == 'unsupported_version' ? findsOneWidget : findsNothing,
        );
        expect(controller.responseFailureCode, code);
        expect(find.text(ScreenCopy.failureCode(code)), findsNothing);
        if (code != 'signing_failed') {
          expect(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
            findsNothing,
          );
        } else {
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text(ScreenCopy.failureCode(code)),
            120,
            scrollable: find.byType(Scrollable).last,
          );
          expect(
            find.text(ScreenCopy.failureCode(code)).hitTestable(),
            findsOneWidget,
          );
        }
        expect(service.approvals, isEmpty);
        if (code == 'external_sapling_recipient') {
          expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
          expect(
            find.text(ScreenCopy.externalSaplingRecipientRefusalDetail),
            findsOneWidget,
          );
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.actionCloseRequest),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            vaultControl(VaultSemanticIds.actionCloseRequest).hitTestable(),
          );
          await _pumpFrames(tester);
          expect(exits, 1);
          expect(service.approvals, isEmpty);
        }
      },
    );
  }

  for (final viewport in captureViewports.where(
    (v) => v.name == '390-light' || v.name == '320-200-light',
  )) {
    for (final scenario in [
      'batch',
      'batch-last',
      'single-unbounded',
      'unbounded',
      'bounded',
      'single',
      'owned',
      'shield',
      'transparent-fee',
      'opaque',
      'opaque-round',
      'tex',
      'recipients',
    ]) {
      testWidgets('payment facts $scenario at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => {
            ..._paymentFactsRound(scenario, service.defaultRoundReview(id)),
            'operation_id': id,
            'review_binding': sharedSpendFixtureHandle,
          },
        )..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
          expectedNetwork: SpendNetwork.testnet,
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: SharedRequestScreen(
              controller: controller,
              walletName: 'Vault 1',
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _pumpFrames(tester);
        await _finishScanCompletion(tester);
        expect(controller.phase, RequestPhase.reviewing);
        Future<void> open(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        final frozen = controller.review;
        const recipientMemo = 'Seal G1 synthetic external memo';
        void expectRecipientMemoOnly() {
          expect(
            tester
                .widget<ReviewMessageRow>(find.byType(ReviewMessageRow))
                .value,
            recipientMemo,
          );
          expect(find.text('“Internal record”'), findsNothing);
          expect(find.text('Memo · Output 2'), findsNothing);
        }

        Future<void> checkDetails(String expiry) async {
          await open(vaultControl(VaultSemanticIds.reviewTransactionDetails));
          expect(find.byType(PaymentDetailsScreen), findsOneWidget);
          expect(find.text('Memo · Output 1'), findsOneWidget);
          expect(find.text('“$recipientMemo”'), findsOneWidget);
          expect(find.text('Memo · Output 2'), findsOneWidget);
          expect(find.text('“Internal record”'), findsOneWidget);
          expect(find.text(expiry), findsOneWidget);
          await open(find.text('Back to review'));
          expect(controller.review, same(frozen));
        }

        switch (scenario) {
          case 'batch':
          case 'batch-last':
          case 'bounded':
          case 'unbounded':
            final firstUnbounded =
                scenario == 'batch' || scenario == 'unbounded';
            final lastUnbounded =
                scenario == 'batch-last' || scenario == 'unbounded';
            final mixed = firstUnbounded != lastUnbounded;
            expect(find.byType(SlideToApprove), findsOneWidget);
            expect(
              find.text('1 transaction has no expiry'),
              mixed ? findsOneWidget : findsNothing,
            );
            expect(find.byType(ReviewMessageRow), findsNothing);
            expect(find.textContaining(' · Expiry'), findsNothing);
            expect(find.textContaining('Block 4,134,'), findsNothing);
            expect(
              find.text(ScreenCopy.expiry),
              firstUnbounded || lastUnbounded ? findsOneWidget : findsNothing,
            );
            expect(find.text(ScreenCopy.noExpiry), findsNothing);
            expect(
              find.text('2 transactions have no expiry'),
              firstUnbounded && lastUnbounded ? findsOneWidget : findsNothing,
            );
            for (final index in [0, 1]) {
              final row = vaultControl(
                VaultSemanticIds.reviewOutputSummary(index),
              );
              expect(
                find.descendant(of: row, matching: find.text('Shielded')),
                findsOneWidget,
              );
              await open(row);
              expectRecipientMemoOnly();
              expect(find.textContaining('has no expiry'), findsNothing);
              expect(find.textContaining('have no expiry'), findsNothing);
              expect(find.byType(SlideToApprove), findsNothing);
              final expiry = index == 0
                  ? (firstUnbounded ? ScreenCopy.noExpiry : '4,134,059')
                  : (lastUnbounded ? ScreenCopy.noExpiry : '4,134,060');
              await checkDetails(expiry);
              await open(find.text('Back to summary'));
              expect(find.byType(SlideToApprove), findsOneWidget);
              expect(controller.review, same(frozen));
            }
          case 'single':
          case 'single-unbounded':
            final unbounded = scenario == 'single-unbounded';
            expect(find.text('1 transaction has no expiry'), findsNothing);
            expect(
              find.text(ScreenCopy.noExpiry),
              unbounded ? findsOneWidget : findsNothing,
            );
            expect(find.text(ScreenCopy.zcashTestnet), findsOneWidget);
            expectRecipientMemoOnly();
            await checkDetails(unbounded ? ScreenCopy.noExpiry : '4,134,060');
            expectRecipientMemoOnly();
          case 'owned':
            expect(find.text('Moves'), findsOneWidget);
            expect(find.text('Mixed'), findsOneWidget);
            expect(find.text('“$recipientMemo”'), findsOneWidget);
            await open(vaultControl(VaultSemanticIds.reviewTransactionDetails));
            expect(find.text('“$recipientMemo”'), findsNWidgets(2));
            expect(find.text('Memo · Output 1'), findsOneWidget);
            expect(find.text('Memo · Output 2'), findsOneWidget);
            await open(find.text('Back to review'));
            expect(controller.review, same(frozen));
          case 'transparent-fee':
            final round = (frozen as SharedRoundReviewReady).review;
            expect(round.shieldedValueIncreaseZat, 0);
            expect(round.allMembersShielding, isFalse);
            expect(find.text(ScreenCopy.reviewInternalMove), findsOneWidget);
            expect(
              tester.widget<AmountHero>(find.byType(AmountHero)).amount,
              '0.0099',
            );
          case 'opaque':
            expect(find.text(ScreenCopy.zcashTestnet), findsOneWidget);
            expect(
              tester
                  .widget<ReviewMessageRow>(find.byType(ReviewMessageRow))
                  .value,
              'Internal record',
            );
          case 'tex':
          case 'recipients':
            if (scenario == 'recipients') {
              await open(vaultControl(VaultSemanticIds.reviewOutputSummary(2)));
            }
            final card = tester.widget<PayeeCard>(find.byType(PayeeCard));
            expect(card.kind, ScreenCopy.texAddress);
            expect(find.text(_testnetTex), findsOneWidget);
            expect(find.text(_testnetTransparent), findsOneWidget);
            expect(
              tester.getBottomLeft(find.text(_testnetTex)).dy,
              lessThan(tester.getTopLeft(find.text(_testnetTransparent)).dy),
            );
            expect(card.transparent, isTrue);
        }
        if (scenario == 'opaque' || scenario == 'opaque-round') {
          final single = scenario == 'opaque';
          final count = single ? 1 : 2;
          await open(vaultControl(VaultSemanticIds.reviewTransactionDetails));
          expect(
            find.byType(single ? PaymentDetailsScreen : RoundDetailsScreen),
            findsOneWidget,
          );
          expect(
            find.text(ScreenCopy.zeroValueShieldedOutput),
            findsNWidgets(count),
          );
          expect(find.text(ScreenCopy.change), findsNothing);
          expect(
            tester
                .widgetList<DetailRow>(
                  find.widgetWithText(DetailRow, 'To this vault'),
                )
                .map((row) => row.value),
            List.filled(count, '0.0099 TAZ'),
          );
          await open(find.text('Back to review'));
          expect(controller.review, same(frozen));
        }
        if (scenario == 'shield' || scenario == 'tex') {
          await open(vaultControl(VaultSemanticIds.reviewTransactionDetails));
          if (scenario == 'shield') {
            expect(
              find.text(
                'Transparent addresses and amounts, '
                'along with amounts moving between pools, are public.',
              ),
              findsOneWidget,
            );
            expect(find.byType(BadgeNote), findsOneWidget);
            expect(find.text('Shielded value increase'), findsNothing);
            expect(find.text('0.0018 TAZ'), findsNothing);
            final pools = tester.widget<Section>(
              find.widgetWithText(Section, 'Pools'),
            );
            expect(pools.children, hasLength(1));
            expect(find.text('Mixed'), findsOneWidget);
            expect(find.text('Ironwood'), findsWidgets);
            expect(find.text('0.0099 TAZ'), findsNWidgets(2));
          } else {
            expect(find.text(_testnetTransparent), findsOneWidget);
            expect(find.text('Shielded value increase'), findsNothing);
            expect(find.text(ScreenCopy.oneTimeAddress), findsNothing);
            expect(find.text(ScreenCopy.transparentAddress), findsOneWidget);
          }
          await open(find.text('Back to review'));
          expect(find.byType(SlideToApprove), findsOneWidget);
        }
        expect(service.approvals, isEmpty);
      });
    }
  }
  for (final viewport in captureViewports) {
    for (final (scenario, code, tone, title) in [
      (
        'other-wallet',
        'binding_mismatch',
        ResultTone.neutral,
        ScreenCopy.otherWalletRefusal,
      ),
      (
        'unverified-network',
        'network_mismatch',
        ResultTone.neutral,
        ScreenCopy.requestVerificationFailed,
      ),
      (
        'unsupported-version',
        'unsupported_version',
        ResultTone.neutral,
        ScreenCopy.updateRequestRefusal,
      ),
      (
        'one-time-off',
        'one_time_address_verification_disabled',
        ResultTone.neutral,
        ScreenCopy.oneTimeOffRefusal,
      ),
    ]) {
      testWidgets('refusal $scenario at ${viewport.name}', (tester) async {
        final service = RecordingSharedSpendService();
        service.onStart = (_) async => throw NativeFailure(code);
        service.installChannel();
        final controller = SharedRequestController(
          service,
          camera: _AllowedCamera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(service.dispose);
        addTearDown(controller.dispose);

        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        var exits = 0;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              debugShowCheckedModeBanner: false,
              home: SharedRequestScreen(
                controller: controller,
                onExit: () async => exits++,
                presentationService: _PresentationService(),
              ),
            ),
          ),
        );
        final starting = controller.start();
        await _pumpFrames(tester, count: 12);
        await starting;
        await tester.pumpAndSettle();

        expect(find.text(title), findsOneWidget);
        final verifiedRefusal = code != 'network_mismatch';
        expect(find.byType(ResultScaffold), findsOneWidget);
        if (!verifiedRefusal) {
          expect(find.byType(StepScaffold), findsOneWidget);
          expect(
            controller.message?.code,
            ControllerMessageCode.signingNetworkUnverified,
          );
        }
        if (code == 'unsupported_version') {
          expect(find.byType(VaultLogoMetal), findsOneWidget);
          expect(find.byType(ResultBadge), findsNothing);
        } else {
          expect(find.byType(VaultLogoMetal), findsNothing);
          expect(
            tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
            tone,
          );
        }
        expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
        expect(find.byType(SlideToApprove), findsNothing);
        expect(controller.review, isNull);
        expect(controller.approvalAttempt, 0);
        expect(service.approvals, isEmpty);
        expect(find.text(ScreenCopy.tryAgain), findsNothing);
        expect(vaultControl(VaultSemanticIds.settingsEntry), findsNothing);
        final close = vaultControl(VaultSemanticIds.actionCloseRequest);
        expect(close.hitTestable(), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: scenario,
          viewport: viewport,
          primaryControls: [
            if (scenario == 'unsupported-version') ScreenCopy.howToUpdate,
            code == 'unsupported_version'
                ? ScreenCopy.backToHome
                : ScreenCopy.close,
          ],
          evidence: {
            'failureCode': code,
            'approvalAttempts': controller.approvalAttempt,
            'reviewPresent': controller.review != null,
          },
        );
        expect(find.text(ScreenCopy.lockVault), findsNothing);
        if (scenario == 'unsupported-version') {
          await tester.tap(find.text(ScreenCopy.howToUpdate));
          await tester.pumpAndSettle();
          expect(find.text(ScreenCopy.googlePlayUpdate.source), findsOneWidget);
          await tester.tap(vaultControl(VaultSemanticIds.offlineUpdateDone));
          await tester.pumpAndSettle();
        }
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(exits, 1);
        expect(service.approvals, isEmpty);
      });
    }
  }

  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  tearDown(() async {
    for (final rig in rigs.reversed) {
      await rig.dispose();
    }
    rigs.clear();
  });

  _ScreenRig rig({
    SpendNetwork? expectedNetwork,
    Completer<Map<String, dynamic>>? finishReply,
    Completer<void>? hiddenFrameGate,
    bool cancelFirstPasscode = false,
    bool failResponseFrame = false,
    Object? responseFrameFailure,
    AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
    bool captureOverlay = false,
    Map<String, dynamic>? nativeReview,
    CameraPermissionClient? permissionCamera,
    Duration Function()? now,
    Map<String, dynamic> Function(Map<String, dynamic>)? roundTransform,
  }) {
    final value = _ScreenRig(
      expectedNetwork: expectedNetwork,
      finishReply: finishReply,
      hiddenFrameGate: hiddenFrameGate,
      cancelFirstPasscode: cancelFirstPasscode,
      failResponseFrame: failResponseFrame,
      responseFrameFailure: responseFrameFailure,
      accountName: accountName,
      captureOverlay: captureOverlay,
      nativeReview: nativeReview,
      permissionCamera: permissionCamera,
      now: now,
      roundTransform: roundTransform,
    );
    rigs.add(value);
    return value;
  }

  Future<void> openNu9Details(WidgetTester tester) async {
    final link = vaultControl(VaultSemanticIds.reviewTransactionDetails);
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentDetailsScreen), findsOneWidget);
  }

  testWidgets(
    'NU9 bounds the raw memo and shows escaped text on both screens',
    (tester) async {
      final memo = 'None\n\nCredit this deposit...'.padRight(512, 'x');
      final escaped = '“${memo.replaceAll('\n', r'\u000a')}”';
      final envelope = _shieldedRound('pq');
      final content = envelope['content'] as Map<String, dynamic>;
      final payment = content['payment'] as Map<String, dynamic>;
      payment['memo'] = '${memo}x';
      expect(
        () => NativeSigningRoundReview.fromNative(
          envelope,
          expectedBinding: envelope['review_binding'] as String,
        ),
        throwsFormatException,
      );
      payment['memo'] = memo;
      content.addAll({
        'joinsplits': 2,
        'total_inputs': 7,
        'funded_notes': 2,
        'split_amounts_zat': [1000, 335000],
      });
      final value = rig(
        expectedNetwork: SpendNetwork.testnet,
        roundTransform: (_) => envelope,
        captureOverlay: true,
      );
      final viewport = captureViewports[1];
      tester.view
        ..physicalSize = viewport.size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _reachReview(tester, value);
      expect(find.text(memo), findsNothing);
      expect(tester.widget<Text>(find.text(escaped)).maxLines, 2);
      final show = find.text(ScreenCopy.showFullMemo);
      await tester.ensureVisible(show);
      await tester.pumpAndSettle();
      expect(show.hitTestable(), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'nu9-memo-preview',
        viewport: viewport,
        primaryControls: const [ScreenCopy.showFullMemo],
      );
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text(escaped)).maxLines, isNull);
      await openNu9Details(tester);
      expect(show, findsNothing);
      expect(find.text(memo), findsNothing);
      expect(tester.widget<Text>(find.text(escaped)).maxLines, isNull);
      expect(find.text('0.00001 TAZ'), findsOneWidget);
      expect(find.text('0.00335 TAZ'), findsOneWidget);
      // A note under the memo it describes, not a row of its own.
      expect(
        find.ancestor(
          of: find.text('Only the first note carries the memo.'),
          matching: find.byWidgetPredicate(
            (widget) => widget is DetailRow && widget.label == ScreenCopy.memo,
          ),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Recipient note 1'));
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'nu9-memo-details',
        viewport: viewport,
        primaryControls: const ['Back to review'],
      );
    },
  );

  for (final (splits, caption) in [
    ([336000], null),
    ([200000, 136000], 'in 2 notes'),
    ([200000, 100000, 36000], 'in 3 notes'),
  ]) {
    testWidgets('NU9 payment in ${splits.length} notes says so on the review', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final value = rig(
        expectedNetwork: SpendNetwork.testnet,
        roundTransform: (_) {
          final envelope = _shieldedRound('pq');
          if (splits.length > 1) {
            (envelope['content'] as Map<String, dynamic>).addAll({
              'joinsplits': splits.length,
              'total_inputs': 5 * splits.length,
              'split_amounts_zat': splits,
            });
          }
          return envelope;
        },
      );
      await _reachReview(tester, value);
      final hero = find.byType(AmountHero);
      expect(tester.widget<AmountHero>(hero).caption, caption);
      expect(
        tester.getSemantics(hero).label,
        ['You send 0.00336 TAZ', ?caption].join('\n'),
      );
      semantics.dispose();
    });
  }

  test(
    'NU9 requires one positive amount per split matching the recipient total',
    () {
      final envelope = _shieldedRound('pq');
      final content = envelope['content'] as Map<String, dynamic>;
      content['joinsplits'] = 2;
      for (final amounts in [
        [336000],
        [0, 336000],
        [1, 336000],
        [1, 1, 335998],
      ]) {
        content['split_amounts_zat'] = amounts;
        expect(
          () => NativeSigningRoundReview.fromNative(
            envelope,
            expectedBinding: envelope['review_binding'] as String,
          ),
          throwsFormatException,
        );
      }
    },
  );

  for (final mode in ['self', 'pay']) {
    testWidgets('NU9 $mode discloses the public Orchard amount', (
      tester,
    ) async {
      final value = rig(
        expectedNetwork: SpendNetwork.testnet,
        roundTransform: (_) {
          final envelope = _shieldedRound(mode);
          (envelope['content'] as Map<String, dynamic>).addAll({
            'orchard_spends': 1,
            'orchard_released_zat': 200000,
          });
          return envelope;
        },
      );
      await _reachReview(tester, value);
      if (mode == 'self') {
        expect(
          find.text(
            'Only the network fee leaves this vault',
            findRichText: true,
          ),
          findsOneWidget,
        );
      }
      final release = find.text(
        'Amounts moving between pools are public.\n'
        'Released from Orchard: 0.002 TAZ',
        findRichText: true,
      );
      expect(release.hitTestable(), findsOneWidget);
      await openNu9Details(tester);
      expect(find.text(ScreenCopy.crossPoolDisclosure), findsOneWidget);
      expect(find.textContaining('Stays shielded'), findsNothing);
      expect(find.text('Released from Orchard'), findsOneWidget);
      expect(find.text('0.002 TAZ'), findsOneWidget);
    });
  }

  testWidgets('NU9 multiple recipients keep zero moved value visible', (
    tester,
  ) async {
    final value = rig(
      expectedNetwork: SpendNetwork.testnet,
      roundTransform: (_) {
        final envelope = _shieldedRound('multiple');
        final content = envelope['content'] as Map<String, dynamic>;
        content['moved_to_new_keys_zat'] = 0;
        content['input_zat'] = content['total_leaving_zat'];
        return envelope;
      },
    );
    await _reachReview(tester, value);
    expect(find.text('to 2 recipients'), findsOneWidget);
    expect(find.text('Moved to new keys'), findsOneWidget);
    expect(find.text('0 TAZ'), findsOneWidget);
  });

  for (final (network, mode, title, hero, debit) in [
    (SpendNetwork.testnet, 'self', 'Upgrade shielded keys', '0.0038', '0.0012'),
    (SpendNetwork.testnet, 'pay', 'Pay and upgrade', '0.0009', '0.0021'),
    (SpendNetwork.testnet, 'max', 'Pay and upgrade', '0.0038', '0.005'),
    (SpendNetwork.testnet, 'multiple', 'Pay and upgrade', '0.001', '0.0022'),
    (SpendNetwork.testnet, 'pq', ScreenCopy.reviewPayment, '0.00336', '0.004'),
    (
      SpendNetwork.testnet,
      'hybrid',
      ScreenCopy.reviewPayment,
      '0.00336',
      '0.004',
    ),
    (SpendNetwork.mainnet, 'pay', 'Pay and upgrade', '0.0009', '0.0021'),
    (SpendNetwork.mainnet, 'pq', ScreenCopy.reviewPayment, '0.00336', '0.004'),
    (
      SpendNetwork.mainnet,
      'hybrid',
      ScreenCopy.reviewPayment,
      '0.00336',
      '0.004',
    ),
  ]) {
    final mainnet = network == SpendNetwork.mainnet;
    final isPayment = mode == 'pq' || mode == 'hybrid';
    testWidgets('NU9 $mode review and details ${network.name}', (tester) async {
      final viewport = captureViewports[1];
      tester.view
        ..physicalSize = viewport.size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final value = rig(
        captureOverlay: true,
        expectedNetwork: network,
        roundTransform: (_) => _shieldedRound(mode, network: network),
      );
      await _reachReview(tester, value, walletName: 'Main Vault');
      final frozen = value.controller.review;
      final unit = mainnet ? 'ZEC' : 'TAZ';
      expect(find.text(title), findsOneWidget);
      expect(find.byType(SlideToApprove), findsOneWidget);
      final amount = tester.widget<AmountHero>(find.byType(AmountHero));
      expect(amount.amount, hero);
      expect(amount.unit, unit);
      void checkTotals() {
        final total = tester
            .widgetList<DetailRow>(find.byType(DetailRow))
            .singleWhere((row) => row.label == 'Total leaving');
        expect(total.emphasis, isTrue);
        expect(total.value, '$debit $unit');
        expect(find.text('Tx fee'), findsOneWidget);
      }

      void checkPayment({bool folded = false}) {
        final content =
            _shieldedRound(mode, network: network)['content'] as Map;
        final payment = isPayment
            ? content['payment']
            : content['external_outputs'].first;
        final address = payment['address'] as String;
        // The review folds a hybrid address; the details page shows all of it.
        expect(find.text(address), folded ? findsNothing : findsOneWidget);
        expect(
          find.text(ScreenCopy.showFullAddress),
          folded ? findsOneWidget : findsNothing,
        );
        if (folded) {
          expect(find.text(FoldableAddress.summary(address)), findsOneWidget);
        }
        expect(
          find.text('“invoice 7”'),
          isPayment ? findsOneWidget : findsNothing,
        );
        if (mode == 'multiple') {
          expect(find.text('utest1second'), findsOneWidget);
          expect(find.text('“invoice 8”'), findsOneWidget);
          expect(find.text('0.0001 $unit'), findsOneWidget);
          expect(find.text('0.0009 $unit'), findsOneWidget);
        }
        if (!isPayment) {
          expect(find.text('Moved to new keys'), findsOneWidget);
          expect(
            find.text(switch (mode) {
              'max' => '0 $unit',
              'pay' => '0.0029 $unit',
              _ => '0.0028 $unit',
            }),
            findsOneWidget,
          );
        } else {
          expect(find.text('Moved to new keys'), findsNothing);
          expect(find.text('0.001 $unit'), findsOneWidget);
        }
      }

      checkTotals();
      if (mode == 'self') {
        expect(amount.caption, '1 note in one transaction');
        expect(find.text(ScreenCopy.networkLabel), findsOneWidget);
        expect(find.text(ScreenCopy.zcashTestnet), findsOneWidget);
        // A key upgrade marks the old keys; the new ones carry no qualifier.
        expect(find.text('Shielded · old keys'), findsOneWidget);
        expect(find.text('Shielded'), findsOneWidget);
        expect(find.text('Shielded · new keys'), findsNothing);
        expect(find.textContaining('Legacy'), findsNothing);
        expect(find.textContaining('Post-quantum'), findsNothing);
        expect(find.byIcon(VaultIcons.arrowForward), findsWidgets);
        expect(find.text('Main Vault'), findsOneWidget);
        expect(find.text('0.0012 $unit'), findsNWidgets(2));
        expect(find.byType(PayeeCard), findsNothing);
        expect(
          find.text(
            'Only the network fee leaves this vault',
            findRichText: true,
          ),
          findsOneWidget,
        );
      } else {
        checkPayment(folded: mode == 'hybrid');
        expect(
          find.text(
            'Only the network fee leaves this vault',
            findRichText: true,
          ),
          findsNothing,
        );
      }
      Future<void> capture(String screen) async {
        if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isEmpty) {
          return;
        }
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'nu9-$mode-${network.name}-$screen',
          viewport: viewport,
          primaryControls: [
            screen == 'details' ? 'Back to review' : ScreenCopy.slideToSign,
          ],
        );
      }

      PayeeCard card() => tester.widget<PayeeCard>(find.byType(PayeeCard));
      if (mode == 'hybrid') {
        expect(card().kind, 'Shielded · Hybrid');
        expect(card().transparent, isFalse);
      }
      await capture('review');
      if (mode == 'hybrid') {
        // Folded, the address leaves the amount, the fee and the total on
        // the first screen.
        expect(find.byType(AmountHero).hitTestable(), findsOneWidget);
        for (final row in ['Tx fee', 'Total leaving']) {
          expect(find.text(row).hitTestable(), findsOneWidget, reason: row);
        }
        // The control shows the whole address in place and folds it again.
        final address = card().address;
        expect(address.length, mainnet ? 2621 : 2625);
        await tester.tap(find.text(ScreenCopy.showFullAddress));
        await tester.pumpAndSettle();
        expect(find.text(address), findsOneWidget);
        await capture('review-full');
        final hide = find.text(ScreenCopy.hideFullAddress);
        await tester.ensureVisible(hide);
        await tester.pumpAndSettle();
        await tester.tap(hide);
        await tester.pumpAndSettle();
        expect(find.text(address), findsNothing);
      }
      await openNu9Details(tester);
      expect(
        find.text(mainnet ? ScreenCopy.zcashMainnet : ScreenCopy.zcashTestnet),
        findsOneWidget,
      );
      expect(find.text('Main Vault'), findsOneWidget);
      // Funds arrive on the new keys, which carry no qualifier. Only a key
      // upgrade marks the old keys it moves them from.
      expect(find.text('Shielded'), findsNWidgets(isPayment ? 2 : 1));
      expect(
        find.text('Shielded · old keys'),
        isPayment ? findsNothing : findsOneWidget,
      );
      expect(find.text('Shielded · new keys'), findsNothing);
      expect(
        find.text(isPayment ? 'Inputs' : 'Inputs · old keys'),
        findsOneWidget,
      );
      for (final gone in ['Legacy', 'Post-quantum']) {
        expect(find.textContaining(gone), findsNothing, reason: gone);
      }
      expect(
        find.text(
          mode == 'self'
              ? 'Stays shielded · No external recipient'
              : 'Stays shielded',
        ),
        findsOneWidget,
      );
      expect(find.text('JoinSplits'), findsOneWidget);
      expect(find.text('Block 5,000,000'), findsOneWidget);
      expect(
        find.textContaining(
          'cannot check whether this covers your full wallet balance',
        ),
        findsOneWidget,
      );
      checkTotals();
      if (mode == 'self') {
        expect(find.text('Returned to this vault'), findsOneWidget);
        expect(find.text('0.0038 $unit'), findsOneWidget);
        expect(find.text('0.005 $unit'), findsOneWidget);
      } else {
        checkPayment();
      }
      for (final caption in ['1 note', 'Your new keys', 'Rule minimum']) {
        for (final element in find.text(caption).evaluate()) {
          final ink = element.colors.inkSecondary;
          expect((element.widget as Text).style?.color, ink, reason: caption);
          expect(
            _contrast(ink, element.colors.surface),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
      if (isPayment) {
        expect(find.text('1 note'), findsOneWidget);
        expect(find.text('2 notes'), findsNothing);
        expect(find.text('0.00064 $unit'), findsOneWidget);
        expect(find.text('Rule minimum'), findsOneWidget);
      }
      if (mode == 'hybrid') expect(find.text('Hybrid PQ'), findsOneWidget);
      await capture('details');
      final feeNotice = find.textContaining('warns about unusual fees');
      await tester.ensureVisible(feeNotice);
      await tester.pumpAndSettle();
      expect(feeNotice.hitTestable(), findsOneWidget);
      await capture('details-fee');
      await tester.tap(find.text('Back to review'));
      await tester.pumpAndSettle();
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 0);
    });
  }

  test('hybrid review binds the network, flag and exact address size', () {
    final envelope = _shieldedRound('hybrid');
    final content = envelope['content'] as Map<String, dynamic>;
    final payment = content['payment'] as Map<String, dynamic>;
    final address = payment['address'] as String;
    NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
      envelope,
      expectedBinding: envelope['review_binding'] as String,
    );
    expect(parse().shielded!.hybridEncrypted, isTrue);
    envelope['network'] = 'mainnet';
    expect(parse, throwsFormatException);
    envelope['network'] = 'testnet';
    for (final invalid in [false, null, 1, 'true']) {
      content['hybrid_encrypted'] = invalid;
      expect(parse, throwsFormatException);
    }
    content.remove('hybrid_encrypted');
    expect(parse, throwsFormatException);
    content['hybrid_encrypted'] = true;
    for (final invalid in [address.substring(1), '${address}q', 'utest1abc']) {
      payment['address'] = invalid;
      expect(parse, throwsFormatException);
    }
  });

  test('NU9 funded notes must fit the payment input slots', () {
    final envelope = _shieldedRound('pq');
    final content = envelope['content'] as Map<String, dynamic>;
    for (final count in [0, 3]) {
      content['funded_notes'] = count;
      expect(
        () => NativeSigningRoundReview.fromNative(
          envelope,
          expectedBinding: envelope['review_binding'] as String,
        ),
        throwsFormatException,
      );
    }
  });

  test('NU9 rejects inconsistent ownership, debit and geometry flags', () {
    final envelope = _shieldedRound('pay');
    final content = envelope['content'] as Map<String, dynamic>;
    NativeSigningRoundReview parse(Map<String, dynamic> overrides) =>
        NativeSigningRoundReview.fromNative({
          ...envelope,
          'content': {...content, ...overrides},
        }, expectedBinding: envelope['review_binding'] as String);
    expect(() => parse({'fee_warning': 'unknown'}), throwsFormatException);
    expect(
      () => parse({
        'fee_zat': 0,
        'total_leaving_zat': 90000,
        'moved_to_new_keys_zat': 410000,
      }),
      throwsFormatException,
    );
    expect(() => parse({'self_upgrade_only': true}), throwsFormatException);
    expect(
      () => parse({
        'self_upgrade_only': true,
        'external_outputs': [],
        'input_zat': 120000,
        'total_leaving_zat': 120000,
        'moved_to_new_keys_zat': 0,
      }),
      throwsFormatException,
    );
    expect(() => parse({'total_leaving_zat': 120000}), throwsFormatException);
    expect(
      () => parse({'response_size_is_upper_bound': false}),
      throwsFormatException,
    );
    expect(
      () => parse({}).shielded!.recipients.clear(),
      throwsUnsupportedError,
    );
  });

  for (final mode in ['self', 'pay', 'pq']) {
    for (final offset in [-1, 0, 1]) {
      testWidgets('NU9 $mode fee offset $offset stays reviewable', (
        tester,
      ) async {
        final value = rig(
          expectedNetwork: SpendNetwork.testnet,
          roundTransform: (_) {
            final envelope = _shieldedRound(mode);
            final content = envelope['content'] as Map<String, dynamic>;
            final standard = mode == 'pq' ? 64000 : 120000;
            final fee = standard + offset;
            final delta = fee - (content['fee_zat'] as int);
            final returned = mode == 'pq'
                ? 'change_zat'
                : 'moved_to_new_keys_zat';
            content['fee_zat'] = fee;
            content['total_leaving_zat'] =
                (content['total_leaving_zat'] as int) + delta;
            content[returned] = (content[returned] as int) - delta;
            content['fee_warning'] = switch (offset) {
              -1 => 'below_standard',
              1 => 'above_standard',
              _ => null,
            };
            return envelope;
          },
        );
        await _reachReview(tester, value, walletName: 'Main Vault');
        expect(find.byType(SlideToApprove), findsOneWidget);
        expect(
          find.byType(NetworkFeeWarning),
          offset == 0 ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(ScreenCopy.feeBelowStandardWarning),
          offset < 0 ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(ScreenCopy.feeAboveStandardWarning),
          offset > 0 ? findsOneWidget : findsNothing,
        );
      });
    }
  }

  test('NU9 only Key Switch can omit a fitting coarse cycle or shorten its projection', () {
    final round = signingRoundReviewFixture(_handle, _review);
    NativeSigningRoundReview parse(Map<String, dynamic> envelope) =>
        NativeSigningRoundReview.fromNative(
          envelope,
          expectedBinding: envelope['review_binding'] as String,
        );
    SharedSpendResponse response(
      int frames, {
      bool locked = false,
      int? bytes,
    }) => SharedSpendResponse.fromNativeReply(_handle, {
      'version': 1,
      'id': _handle,
      'phase': 'response',
      'displayId': _display,
      ...responseSchedule(frames),
      'canonicalBytes': ?bytes,
      if (locked) 'coarserFrameCounts': <int>[],
    });
    final keySwitch = parse(_shieldedRound('pay'));
    final payment = parse(_shieldedRound('pq'));
    expect(response(63).matchesProjection(keySwitch), isFalse);
    expect(
      response(63, locked: true, bytes: 55000).matchesProjection(keySwitch),
      isTrue,
    );
    expect(
      response(63, locked: true, bytes: 63 * 882).matchesProjection(keySwitch),
      isTrue,
    );
    expect(
      response(
        63,
        locked: true,
        bytes: 63 * 882 + 1,
      ).matchesProjection(keySwitch),
      isFalse,
    );
    expect(
      response(64, locked: true, bytes: 55000).matchesProjection(keySwitch),
      isFalse,
    );
    expect(response(5).matchesProjection(payment), isFalse);
    expect(response(11, locked: true).matchesProjection(payment), isFalse);
    expect(response(11).matchesProjection(payment), isTrue);
    expect(response(2, locked: true).matchesProjection(parse(round)), isFalse);
  });

  testWidgets(
    'NU9 Key Switch accepts a shorter 882-byte QR cycle and keeps help at primary density',
    (tester) async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(
        finishReply: finish,
        roundTransform: (_) => _shieldedRound('self'),
      );
      value.captureFrames = List.filled(63, <String, dynamic>{});
      await _reachReview(tester, value);
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        ...responseSchedule(63),
        'coarserFrameCounts': <int>[],
      });
      await _completeApprovalSlide(tester, pointer: 33);
      await tester.pump(const Duration(seconds: 1));
      await _pumpFrames(tester, count: 12);
      expect(value.controller.phase, RequestPhase.responded);
      final source = value.controller.responseSource!;
      expect(source.canAdvanceDensity, isFalse);
      expect(find.byKey(const ValueKey('qr-plate-square')), findsOneWidget);
      await tester.tap(find.text(ScreenCopy.scanNotWorking));
      await _pumpFrames(tester, count: 12);
      expect(value.controller.responseSource, same(source));
      expect(find.textContaining('of 63'), findsOneWidget);
      expect(find.textContaining('of 126'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
      await _pumpFrames(tester, count: 12);
      expect(value.controller.phase, RequestPhase.responded);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (primaryCount, coarseCounts) in [
    (1, <int>[2]),
    (13, <int>[26]),
    (65, <int>[]),
  ]) {
    testWidgets(
      'response help keeps the native lease and one density hop $primaryCount $coarseCounts',
      (tester) async {
        tester.view
          ..physicalSize = const Size(375, 812)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) {
            final review = service.defaultRoundReview(id);
            review['projected_response_geometry'] = {
              'canonical_bytes': primaryCount * 882,
              'fragment_count': primaryCount,
              'max_qr_side': null,
              'qr_payload_bytes': null,
            };
            return review;
          },
        );
        service.transformReply = (method, reply) {
          if (reply is! Map) return reply;
          if (method == 'finishSharedSpend') {
            return {...reply, ...responseSchedule(primaryCount)};
          }
          if (method == 'sharedSpendResponseFrame') {
            return {
              ...reply,
              'count':
                  (reply['index'] as int) <
                      (primaryCount == 1 ? 1 : primaryCount * 2)
                  ? primaryCount
                  : coarseCounts.first,
            };
          }
          return reply;
        };
        service.installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        final presentation = _PresentationService();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: presentation,
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _finishScanCompletion(tester);
        await controller.approve();
        await _pumpFrames(tester, count: 12);
        expect(controller.phase, RequestPhase.responded);
        expect(find.text(ScreenCopy.signed), findsOneWidget);
        expect(find.text('Step 2 of 2'), findsNothing);
        expect(find.textContaining('Part '), findsNothing);
        final plate = tester.getRect(
          find.byKey(const ValueKey('qr-plate-square')),
        );
        final slot = tester.getRect(
          find.byKey(const ValueKey('account-qr-controls-slot')),
        );
        final leaseBegins = presentation.beginIds.length;
        expect(leaseBegins, 1);
        final response = controller.response;
        await tester.tap(find.text(ScreenCopy.scanNotWorking));
        await _pumpFrames(tester, count: 12);
        expect(controller.response, same(response));
        expect(controller.response!.coarserFrameCounts, coarseCounts);
        expect(presentation.beginIds, hasLength(leaseBegins));
        expect(presentation.endIds, isEmpty);
        expect(service.cancellations, isEmpty);
        expect(
          tester.getRect(find.byKey(const ValueKey('qr-plate-square'))),
          plate,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('account-qr-controls-slot')),
          ),
          slot,
        );
        expect(find.text(ScreenCopy.scanNotWorking), findsNothing);
        final count = coarseCounts.firstOrNull ?? primaryCount;
        expect(controller.responseSource!.canAdvanceDensity, isFalse);
        if (count > 1) {
          expect(find.text('Part 1 of $count'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
          await _pumpFrames(tester, count: 12);
          expect(find.text('Part $count of $count'), findsOneWidget);
          expect(
            service.frameRequests.last.index,
            (coarseCounts.isEmpty ? 0 : response!.primarySlots) + count - 1,
          );
          expect(vaultControl(VaultSemanticIds.qrPlay), findsOneWidget);
        } else {
          expect(
            find.byKey(const ValueKey('qr-frame-play-pause')),
            findsNothing,
          );
        }
      },
    );
  }

  Future<void> expectSaplingResponseLayout(
    WidgetTester tester,
    Size size,
  ) async {
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    final instruction = find.text(
      "Scan only with your Vizor Wallet. Anyone who scans this can see this vault's Sapling activity.",
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(tester.getSize(plate).width, inInclusiveRange(272, 327));
    expect(find.byType(BadgeNote), findsNothing);
    expect(find.text(ScreenCopy.responseInstruction), findsNothing);
    expect(instruction, findsOneWidget);
    if (size.height < 812) {
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      await tester.ensureVisible(instruction);
      await _pumpFrames(tester);
    } else {
      expect(scroll.position.maxScrollExtent, 0);
    }
    final viewport = tester.getRect(find.byType(Scrollable).first);
    expect(
      tester.getRect(instruction).bottom,
      lessThanOrEqualTo(viewport.bottom + 0.01),
    );
  }

  for (final size in [
    const Size(600, 400),
    const Size(375, 568),
    const Size(375, 812),
  ]) {
    testWidgets('Sapling response keeps a bounded QR at $size', (tester) async {
      configureCaptureViewport(tester, (
        name: 'compact-response',
        size: size,
        textScale: 1.0,
        brightness: Brightness.light,
      ), safeArea: true);
      final capture = _boundedSaplingCapture();
      // Synthetic start-route DTO from copied public member facts, not native
      // ownership or wire-response evidence. Keep the original capture intact.
      final copy = jsonDecode(capture.source) as Map<String, dynamic>;
      final member =
          copy['content']['members'][0]['review'] as Map<String, dynamic>;
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => signingRoundReviewFixture(id, member),
      );
      service.installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: SharedRequestScreen(
            controller: controller,
            onExit: controller.close,
            cameraBuilder: _CameraPreview().build,
            presentationService: _PresentationService(),
          ),
        ),
      );
      service.emitScanReady(controller.operationId!);
      await _finishScanCompletion(tester);
      final ready = controller.review! as SharedRoundReviewReady;
      expect(service.starts, [controller.operationId]);
      expect(service.roundScanAcknowledgements, [controller.operationId]);
      expect(ready.id, controller.operationId);
      expect(ready.review.operationId, controller.operationId);
      expect(ready.binding.reviewBinding, sharedSpendFixtureHandle);
      expect(ready.review.reviewBinding, sharedSpendFixtureHandle);
      expect(
        ready.review.projectedResponseBytes,
        ResponseLimits.responseFragmentBytes + 1,
      );
      expect(ready.review.projectedResponseFragments, 2);
      expect(ready.review.pools.map((pool) => pool.pool.name), [
        'orchard',
        'ironwood',
        'transparent',
        'sapling',
      ]);
      expect(
        ready.review.members.single.review.review.poolBalances.map(
          (pool) => pool.pool.name,
        ),
        ['orchard', 'ironwood', 'transparent', 'sapling'],
      );
      expect(member, capture.review['content']['members'][0]['review']);
      capture.verifyUnchanged();
      await controller.approve();
      await _pumpFrames(tester, count: 12);
      expect(controller.phase, RequestPhase.responded);
      await expectSaplingResponseLayout(tester, size);
      expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(controller.response!.frameCount, 2);
      capture.verifyUnchanged();
    });
  }

  for (final size in [
    const Size(600, 400),
    const Size(375, 568),
    const Size(375, 812),
  ]) {
    testWidgets(
      'adopted immutable Sapling response keeps a bounded QR at $size',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'compact-response',
          size: size,
          textScale: 1.0,
          brightness: Brightness.light,
        ), safeArea: true);
        final capture = _boundedSaplingCapture();
        final rig = _BoundedSaplingCaptureRig(capture);
        final service = rig.service;
        final controller = rig.controller;
        addTearDown(() => rig.dispose(tester));
        await rig.adopt(tester);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        );
        rig.verification.complete();
        await _finishScanCompletion(tester);
        final ready = controller.review! as SharedRoundReviewReady;
        expect(controller.operationId, capture.ownerId);
        expect(ready.id, capture.ownerId);
        expect(ready.review.operationId, capture.ownerId);
        expect(ready.review.requestDigest, capture.review['request_digest']);
        expect(ready.binding.reviewBinding, capture.binding);
        expect(ready.review.reviewBinding, capture.binding);
        expect(ready.review.network.name, capture.network);
        expect(ready.review.memberCount, 1);
        expect(ready.review.members.single.ordinal, 0);
        expect(ready.review.projectedResponseBytes, 419);
        expect(ready.review.projectedResponseFragments, 1);
        expect(controller.presentationPending, isTrue);
        expect(controller.canApprove, isFalse);
        await controller.approve();
        expect(service.approvals, isEmpty);
        expect(rig.presentationCalls, 1);
        capture.verifyUnchanged();
        rig.presentation.complete();
        await _pumpFrames(tester, count: 12);
        expect(controller.presentationPending, isFalse);
        expect(controller.canApprove, isTrue);
        expect(controller.review, same(ready));
        await controller.approve();
        await _pumpFrames(tester, count: 12);
        expect(controller.phase, RequestPhase.responded);
        await expectSaplingResponseLayout(tester, size);
        expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(service.starts, isEmpty);
        expect(service.roundScanAcknowledgements, [capture.ownerId]);
        expect(service.approvals, [capture.ownerId]);
        expect(
          (service.approvalBindings.single as SharedRoundBinding).reviewBinding,
          capture.binding,
        );
        expect(controller.operationId, capture.ownerId);
        expect(controller.response!.id, capture.ownerId);
        expect(controller.response!.frameCount, 1);
        capture.verifyUnchanged();
        final responseSource = controller.responseSource!;
        final closing = controller.close(terminal: true);
        await _pumpFrames(tester, count: 12);
        expect(controller.phase, RequestPhase.closing);
        expect(controller.hasOwner, isTrue);
        expect(service.terminated, [capture.ownerId]);
        rig.termination.complete();
        await _pumpFrames(tester, count: 12);
        await closing;
        expect(controller.hasOwner, isFalse);
        expect(controller.phase, RequestPhase.idle);
        expect(responseSource.isClosed, isTrue);
        expect(service.starts, isEmpty);
        capture.verifyUnchanged();
      },
    );
  }

  for (final (name, title, warning) in [
    (
      'send_and_shield',
      ScreenCopy.sendFromPostQuantumFunds,
      'Transparent addresses and amounts for this vault and 1 recipient, along with amounts moving between pools, are public.',
    ),
    (
      'mixed_recipients',
      ScreenCopy.sendFromPostQuantumFunds,
      'Transparent addresses and amounts for this vault and 1 of 2 recipients, along with amounts moving between pools, are public.',
    ),
    (
      'move_out_send',
      'Send from mixed funds',
      'Transparent addresses and amounts for this vault and 1 recipient are public.',
    ),
    (
      'batch_send',
      ScreenCopy.sendFromPostQuantumFunds,
      'Transparent addresses and amounts for this vault and 2 recipients are public.',
    ),
    (
      'batch_shielding',
      ScreenCopy.withdrawFromPostQuantumFunds,
      ScreenCopy.postQuantumFundsShieldNote,
    ),
    (
      'mixed',
      'Send from mixed funds',
      'Transparent addresses and amounts for this vault and 1 recipient are public.',
    ),
    (
      'send',
      ScreenCopy.sendFromPostQuantumFunds,
      ScreenCopy.postQuantumFundsPaymentNote,
    ),
    (
      'move_in',
      ScreenCopy.moveToPostQuantumFunds,
      ScreenCopy.postQuantumFundsMoveInNote,
    ),
    (
      'move_out',
      ScreenCopy.withdrawFromPostQuantumFunds,
      ScreenCopy.postQuantumFundsMoveOutNote,
    ),
    (
      'shielding',
      ScreenCopy.withdrawFromPostQuantumFunds,
      ScreenCopy.postQuantumFundsShieldNote,
    ),
    (
      'linked_tex',
      ScreenCopy.sendFromPostQuantumFunds,
      ScreenCopy.texPaymentNote,
    ),
    (
      'external_ironwood',
      ScreenCopy.sendFromPostQuantumFunds,
      ScreenCopy.shieldedRecipientPublicSourceDetail,
    ),
  ]) {
    Future<void> checkReview(
      WidgetTester tester,
      CaptureViewport viewport,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundary = GlobalKey();
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) =>
            coinRoundCapture(name)..['operation_id'] = id,
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              walletName: 'Vault 1',
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        ),
      );
      service.emitScanReady(controller.operationId!);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);
      expect(controller.phase, RequestPhase.reviewing);

      final round = (controller.review! as SharedRoundReviewReady).review;
      expect(find.text(title), findsOneWidget);
      if (name == 'batch_send' || name == 'mixed_recipients') {
        expect(round.members, hasLength(2));
        for (var i = 0; i < 2; i++) {
          final row = tester.widget<NavRow>(
            find.ancestor(
              of: vaultControl(VaultSemanticIds.reviewOutputSummary(i)),
              matching: find.byType(NavRow),
            ),
          );
          if (name == 'batch_send') {
            expect(row.subtitle, contains('1 recipient and your own address'));
          }
          // Public rows include classic and post-quantum outputs.
          // The second mixed_recipients transaction is fully shielded.
          expect(
            (row.trailingBelow as PoolBadge).label,
            name == 'mixed_recipients' && i == 1
                ? ScreenCopy.shieldedAddressKind
                : ScreenCopy.mixed,
          );
        }
      }
      if (name == 'move_out') {
        expect(find.text(ScreenCopy.postQuantumAddressKind), findsOneWidget);
      }
      expect(
        find
                .byWidgetPredicate(
                  (widget) => widget is BadgeNote && widget.text == warning,
                )
                .evaluate()
                .isNotEmpty ||
            find.text(warning, findRichText: true).evaluate().isNotEmpty,
        isTrue,
        reason: warning,
      );
      expect(
        tester.widget<AmountHero>(find.byType(AmountHero)).amount,
        formatReviewZecAmount(round.presentation.headlineZat),
      );
      Future<void> showTexRecipient() async {
        final tex = find.text(
          round.members.last.review.review.outputs.single.address,
        );
        final alias = find.text('tmJbFXtRYaUA8L5QL1u3A2mBeLQPGWny9Lz');
        await Scrollable.ensureVisible(tester.element(alias), alignment: 0.7);
        await tester.pumpAndSettle();
        expect(alias.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomLeft(tex).dy,
          lessThan(tester.getTopLeft(alias).dy),
        );
      }

      if (name == 'linked_tex') await showTexRecipient();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'coin-$name',
        viewport: viewport,
        primaryControls: ['Review'],
      );
      if (name == 'move_out_send') {
        final move = vaultControl(VaultSemanticIds.reviewOutputSummary(0));
        await tester.ensureVisible(move);
        await tester.pumpAndSettle();
        await tester.tap(move);
        await tester.pumpAndSettle();
        expect(find.text('Transaction 1 of 2'), findsOneWidget);
        final flow = find.byType(ReviewPoolFlow);
        expect(
          tester
              .widgetList<PoolBadge>(
                find.descendant(of: flow, matching: find.byType(PoolBadge)),
              )
              .map((badge) => badge.label),
          [ScreenCopy.postQuantumAddressKind, ScreenCopy.transparent],
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'coin-$name-member',
          viewport: viewport,
          primaryControls: ['Back to summary'],
        );
      }
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.pump();
      await tester.tap(details);
      await tester.pumpAndSettle();
      if (name == 'mixed_recipients' || name == 'send_and_shield') {
        expect(find.text(warning, findRichText: true), findsOneWidget);
      }
      if (name == 'linked_tex') {
        expect(find.byType(TexPaymentRoute), findsOneWidget);
        await showTexRecipient();
      }
      if (name == 'move_out_send') {
        expect(
          find.text('Inputs · Transparent · Post-quantum'),
          findsOneWidget,
        );
      }
      if (round.members.length > 1) {
        final flow = find.byType(ReviewPoolFlow);
        final label = name == 'mixed'
            ? 'Mixed'
            : ScreenCopy.postQuantumAddressKind;
        expect(
          find.descendant(of: flow, matching: find.text(label)),
          name == 'mixed' ? findsNWidgets(2) : findsOneWidget,
        );
      }
      if (round.hasQuantumSafeInputs) {
        final input = find.byWidgetPredicate(
          (widget) =>
              widget is ReviewInputAddressBadge &&
              widget.kind == ReviewInputAddressKind.postQuantum,
        );
        expect(input, findsWidgets);
        if (round.members.length == 1) {
          await tester.ensureVisible(input.first);
          await tester.pumpAndSettle();
        }
      }
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'coin-$name-details',
        viewport: viewport,
        primaryControls: ['Back to review'],
      );
      expect(tester.takeException(), isNull);
    }

    for (final viewport in [
      captureViewports[1],
      if (name == 'linked_tex') captureViewports[2],
      if (const {
        'mixed',
        'move_out_send',
        'mixed_recipients',
        'send_and_shield',
      }.contains(name))
        captureViewports[0],
    ]) {
      testWidgets(
        'coin capture review and details $name ${viewport.name}',
        (tester) => checkReview(tester, viewport),
      );
    }
  }

  for (final kind in ['migration', 'shielding', 'internal']) {
    testWidgets('transfer details distinguish destination from change: $kind', (
      tester,
    ) async {
      final isShielding = kind == 'shielding';
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        review: kind == 'migration'
            ? _nativeMigrationReview('migration-orchard')
            : null,
        roundReviewBuilder: (id) => switch (kind) {
          'shielding' => shieldingRoundForDisplay(
            service.defaultRoundReview(id),
          ),
          'internal' => internalMoveRoundMembersForDisplay(
            service.defaultRoundReview(id),
            count: 1,
          ),
          _ => service.defaultRoundReview(id),
        },
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: controller.close,
            walletName: 'Vault 1',
            cameraBuilder: _CameraPreview().build,
            presentationService: _PresentationService(),
          ),
        ),
      );
      service.emitScanReady(controller.operationId!);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);
      expect(controller.phase, RequestPhase.reviewing);
      final frozen = controller.review! as SharedRoundReviewReady;
      if (kind == 'internal') {
        expect(find.text(ScreenCopy.reviewInternalMove), findsOneWidget);
      }
      final round = frozen.review;
      final move = isShielding
          ? round.shieldedValueIncreaseZat
          : round.internalOutputZat;
      expect(
        tester.widget<AmountHero>(find.byType(AmountHero)).amount,
        formatReviewZecAmount(move),
      );
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.pump();
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PaymentDetailsScreen>(find.byType(PaymentDetailsScreen))
            .moveZat,
        move,
      );
      final sections = find.descendant(
        of: find.byType(PaymentDetailsScreen),
        matching: find.byType(Section),
      );
      expect(tester.widgetList<Section>(sections).map((s) => s.label), [
        null, // Account and network
        'Pools',
        ScreenCopy.inputs,
        ScreenCopy.outputs,
        ScreenCopy.expiry,
      ]);
      expect(tester.widget<Section>(sections.last).footer, isNull);
      for (var i = 1; i < sections.evaluate().length; i++) {
        final previous = tester.getRect(sections.at(i - 1));
        final current = tester.getRect(sections.at(i));
        expect(
          current.top - previous.bottom,
          closeTo(sectionGap.height!, 0.01),
        );
      }
      final outputs = round.members.single.review.review.outputs
          .where((output) => output.amountZat > 0)
          .toList();
      expect(
        tester
            .widgetList<DetailRow>(
              find.widgetWithText(DetailRow, 'To this vault'),
            )
            .map((row) => row.value),
        outputs.map((output) => formatZat(output.amountZat)),
      );
      expect(find.text('Change'), findsNothing);
      if (isShielding) {
        expect(
          tester
              .widget<DetailRow>(
                find.widgetWithText(DetailRow, 'Shielded value increase'),
              )
              .value,
          formatZat(move),
        );
      }
      for (final output in round.members.single.review.review.outputs.where(
        (output) => output.amountZat > 0,
      )) {
        expect(
          tester
              .widgetList<AddressBlock>(find.byType(AddressBlock))
              .map((block) => block.address),
          contains(output.address),
        );
      }
      await tester.tap(find.text('Back to review'));
      await tester.pumpAndSettle();
      expect(controller.review, same(frozen));
      expect(service.approvals, isEmpty);
      await _closeController(tester, controller);
    });
  }

  testWidgets(
    'single payment memo types share canonical layout and frozen details',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        for (final (fixture, current) in [
          ('text-memo', false),
          ('empty-memo', false),
          ('binary-memo', true),
        ]) {
          final value = rig(nativeReview: _nativeMigrationReview(fixture));
          await _reachReview(tester, value, walletName: 'Vault 1');
          final frozen = value.controller.review! as SharedRoundReviewReady;
          final review = frozen.review.members.single.review.review;
          final output = review.paymentDestinations.single;
          expect(
            output.memo!.kind,
            current
                ? ReviewMemoKind.arbitrary
                : fixture == 'empty-memo'
                ? ReviewMemoKind.empty
                : ReviewMemoKind.text,
          );
          final immutableMemo = output.memo!.hex;
          expect(
            tester
                .getSemantics(
                  find.byKey(const ValueKey('review-action-amount')),
                )
                .label,
            ScreenCopy.actionAmount(
              ScreenCopy.youSend,
              formatZat(output.amountZat),
            ),
          );
          expect(
            find.text('Vault 1 · ${ScreenCopy.zcashTestnet}'),
            findsNothing,
          );

          expect(
            tester.widget<PayeeCard>(find.byType(PayeeCard)).address,
            output.address,
          );
          expect(
            tester.widget<AmountHero>(find.byType(AmountHero)).amount,
            formatReviewZecAmount(output.amountZat),
          );

          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          await tester.tap(details);
          await tester.pumpAndSettle();

          expect(
            tester
                .widget<PaymentDetailsScreen>(find.byType(PaymentDetailsScreen))
                .review,
            same(review),
          );

          _expectPaymentDetailsAccount(tester, 'Vault 1');
          expect(value.controller.review, same(frozen));
          expect(output.memo!.hex, immutableMemo);
          expect(value.finishCalls, 0);
          await tester.tap(find.text('Back to review'));
          await tester.pumpAndSettle();
          expect(value.controller.review, same(frozen));
          expect(value.finishCalls, 0);
          await _closeController(tester, value.controller);
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final viewport in captureViewports) {
    for (final (board, fixture, heading) in [
      ('R2', 'migration-orchard', 'Move to Ironwood'),
      ('R3', 'transparent-output', 'Review payment'),
      ('R4', 'three-mixed-recipients', 'Review payment'),
    ]) {
      testWidgets('special review board $board ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final value = rig(nativeReview: _nativeMigrationReview(fixture));
        await _reachReview(tester, value, walletName: 'Vault 1');
        if (board == 'R2') {
          expect(
            find.textContaining(ScreenCopy.crossPoolAmounts),
            findsOneWidget,
          );
          expect(find.text(heading), findsOneWidget);
          expect(find.byType(DetailsLink), findsOneWidget);
          expect(find.byType(KindChip), findsNothing);
          expect(find.text('Type'), findsNothing);
          expect(find.text('Stays in'), findsOneWidget);
          expect(find.byType(SlideToApprove), findsOneWidget);
          final frozen = value.controller.review! as SharedRoundReviewReady;
          final hero = tester.widget<AmountHero>(find.byType(AmountHero));
          expect(
            hero.amount,
            formatReviewZecAmount(frozen.review.internalOutputZat),
          );
          expect(hero.unit, 'TAZ');
          expect(find.text('Vault 1'), findsOneWidget);
          expect(find.text('Account 0'), findsNothing);
          expect(find.text('Orchard'), findsOneWidget);
          expect(find.text('Ironwood'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('review-pool-direction')),
            findsOneWidget,
          );
        }
        final link = tester.widget<DetailsLink>(find.byType(DetailsLink));
        expect(link.label, ScreenCopy.transactionDetails);
        expect(
          find.text(ScreenCopy.transactionDetailsContents),
          findsOneWidget,
        );
        if (board != 'R2') expect(find.text(heading), findsOneWidget);
        expect(find.text('Review swap deposit'), findsNothing);
        expect(find.text('Fund gift cards'), findsNothing);
        expect(find.text('Refund address · yours'), findsNothing);
        expect(value.finishCalls, 0);
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'special-review-$board',
          viewport: viewport,
          primaryControls: const ['Slide to sign'],
        );
        await _closeController(tester, value.controller);
      });
    }
  }

  for (final viewport in remainingScreenViewports.where(
    (item) => !item.name.startsWith('375'),
  )) {
    for (final (code, title, detail) in [
      (
        'external_sapling_recipient',
        ScreenCopy.externalSaplingRecipientRefusal,
        ScreenCopy.externalSaplingRecipientRefusalDetail,
      ),
      (
        'orchard_inflow',
        ScreenCopy.orchardInflowRefusal,
        ScreenCopy.orchardInflowRefusalDetail,
      ),
      (
        'sapling_new_funds',
        ScreenCopy.saplingNewFundsRefusal,
        ScreenCopy.saplingNewFundsRefusalDetail,
      ),
    ]) {
      testWidgets('Pool refusal $code ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final service = RecordingSharedSpendService()
          ..onStart = (_) async => throw NativeFailure(code);
        service.installChannel();
        final controller = SharedRequestController(
          service,
          camera: _AllowedCamera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(service.dispose);
        addTearDown(controller.dispose);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                onExit: controller.close,
                presentationService: _PresentationService(),
              ),
            ),
          ),
        );
        final start = controller.start();
        await _pumpFrames(tester, count: 12);
        await start;
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(find.text(detail), findsOneWidget);
        expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
        expect(
          tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
          ResultTone.neutral,
        );
        expect(service.approvals, isEmpty);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'pool-refusal-$code',
          viewport: viewport,
          primaryControls: const [ScreenCopy.close],
        );
      });
    }
    for (final (scenario, fixture, title, amount, responseOnly) in [
      ('ironwood', 'sapling-self.json', 'Move to Ironwood', '0.0198', false),
      (
        'consolidation',
        'sapling-consolidation.json',
        'Move Sapling funds',
        '0.0199',
        false,
      ),
      (
        'independent-move-response',
        'sapling-self.json',
        'Move to Ironwood',
        '0.0198',
        true,
      ),
      (
        'payment-external-ironwood',
        'payments/external-ironwood.json',
        'Review payment',
        '0.0198',
        false,
      ),
      (
        'payment-transparent',
        'payments/transparent.json',
        'Review payment',
        '0.01985',
        false,
      ),
      (
        'payment-owned-transparent',
        'payments/owned-transparent.json',
        'Review internal move',
        '0.01985',
        false,
      ),
      (
        'payment-transparent-script-hash',
        'payments/transparent-script-hash.json',
        'Review payment',
        '0.01985',
        false,
      ),
      (
        'independent-payment-response',
        'payments/external-ironwood.json',
        'Review payment',
        '0.0198',
        true,
      ),
      ('collection-recipients', '', 'Review payment', '0.0197', false),
      (
        'collection-transactions',
        '',
        'Review 2 transactions',
        '0.03965',
        false,
      ),
    ]) {
      testWidgets(
        'Sapling $scenario with bound review and response ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final collection = scenario.startsWith('collection-');
          final transactions = scenario == 'collection-transactions';
          final native = collection
              ? saplingCollectionForDisplay(batch: transactions)
              : currentPaymentRound(fixture);
          final raster = jsonDecode(
            File('../fixtures/native-vault/response-display.json')
                .readAsStringSync(),
          ) as Map<String, dynamic>;
          final frame = Map<String, dynamic>.from(
            (raster['frames'] as List).single as Map,
          );
          expect(frame['modules'], contains('1'));
          final service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: (id) => {
              ...native,
              'operation_id': id,
              'review_binding': sharedSpendFixtureHandle,
            },
          )..presentationFrame = frame;
          service.installChannel();
          final controller = SharedRequestController(
            service,
            waitForHiddenFrame: () async {},
            camera: _AllowedCamera(),
            expectedNetwork: SpendNetwork.testnet,
          );
          addTearDown(() async {
            if (controller.hasOwner) await controller.close(terminal: true);
            controller.dispose();
            await service.dispose();
          });
          final boundary = GlobalKey();
          await controller.start();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: SharedRequestScreen(
                  controller: controller,
                  walletName: 'Vault 1',
                  onExit: controller.close,
                  cameraBuilder: _CameraPreview().build,
                  presentationService: _PresentationService(),
                ),
              ),
            ),
          );
          service.emitScanReady(controller.operationId!);
          await _pumpFrames(tester);
          await _finishScanCompletion(tester);
          expect(controller.phase, RequestPhase.reviewing);
          final frozen = controller.review! as SharedRoundReviewReady;
          expect(frozen.review.disclosesSaplingViewing, isTrue);
          const poolWarning = 'Amounts moving between pools are public.';
          void expectNoViewingWarning() {
            expect(find.textContaining('Sapling activity'), findsNothing);
          }

          expectNoViewingWarning();
          if (collection) {
            final spends = frozen.review.members.map(
              (member) => member.review.review,
            );
            final destinations = spends
                .expand((review) => review.paymentDestinations)
                .toList();
            expect(destinations, hasLength(transactions ? 2 : 3));
            expect(
              find.byKey(const ValueKey('vault-caution-card')),
              findsOneWidget,
            );
            expect(find.byType(BadgeNote), findsNothing);
            expect(find.text(title), findsOneWidget);
            final recipientsWarning = transactions
                ? 'The address and amount for 1 recipient'
                : 'The addresses and amounts for 2 recipients';
            expect(
              find.text(
                '$recipientsWarning, along with amounts moving between pools, are public.',
              ),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                  .amountZat,
              destinations
                  .where(
                    (output) => output.role == SpendOutputRole.externalPayment,
                  )
                  .fold<int>(0, (total, output) => total + output.amountZat),
            );
            final hero = find.byKey(const ValueKey('review-action-amount'));
            final caption = tester
                .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                .caption!;
            expect(
              tester
                  .getSemantics(hero)
                  .label
                  .split('\n')
                  .where((line) => line == caption),
              hasLength(1),
            );
            final network = find.widgetWithText(
              DetailRow,
              ScreenCopy.networkLabel,
            );
            final fee = find.widgetWithText(
              DetailRow,
              transactions ? 'Total fees' : 'Tx fee',
            );
            expect(find.text(ScreenCopy.zcashTestnet), findsOneWidget);
            expect(network, findsOneWidget);
            expect(
              tester.widget<DetailRow>(network).value,
              ScreenCopy.zcashTestnet,
            );
            expect(
              find.descendant(
                of: find.ancestor(of: fee, matching: find.byType(Section)),
                matching: network,
              ),
              findsOneWidget,
            );
            expect(
              tester.getBottomLeft(network).dy,
              lessThanOrEqualTo(tester.getTopLeft(fee).dy),
            );
            final leaving = tester.widget<DetailRow>(
              find.widgetWithText(DetailRow, 'Total leaving'),
            );
            expect(leaving.value, formatZat(frozen.review.totalLeavingZat));
            // The verified public count and Sapling disclosure above carry
            // the warning; mixed recipients have no aggregate type chip.
            expect(find.byType(KindChip), findsNothing);
            expect(
              destinations.where(
                (output) => output.pool == SpendPool.transparent,
              ),
              hasLength(transactions ? 1 : 2),
            );
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-$scenario',
              viewport: viewport,
              primaryControls: const [ScreenCopy.slideToSign],
            );
            if (!transactions) {
              final change = find.widgetWithText(DetailRow, 'Change');
              final total = find.widgetWithText(DetailRow, 'Total leaving');
              expect(tester.widget<DetailRow>(change).value, '0 TAZ');
              expect(
                tester.getTopLeft(change).dy,
                greaterThan(
                  tester
                      .getBottomLeft(
                        vaultControl(VaultSemanticIds.reviewOutputSummary(2)),
                      )
                      .dy,
                ),
              );
              expect(
                tester.getTopLeft(total).dy,
                greaterThan(tester.getTopLeft(change).dy),
              );
              await tester.ensureVisible(total);
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'sapling-$scenario-totals',
                viewport: viewport,
                primaryControls: const [ScreenCopy.slideToSign],
              );
            }
            for (final (index, output) in destinations.indexed) {
              final row = vaultControl(
                VaultSemanticIds.reviewOutputSummary(index),
              );
              await tester.ensureVisible(row);
              await tester.pumpAndSettle();
              await tester.tap(row);
              await tester.pumpAndSettle();
              expect(find.byType(SlideToApprove), findsNothing);
              expect(
                tester.widget<AmountHero>(find.byType(AmountHero)).amount,
                formatReviewZecAmount(output.amountZat),
              );
              expect(
                tester.widget<AddressBlock>(find.byType(AddressBlock)).address,
                output.address,
              );
              expect(
                find.text(
                  output.role == SpendOutputRole.ownedExternalPayment
                      ? ScreenCopy.verifiedThisAccount
                      : output.pool == SpendPool.transparent
                      ? ScreenCopy.transparent
                      : ScreenCopy.shieldedAddressKind,
                ),
                findsOneWidget,
              );
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'sapling-$scenario-item-${index + 1}',
                viewport: viewport,
                primaryControls: const ['Back to summary'],
              );
              await tester.tap(find.text('Back to summary'));
              await tester.pumpAndSettle();
              expect(controller.review, same(frozen));
              expect(service.approvals, isEmpty);
            }
            final collectionDetails = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(collectionDetails);
            await tester.pumpAndSettle();
            await tester.tap(collectionDetails);
            await tester.pumpAndSettle();
            expectNoViewingWarning();
            final wallet = find.descendant(
              of: find.byWidgetPredicate(
                (w) => w is PaymentDetailsScreen || w is RoundDetailsScreen,
              ),
              matching: find.text('Vault 1'),
            );
            expect(wallet, findsOneWidget);
            expect(find.textContaining('Account 0'), findsNothing);
            await tester.ensureVisible(wallet);
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-$scenario-details-wallet',
              viewport: viewport,
              primaryControls: [
                transactions ? 'Back to summary' : 'Back to review',
              ],
            );
            await tester.tap(
              find.text(transactions ? 'Back to summary' : 'Back to review'),
            );
            await tester.pumpAndSettle();
            expect(controller.review, same(frozen));
            expect(service.approvals, isEmpty);
            await _closeController(tester, controller);
            return;
          }
          if (scenario.startsWith('payment-') && !responseOnly) {
            final spend = frozen.review.members.single.review.review;
            final output = spend.paymentDestinations.single;
            final outputType = output.pool == SpendPool.transparent
                ? ScreenCopy.transparent
                : ScreenCopy.shieldedAddressKind;
            expect(find.text(title), findsOneWidget);
            // The card names the recipient; a pool tag may repeat the word.
            expect(
              tester
                  .widgetList<PayeeCard>(find.byType(PayeeCard))
                  .map((card) => card.kind),
              // An owned move has no recipient card.
              scenario == 'payment-owned-transparent' ? isEmpty : [outputType],
            );
            expect(spend.externalPaymentZat, output.amountZat);
            expect(
              tester
                  .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                  .amountZat,
              spend.externalPaymentZat,
            );
            expect(
              tester
                  .widget<DetailRow>(
                    find.widgetWithText(DetailRow, 'Total leaving'),
                  )
                  .value,
              formatZat(spend.externalDebitZat),
            );
            expect(
              find.textContaining(ScreenCopy.publicRecipients(1)),
              output.pool == SpendPool.transparent
                  ? findsOneWidget
                  : findsNothing,
            );
            final disclosure = output.pool == SpendPool.ironwood
                ? poolWarning
                : 'The recipient’s address and amount, along with amounts moving between pools, are public.';
            expect(find.text(disclosure), findsOneWidget);
            if (output.pool == SpendPool.ironwood) {
              expect(
                find.byKey(const ValueKey('vault-caution-card')),
                findsOneWidget,
              );
              expect(find.byType(BadgeNote), findsNothing);
            }
            final direction = output.pool == SpendPool.transparent
                ? 'Transparent'
                : 'Ironwood';
            if (scenario == 'payment-owned-transparent') {
              expect(find.byType(KindChip), findsNothing);
              expect(find.text('Stays in'), findsOneWidget);
              expect(find.text(ScreenCopy.transparent), findsWidgets);
            } else {
              final chip = tester.widget<KindChip>(find.byType(KindChip));
              expect(chip.label, 'Sapling to $direction');
              expect(
                chip.tone,
                output.pool == SpendPool.transparent
                    ? ChipTone.warn
                    : ChipTone.neutral,
              );
            }
            expect(
              tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
              scenario == 'payment-owned-transparent'
                  ? 'Slide to move $amount TAZ'
                  : 'Slide to send $amount TAZ',
            );
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-$scenario',
              viewport: viewport,
              primaryControls: const [ScreenCopy.slideToSign],
            );
            final details = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(details);
            await tester.pump();
            await tester.tap(details);
            await tester.pumpAndSettle();
            expectNoViewingWarning();
            expect(find.text('2 notes · Sapling'), findsOneWidget);
            expect(find.text(disclosure), findsOneWidget);
            expect(find.text('Stays shielded'), findsNothing);
            expect(
              find
                  .byType(DetailRow)
                  .evaluate()
                  .where(
                    (entry) =>
                        (entry.widget as DetailRow).label.startsWith('To '),
                  ),
              hasLength(1),
            );
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-details-$scenario',
              viewport: viewport,
              primaryControls: const ['Back to review'],
            );
            final wallet = find.descendant(
              of: find.byWidgetPredicate(
                (w) => w is PaymentDetailsScreen || w is RoundDetailsScreen,
              ),
              matching: find.text('Vault 1'),
            );
            expect(wallet, findsOneWidget);
            expect(find.text('Account 0 · Testnet'), findsNothing);
            await tester.ensureVisible(wallet);
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-details-$scenario-wallet',
              viewport: viewport,
              primaryControls: const ['Back to review'],
            );
            await tester.tap(find.text('Back to review'));
            await tester.pumpAndSettle();
            expect(controller.review, same(frozen));
            expect(service.approvals, isEmpty);
          } else if (!responseOnly) {
            expect(find.text(title), findsOneWidget);
            expect(find.byType(AmountHero), findsOneWidget);
            expect(find.text('Vault 1'), findsOneWidget);
            expect(
              find.text(poolWarning),
              scenario == 'ironwood' ? findsOneWidget : findsNothing,
            );
            expect(
              tester.widget<AmountHero>(find.byType(AmountHero)).amount,
              amount,
            );
            expect(find.byType(DetailsLink), findsOneWidget);
            expect(
              find.byKey(const ValueKey('review-pool-direction')),
              findsOneWidget,
            );
            final link = tester.widget<DetailsLink>(find.byType(DetailsLink));
            expect(link.label, ScreenCopy.transactionDetails);
            expect(
              find.text(ScreenCopy.transactionDetailsContents),
              findsOneWidget,
            );
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-move-$scenario',
              viewport: viewport,
              primaryControls: const [ScreenCopy.slideToSign],
            );
            final details = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(details);
            await tester.pump();
            await tester.tap(details);
            await tester.pumpAndSettle();
            expectNoViewingWarning();
            expect(find.byType(PaymentDetailsScreen), findsOneWidget);
            expect(
              find.descendant(
                of: find.byType(PaymentDetailsScreen),
                matching: find.text(ScreenCopy.transactionDetails),
              ),
              findsOneWidget,
            );
            expect(find.text('Type'), findsNothing);
            expect(
              find.text('Stays shielded'),
              scenario == 'consolidation' ? findsOneWidget : findsNothing,
            );
            expect(
              find.text(poolWarning),
              scenario == 'ironwood' ? findsOneWidget : findsNothing,
            );
            expect(
              find.descendant(
                of: find.byType(PaymentDetailsScreen),
                matching: find.text('Vault 1'),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: find.byType(PaymentDetailsScreen),
                matching: find.text(ScreenCopy.zcashTestnet),
              ),
              findsOneWidget,
            );
            expect(
              find.text('Account 0 · ${ScreenCopy.zcashTestnet}'),
              findsNothing,
            );
            void expectDetail(String label, String value) {
              expect(
                tester
                    .widget<DetailRow>(
                      find.descendant(
                        of: find.byType(PaymentDetailsScreen),
                        matching: find.widgetWithText(DetailRow, label),
                      ),
                    )
                    .value,
                value,
              );
            }

            expectDetail('2 notes · Sapling', '0.02 TAZ');
            expectDetail('To this vault', '$amount TAZ');
            expect(find.widgetWithText(DetailRow, 'Change'), findsNothing);
            for (final output
                in frozen.review.members.single.review.review.outputs.where(
                  (output) => output.amountZat > 0,
                )) {
              expect(
                tester
                    .widgetList<AddressBlock>(find.byType(AddressBlock))
                    .map((block) => block.address),
                contains(output.address),
              );
            }
            expectDetail(
              'Fee',
              scenario == 'ironwood' ? '0.0002 TAZ' : '0.0001 TAZ',
            );
            expectDetail('Expires at block', '4,134,060');
            final exactOutputs =
                frozen.review.members.single.review.review.outputs;
            Finder outputRow(int index) =>
                find.byKey(ValueKey('verified-value-output-detail-$index'));
            for (final (index, _) in exactOutputs.indexed) {
              expect(outputRow(index), findsNothing);
            }
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-inputs-$scenario',
              viewport: viewport,
              primaryControls: const ['Back to review'],
            );
            if (viewport.textScale > 1) {
              await tester.ensureVisible(find.text('Expires at block'));
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'sapling-details-scroll-$scenario',
                viewport: viewport,
                primaryControls: const ['Back to review'],
              );
            }
            expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
            await tester.tap(find.text('Back to review'));
            await tester.pumpAndSettle();
            expect(controller.review, same(frozen));
            expect(service.approvals, isEmpty);
          } else {
            expect(find.text(poolWarning), findsOneWidget);
          }
          await controller.approve();
          await _pumpFrames(tester, count: 12);
          await tester.pump(const Duration(milliseconds: 180));
          expect(controller.phase, RequestPhase.responded);
          expect(controller.response?.id, controller.operationId);
          expect(controller.hasOwner, isTrue);
          expect(controller.canRedisplayResponse, isFalse);
          expect(
            vaultControl(VaultSemanticIds.actionScanNextRequest),
            findsNothing,
          );
          expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
          final warning = find.text(ScreenCopy.saplingResponseWarning);
          expect(warning, findsOneWidget);
          expect(find.text(ScreenCopy.responseInstruction), findsNothing);
          if (scenario == 'independent-payment-response') {
            expect(controller.review, same(frozen));
            expect(
              find.widgetWithText(VaultStatusTitle, ScreenCopy.scanResponse),
              findsNothing,
            );
            expect(
              find.byWidgetPredicate(
                (widget) =>
                    widget is BalancedText &&
                    widget.data == ScreenCopy.saplingResponseWarning,
              ),
              findsOneWidget,
            );
            final responseScroll = tester.widget<SingleChildScrollView>(
              find.byKey(const ValueKey('shared-request-scroll')),
            );
            expect(
              responseScroll.padding,
              const EdgeInsets.fromLTRB(24, 8, 24, 8),
            );
            expect(
              vaultControl(VaultSemanticIds.actionScanNextRequest),
              findsNothing,
            );
            expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
            expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
            expect(service.approvals, hasLength(1));
          }

          final qr = find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          );
          for (var tick = 0; tick < 10 && qr.evaluate().isEmpty; tick++) {
            await tester.pump(const Duration(milliseconds: 1));
          }
          expect(qr, findsOneWidget);
          Future<void> checkResponseLayout() async {
            final viewportRect = tester.getRect(
              find.byKey(const ValueKey('shared-request-scroll')),
            );
            final plate = tester.getRect(
              find.byKey(const ValueKey('qr-plate-square')),
            );
            expect(plate.intersect(viewportRect), plate);
            await tester.ensureVisible(warning);
            await _pumpFrames(tester);
            expect(warning.hitTestable(), findsOneWidget);
            final caption = tester.getRect(warning);
            expect(caption.intersect(viewportRect), caption);
          }

          if (viewport.textScale > 1 && scenario != 'consolidation') {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-response-qr-$scenario',
              viewport: viewport,
              primaryControls: const [ScreenCopy.done],
            );
          }
          await checkResponseLayout();
          expect(find.byType(BadgeNote), findsNothing);
          expect(find.textContaining(' public'), findsNothing);
          if (scenario != 'consolidation') {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'sapling-response-$scenario',
              viewport: viewport,
              primaryControls: const [ScreenCopy.done],
              evidence: {
                'currentReviewFixture': fixture,
                'syntheticPresentationOnly': true,
              },
            );
          }
          await controller.hideResponse();
          await _pumpFrames(tester);
          expect(qr, findsNothing);
          expectNoViewingWarning();
          if (scenario == 'independent-payment-response') {
            await controller.redisplayResponse();
            await _pumpFrames(tester, count: 12);
            expect(controller.review, same(frozen));
            expect(service.approvals, hasLength(1));
            expect(qr, findsOneWidget);
            expect(warning, findsOneWidget);
            expect(find.text(ScreenCopy.responseInstruction), findsNothing);
            await checkResponseLayout();
            controller.onLifecycle(AppLifecycleState.paused);
            await _pumpFrames(tester);
            expect(controller.response, isNull);
            expect(service.terminated, hasLength(1));
          }
          await _closeController(tester, controller);
        },
      );
    }
  }

  for (final viewport in remainingScreenViewports.where(
    (item) => !item.name.startsWith('375'),
  )) {
    for (final oneTime in [false, true]) {
      testWidgets('fidelity payment oneTime=$oneTime ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        tester.platformDispatcher.platformBrightnessTestValue =
            viewport.brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final value = rig(
          captureOverlay: true,
          nativeReview: oneTime
              ? ((jsonDecode(
                      File(
                        '../fixtures/app/signing_round_one_time_mixed_review.json',
                      ).readAsStringSync(),
                    ) as Map)['content']['members'][0]['review']
                    as Map<String, dynamic>)
              : null,
        );
        await _reachReview(tester, value, walletName: 'Vault 1');
        const title = ScreenCopy.reviewPayment;
        expect(find.text(title), findsOneWidget);
        final titleParagraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(title),
            matching: find.byType(RichText),
          ),
        );
        expect(titleParagraph.didExceedMaxLines, isFalse);
        expect(
          titleParagraph.textScaler.scale(16),
          closeTo(viewport.textScale * 16, .01),
        );
        final titleBoxes = titleParagraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: title.length),
        );
        expect(titleBoxes, isNotEmpty);
        for (final box in titleBoxes) {
          expect(box.right, lessThanOrEqualTo(titleParagraph.size.width + .01));
          expect(
            box.bottom,
            lessThanOrEqualTo(titleParagraph.size.height + .01),
          );
        }
        expect(find.text('Type'), findsNothing);
        expect(find.byType(KindChip), findsNothing);
        if (oneTime) {
          expect(
            find.text('Vault 1 · ${ScreenCopy.zcashTestnet}'),
            findsNothing,
          );
          final hero = find.byKey(const ValueKey('review-action-amount'));
          expect(tester.getSemantics(hero).label, isNot(contains('Vault 1')));
          expect(
            tester.getRect(hero).bottom,
            lessThanOrEqualTo(
              tester.getTopLeft(find.byType(SlideToApprove)).dy,
            ),
          );
          expect(find.text('One-time address'), findsNothing);
          expect(find.text('Experimental'), findsNothing);
        }
        final frozen = value.controller.review! as SharedRoundReviewReady;
        final review = frozen.review.members.single.review.review;
        final recipient = review.payments.single;
        expect(find.text(ScreenCopy.shieldedAddressKind), findsOneWidget);
        expect(find.text(ScreenCopy.unifiedAddress), findsNothing);
        expect(
          tester.widget<AddressBlock>(find.byType(AddressBlock)).address,
          recipient.address,
        );
        final address = tester.widget<Text>(find.text(recipient.address));
        expect(address.style?.fontSize, 17);
        expect(
          address.semanticsLabel,
          ScreenCopy.fullAddress(recipient.address),
        );
        final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        final name = oneTime ? 'one-time' : 'ordinary';
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'fidelity-$name-review',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          ],
        );
        await tester.ensureVisible(details);
        await tester.pumpAndSettle();
        await tester.tap(details);
        await tester.pumpAndSettle();
        _expectPaymentDetailsAccount(tester, 'Vault 1');
        expect(find.byType(PaymentDetailsScreen), findsOneWidget);
        expect(find.text('Experimental'), findsNothing);
        final inputBadge = find.byWidgetPredicate(
          (widget) =>
              widget is ReviewInputAddressBadge &&
              widget.kind == ReviewInputAddressKind.oneTime,
        );
        expect(inputBadge, oneTime ? findsOneWidget : findsNothing);
        if (oneTime) expect(find.text('Refund address'), findsOneWidget);
        expect(find.text('Pools'), findsOneWidget);
        expect(find.byType(SlideToApprove).hitTestable(), findsNothing);
        expect(
          find.text('To ${compactReviewAddress(recipient.address)}'),
          findsOneWidget,
        );
        expect(find.text('Notes · Ironwood'), findsNothing);
        final shieldedNotes = review.inputs
            .where(
              (input) =>
                  input.pool == SpendPool.ironwood &&
                  input.authorization == SpendInputAuthorization.required,
            )
            .length;
        expect(shieldedNotes, greaterThan(0));
        expect(
          find.text(
            '$shieldedNotes ${shieldedNotes == 1 ? 'note' : 'notes'} · Ironwood',
          ),
          findsOneWidget,
        );
        final staysShielded = find.text('Stays shielded');
        final hasTransparent =
            review.transparentInputs.isNotEmpty ||
            review.outputs.any(
              (output) => output.pool == SpendPool.transparent,
            );
        expect(staysShielded, hasTransparent ? findsNothing : findsOneWidget);
        if (!hasTransparent) {
          final check = tester.widget<Icon>(find.byIcon(VaultIcons.okFill));
          expect(check.color, tester.element(staysShielded).colors.ok);
        }
        expect(value.controller.review, same(frozen));
        expect(value.finishCalls, 0);
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'fidelity-$name-details',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: ['Back to review'],
        );
        if (oneTime) {
          await tester.ensureVisible(
            find.widgetWithText(DetailRow, 'Input 2 · Ironwood'),
          );
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'fidelity-one-time-details-inputs',
            viewport: viewport,
            devicePixelRatio: 3,
            primaryControls: ['Back to review'],
          );
        }
        await tester.tap(find.text('Back to review'));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(value.controller.review, same(frozen));
        expect(value.finishCalls, 0);
        await tester.ensureVisible(details);
        await tester.pumpAndSettle();
        await tester.tap(details);
        await tester.pumpAndSettle();
        await value.controller.close(
          message: SharedRequestController.expiredMessage,
        );
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsNothing);
        expect(find.text('Review expired'), findsOneWidget);
        expect(
          find.text('Scan the request again to start a new review.'),
          findsOneWidget,
        );
        expect(value.finishCalls, 0);
      });
    }
  }

  if (const bool.fromEnvironment('VAULT2087_NET_CAPTURE')) {
    for (final viewport in captureViewports) {
      for (final (direction, pool) in [
        ('positive', SpendPool.orchard),
        ('negative', SpendPool.ironwood),
      ]) {
        testWidgets('2087 pool net $direction ${viewport.name}', (
          tester,
        ) async {
          configureCaptureViewport(
            tester,
            viewport,
            safeArea: true,
            devicePixelRatio: 3,
          );
          final value = rig(
            nativeReview: _nativeMigrationReview('mixed-pools'),
            captureOverlay: true,
          );
          await _reachReview(tester, value);
          final review = (value.controller.review! as SharedRoundReviewReady)
              .review
              .members
              .single
              .review
              .review;
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.reviewTransactionDetails),
          );
          await tester.pump();
          await tester.tap(
            vaultControl(VaultSemanticIds.reviewTransactionDetails),
          );
          await tester.pumpAndSettle();
          final row = find.byKey(
            ValueKey('single-send-funding-${pool.name}-net'),
          );
          await Scrollable.ensureVisible(tester.element(row), alignment: .45);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: row, matching: find.text('Net')),
            findsOneWidget,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'pool-net-$direction',
            viewport: viewport,
            devicePixelRatio: 3,
            primaryControls: const [ScreenCopy.close],
            evidence: {
              'actualTransactionDetailsSheet': true,
              'presentationOnly': true,
              'fixture': 'mixed-pools via SharedRequestScreen',
              'pool': pool.name,
              'netZat': review.poolBalances
                  .singleWhere((b) => b.pool == pool)
                  .netZat,
              'feeZat': review.feeZat,
            },
          );
          await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
          await tester.pumpAndSettle();
          await _closeController(tester, value.controller);
        });
      }
    }
  }

  void expectRequestBodyTop(
    WidgetTester tester, {
    required double bottom,
    double top = 20,
    double inset = 24,
  }) {
    final finder = find.byKey(const ValueKey('shared-request-scroll'));
    final scroll = tester.widget<SingleChildScrollView>(finder);
    final padding = scroll.padding! as EdgeInsets;
    expect(padding, EdgeInsets.fromLTRB(inset, top, inset, bottom));
    final content = scroll.child! as Container;
    expect(
      content.constraints!.minHeight,
      closeTo(tester.getSize(finder).height - top - bottom, .01),
    );
  }

  for (final viewport in remainingScreenViewports) {
    testWidgets('request permission page ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final semantics = tester.ensureSemantics();
      final value = rig(permissionCamera: _DeniedCamera());
      await value.controller.start();
      var settingsCalls = 0;
      await _mountScreen(
        tester,
        value,
        onOpenApplicationSettings: () async {
          settingsCalls++;
        },
      );
      expect(value.controller.phase, RequestPhase.idle);
      expect(
        value.controller.message?.code,
        ControllerMessageCode.cameraPermissionRequired,
      );
      expect(find.byType(SharedScanPresentation), findsOneWidget);
      expect(find.byType(VaultStatusBlock), findsNothing);
      expect(find.byType(ResultBadge), findsNothing);
      expect(find.text(ScreenCopy.allowCameraToScan), findsOneWidget);
      expect(find.text(ScreenCopy.cameraSettingsGuidance), findsOneWidget);
      final close = vaultControl(VaultSemanticIds.requestCancel);
      expect(
        tester
            .getSemantics(
              find.descendant(of: close, matching: find.byType(IconButton)),
            )
            .getSemanticsData()
            .label,
        ScreenCopy.close,
      );
      final button = close;
      expect(tester.getSize(button), const Size(48, 48));
      final style = tester
          .widget<Text>(find.text(ScreenCopy.allowCameraToScan))
          .style!;
      final headingContext = tester.element(
        find.text(ScreenCopy.allowCameraToScan),
      );
      expect(style.fontFamily, headingContext.type.title2.fontFamily);
      expect(style.fontSize, headingContext.type.title2.fontSize);
      expect(style.height, headingContext.type.title2.height);
      expect(close.hitTestable(), findsOneWidget);

      if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'request-camera-denied',
          viewport: viewport,
          primaryControls: ['Open Settings', ScreenCopy.close],
        );
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        if (scroll.position.maxScrollExtent > 0) {
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'request-camera-denied-bottom',
            viewport: viewport,
            primaryControls: ['Open Settings', ScreenCopy.close],
          );
        }
      }
      final settings = vaultControl(VaultSemanticIds.actionOpenSettings);
      await tester.ensureVisible(settings);
      await tester.pump();
      await tester.tap(settings);
      await _pumpFrames(tester);
      expect(settingsCalls, 1);
      await tester.tap(button);
      await _pumpFrames(tester);
      expect(value.exitCalls, 1);
      expect(value.exitCompleted, isTrue);
      expect(value.controller.hasOwner, isFalse);
      semantics.dispose();
    });
  }

  testWidgets(
    'request permission waiting keeps one future and Close cancels its exact owner',
    (tester) async {
      final camera = _PendingCamera();
      final value = rig(permissionCamera: camera);
      final starting = value.controller.start();
      await _mountScreen(tester, value);
      expect(value.controller.phase, RequestPhase.permission);
      expect(find.text(ScreenCopy.scanRequest), findsOneWidget);
      expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
      expect(find.text(ScreenCopy.allowCameraAccess), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionRetry), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionCloseRequest), findsNothing);
      expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
      await _pumpFrames(tester);
      expect(camera.requests, 1);
      await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
      await _pumpFrames(tester);
      expect(value.exitCalls, 1);
      camera.reply.complete(true);
      await starting;
      await _pumpFrames(tester);
      expect(camera.requests, 1);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.phase, RequestPhase.idle);
      expect(tester.takeException(), isNull);
    },
  );

  for (final code in [
    ControllerMessageCode.cameraAccessReturnAndRetry,
    ControllerMessageCode.cameraAccessRetry,
    ControllerMessageCode.applicationSettingsOpenFailed,
  ]) {
    testWidgets(
      'request access failure remains on the permission page: $code',
      (tester) async {
        final value = rig(permissionCamera: _DeniedCamera());
        value.controller.message = ControllerMessage(code);
        await _mountScreen(
          tester,
          value,
          onOpenApplicationSettings: () async {},
        );
        expect(find.byType(SharedScanPresentation), findsOneWidget);
        expect(find.byType(VaultStatusBlock), findsNothing);
        expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
        expect(
          find.text(controllerMessageText(ControllerMessage(code))),
          findsOneWidget,
        );
        expect(vaultControl(VaultSemanticIds.actionOpenSettings), findsNothing);
        expect(vaultControl(VaultSemanticIds.actionCloseRequest), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.reviewSupportDetails),
          findsNothing,
        );
        expect(vaultControl(VaultSemanticIds.requestCancel), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionRetry));
        await _pumpFrames(tester);
        expect(
          value.controller.message?.code,
          ControllerMessageCode.cameraPermissionRequired,
        );
      },
    );
  }

  testWidgets(
    'selected camera start failure reuses the request permission form and retry callback',
    (tester) async {
      final value = rig();
      await value.controller.start();
      await _mountScreen(tester, value);
      final previousId = value.controller.operationId!;
      final handle = value.controller.stableScanHandle!;
      value.controller.acceptSelectedCameraResult(previousId, handle, {
        'ok': false,
        'error': 'camera_start_failed',
      });
      await _pumpFrames(tester);
      expect(value.controller.hasCleanupFault, isFalse);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.phase, RequestPhase.idle);
      expect(
        value.controller.message?.code,
        ControllerMessageCode.cameraAccessRetry,
      );
      expect(find.text(ScreenCopy.scanRequest), findsOneWidget);
      expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionCloseRequest), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.actionRetry));
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.scanning);
      expect(value.controller.operationId, isNot(previousId));
      await _closeController(tester, value.controller);
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in captureViewports) {
    testWidgets('common request review and approval spacing ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await _reachReview(tester, value);
      expectRequestBodyTop(tester, bottom: 40, top: 16);
      final frozen = value.controller.review;
      final signing = value.controller.approve();
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(value.controller.review, same(frozen));
      expectRequestBodyTop(tester, bottom: 40, top: 16);
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        ...responseSchedule(1),
      });
      await signing;
      await _pumpFrames(tester, count: 8);
      expect(value.controller.phase, RequestPhase.responded);
      expectRequestBodyTop(tester, bottom: 8, top: 8);
      final code = tester.getRect(
        find.byKey(const ValueKey('qr-plate-square')),
      );
      final viewportRect = tester.getRect(find.byType(Scrollable).first);
      expect(
        code.width,
        viewport.textScale == 1 ? 327 : lessThanOrEqualTo(272),
      );
      expect(code.height, code.width);
      expect(code.center.dx, closeTo(viewportRect.center.dx, .01));
      if (viewport.textScale == 1) {
        final scroll = tester.widget<SingleChildScrollView>(
          find.byKey(const ValueKey('shared-request-scroll')),
        );
        expect(scroll.controller!.position.maxScrollExtent, 0);
      }
      await _closeController(tester, value.controller);
    });

    for (final memberCount in [1, 2]) {
      testWidgets(
        'common request voting spacing members=$memberCount ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final boundary = GlobalKey();
          late RecordingSharedSpendService service;
          service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: (id) =>
                service.votingRoundReview(id, memberCount: memberCount),
          )..installChannel();
          final controller = SharedRequestController(
            service,
            waitForHiddenFrame: () async {},
            camera: _AllowedCamera(),
          );
          addTearDown(() async {
            if (controller.hasOwner) await controller.close(terminal: true);
            controller.dispose();
            await service.dispose();
          });
          await controller.start();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: SharedRequestScreen(
                  controller: controller,
                  onExit: controller.close,
                  cameraBuilder: _CameraPreview().build,
                  presentationService: _PresentationService(),
                ),
              ),
            ),
          );
          service.emitScanReady(controller.operationId!);
          await _pumpFrames(tester);
          await _finishScanCompletion(tester);
          expect(find.text('Sign vote'), findsOneWidget);
          expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
          expectRequestBodyTop(tester, bottom: 40, top: 16);
          expect(find.text('Type'), findsNothing);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'voting-$memberCount-review',
            viewport: viewport,
            primaryControls: const ['Slide to approve', 'Delegation details'],
          );
          final frozen = controller.review;
          final details = vaultControl(
            VaultSemanticIds.reviewDelegationDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.byType(RoundDetailsScreen), findsOneWidget);
          expect(find.text('Type'), findsNothing);
          expect(find.text('Type'), findsNothing);
          expect(controller.review, same(frozen));
          expect(service.approvals, isEmpty);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'voting-$memberCount-details',
            viewport: viewport,
            primaryControls: const ['Back to review'],
          );
          await tester.tap(find.text('Back to review'));
          await tester.pumpAndSettle();
          expect(find.text('Sign vote'), findsOneWidget);
          expect(controller.review, same(frozen));
          expect(service.approvals, isEmpty);
          await _closeController(tester, controller);
        },
      );
    }
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'same-request dependencies stay in details without cross-request progress $scale',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'context',
          size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) =>
              _sameRoundLinkedTexReview(service.defaultRoundReview(id)),
        )..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        final finish = Completer<void>();
        service.onFinish = (id, binding) async {
          await finish.future;
          return service.response(id, binding);
        };
        await controller.start();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _pumpFrames(tester);
        await _finishScanCompletion(tester);
        expect(controller.phase, RequestPhase.reviewing);
        void expectContext() {
          expect(
            find.byKey(const ValueKey('review-request-subtitle')),
            findsNothing,
          );
          expect(find.text('Request 2 of 2'), findsNothing);
          expect(find.text(ScreenCopy.linkedSequence), findsNothing);
          expect(
            find.byKey(const ValueKey('verified-value-source')),
            findsOneWidget,
          );
          final review = (controller.review as SharedRoundReviewReady).review;
          expect(review.memberCount, 2);
          expect(review.members.map((member) => member.ordinal), [0, 1]);
          expect(review.intermediates, isNotEmpty);
          expect(find.text(' · ${ScreenCopy.zcashTestnet}'), findsNothing);
        }

        expectContext();
        final frozen = controller.review;
        final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        await tester.ensureVisible(details);
        await tester.pump();
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<RoundDetailsScreen>(find.byType(RoundDetailsScreen))
              .round,
          same((frozen! as SharedRoundReviewReady).review),
        );
        expect(find.text('Change'), findsNothing);
        expect(service.approvals, isEmpty);
        await tester.tap(find.text('Back to review'));
        await tester.pumpAndSettle();
        expect(controller.review, same(frozen));
        final reviewScroll = Scrollable.of(
          tester.element(find.byKey(const ValueKey('verified-value-source'))),
        );
        reviewScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        expectContext();
        final signing = controller.approve();
        await _pumpFrames(tester);
        expect(controller.phase, RequestPhase.authorizing);
        expect(controller.review, same(frozen));
        expectContext();
        finish.complete();
        await signing;
        await _pumpFrames(tester);
        expect(controller.phase, RequestPhase.responded);
        expect(find.text(ScreenCopy.signed), findsOneWidget);
        expect(find.text('Signed 2 of 2'), findsNothing);
        expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
        expect(
          vaultControl(VaultSemanticIds.actionScanNextRequest),
          findsNothing,
        );
        await _closeController(tester, controller);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final count in [2, 3]) {
    testWidgets('$count-member shielding uses the verified aggregate', (
      tester,
    ) async {
      const viewport = (
        name: '390-light',
        size: Size(390, 844),
        textScale: 1.0,
        brightness: Brightness.light,
      );
      if (_vault2090FinancialCapture) {
        configureCaptureViewport(tester, viewport, safeArea: true);
      }
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => shieldingRoundMembersForDisplay(
          service.defaultRoundReview(id),
          count: count,
        ),
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        ),
      );
      service.emitScanReady(controller.operationId!);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);
      final round = (controller.review! as SharedRoundReviewReady).review;
      final amount = formatReviewZecAmount(round.shieldedValueIncreaseZat);
      final approvalLabel = ScreenCopy.slideTo(
        ScreenCopy.protectAmountVerb(amount),
      );

      expect(round.allMembersShielding, isTrue);
      expect(round.shieldedValueIncreaseZat, count * 90000);
      expect(find.text(ScreenCopy.transactionDetailsContents), findsOneWidget);
      expect(
        tester
            .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
            .action,
        ScreenCopy.youShield,
      );
      expect(tester.widget<AmountHero>(find.byType(AmountHero)).amount, amount);
      expect(find.text(ScreenCopy.transactionCount(count)), findsOneWidget);
      expect(
        find.textContaining(ScreenCopy.transparentAmounts),
        findsOneWidget,
      );
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        approvalLabel,
      );
      expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
      if (_vault2090FinancialCapture) {
        await _captureFinancialShieldingSegments(
          tester,
          boundaryKey: boundary,
          viewport: viewport,
          memberCount: count,
          shieldedValueIncreaseZat: round.shieldedValueIncreaseZat,
          approvalLabel: approvalLabel,
        );
      }
      await _closeController(tester, controller);
    });
  }

  if (_vault2090FinancialCapture) {
    for (final viewport in captureViewports.where(
      (candidate) => candidate.name != '390-light',
    )) {
      for (final count in [2, 3]) {
        testWidgets('capture $count-member shielding ${viewport.name}', (
          tester,
        ) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          late RecordingSharedSpendService service;
          service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: (id) => shieldingRoundMembersForDisplay(
              service.defaultRoundReview(id),
              count: count,
            ),
          )..installChannel();
          final controller = SharedRequestController(
            service,
            waitForHiddenFrame: () async {},
            camera: _AllowedCamera(),
          );
          addTearDown(() async {
            if (controller.hasOwner) {
              await controller.close(terminal: true);
            }
            controller.dispose();
            await service.dispose();
          });
          await controller.start();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: buildAppTheme(Brightness.light),
                darkTheme: buildAppTheme(Brightness.dark),
                themeMode: ThemeMode.system,
                home: SharedRequestScreen(
                  controller: controller,
                  onExit: controller.close,
                  cameraBuilder: _CameraPreview().build,
                  presentationService: _PresentationService(),
                ),
              ),
            ),
          );
          service.emitScanReady(controller.operationId!);
          await _pumpFrames(tester);
          await _finishScanCompletion(tester);
          expect(controller.phase, RequestPhase.reviewing);
          final round = (controller.review! as SharedRoundReviewReady).review;
          final amount = formatReviewZecAmount(round.shieldedValueIncreaseZat);
          final approvalLabel = ScreenCopy.slideTo(
            ScreenCopy.protectAmountVerb(amount),
          );

          expect(round.allMembersShielding, isTrue);
          expect(find.text(ScreenCopy.youShield), findsOneWidget);
          expect(
            find.textContaining(ScreenCopy.transparentAmounts),
            findsOneWidget,
          );
          expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
          await _captureFinancialShieldingSegments(
            tester,
            boundaryKey: boundary,
            viewport: viewport,
            memberCount: count,
            shieldedValueIncreaseZat: round.shieldedValueIncreaseZat,
            approvalLabel: approvalLabel,
          );
          await _closeController(tester, controller);
        });
      }
    }
  }

  for (final (finalRole, transparentFunding) in [
    ('external_payment', false),
    ('external_payment', true),
    ('owned_internal', false),
  ]) {
    testWidgets(
      'same-round linked TEX excludes intermediate funding for $finalRole '
      'with ${transparentFunding ? 'transparent' : 'shielded'} funds',
      (tester) async {
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => _sameRoundLinkedTexReview(
            service.defaultRoundReview(id),
            finalRole: finalRole,
            transparentFunding: transparentFunding,
          ),
        )..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: _CameraPreview().build,
              presentationService: _PresentationService(),
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _pumpFrames(tester);
        await _finishScanCompletion(tester);

        final round = (controller.review! as SharedRoundReviewReady).review;
        final rawMemberPaymentZat = round.members.fold<int>(
          0,
          (sum, member) => sum + member.review.review.externalPaymentZat,
        );
        final internalDestination = finalRole == 'owned_internal';
        final approvalLabel = internalDestination
            ? 'Slide to move 0.001 TAZ'
            : 'Slide to send 0.001 TAZ';

        expect(rawMemberPaymentZat, internalDestination ? 110000 : 210000);
        expect(
          find.text(ScreenCopy.transactionDetailsContents),
          findsOneWidget,
        );
        expect(round.intermediates, hasLength(1));
        expect(round.intermediates.single.parentOrdinal, 0);
        expect(round.intermediates.single.pool, SpendPool.transparent);
        expect(round.intermediates.single.actionIndex, 0);
        expect(round.intermediates.single.valueZat, 110000);
        expect(round.hasExternalPayment, !internalDestination);
        expect(
          tester.widget<AmountHero>(find.byType(AmountHero)).amount,
          '0.001',
        );
        if (internalDestination) {
          expect(round.allMembersInternalMove, isTrue);
          expect(round.internalOutputZat, 100000);
          expect(
            tester
                .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                .action,
            ScreenCopy.youMove,
          );
        }
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          approvalLabel,
        );
        expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
        expect(find.text('Slide to send 0.0021 TAZ'), findsNothing);
        final frozen = controller.review;
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.reviewTransactionDetails),
        );
        await tester.pump();
        await tester.tap(
          vaultControl(VaultSemanticIds.reviewTransactionDetails),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RoundDetailsScreen), findsOneWidget);
        if (internalDestination) {
          expect(find.byType(TexPaymentRoute), findsNothing);
          expect(
            find.text('Spent from an earlier transaction'),
            findsOneWidget,
          );
          expect(find.text('To a later transaction'), findsOneWidget);
        } else {
          expect(find.byType(TexPaymentRoute), findsOneWidget);
          expect(find.text('Spent from an earlier transaction'), findsNothing);
          expect(find.text('To a later transaction'), findsNothing);
          expect(
            find.text('Transfer output 1 funds the payment.'),
            findsOneWidget,
          );
          expect(
            find.text('Mixed'),
            transparentFunding ? findsNothing : findsOneWidget,
          );
          expect(
            find.textContaining('moving between pools'),
            transparentFunding ? findsNothing : findsOneWidget,
          );
          expect(find.text('TEX address'), findsOneWidget);
          expect(find.text('0.0011 TAZ'), findsOneWidget);
          expect(find.text('0.0012 TAZ'), findsNWidgets(2));
          for (final label in [
            'Vault funds, 0.0012 TAZ',
            'Transfer fee, 0.0001 TAZ',
            'Temporary address, 0.0011 TAZ',
            'Payment fee, 0.0001 TAZ',
            'Recipient, 0.001 TAZ',
          ]) {
            expect(find.bySemanticsLabel(label), findsOneWidget);
          }
          expect(find.widgetWithText(DetailRow, '0.0002 TAZ'), findsOneWidget);
          expect(find.text('Network fee'), findsOneWidget);
        }
        expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
        final addresses = tester
            .widgetList<AddressBlock>(find.byType(AddressBlock))
            .map((block) => block.address)
            .toList();
        for (final member in round.members) {
          for (final output in member.review.review.outputs.where(
            (output) => output.amountZat > 0,
          )) {
            expect(addresses, contains(output.address));
          }
        }
        await tester.tap(find.text('Back to review'));
        await tester.pumpAndSettle();
        expect(controller.review, same(frozen));
        expect(service.approvals, isEmpty);
        await _closeController(tester, controller);
      },
    );
  }

  for (final transparent in [false, true]) {
    testWidgets(
      'TEX route keeps ${transparent ? 'transparent' : 'shielded'} transfer change separate',
      (tester) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source = _linkedTexReviewWithTransferChange(
          service.defaultRoundReview(sharedSpendFixtureHandle),
          transparentFunding: transparent,
        );
        final change = _transferChangeAddress;
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: sharedSpendFixtureHandle,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RoundDetailsScreen(
              round: round,
              walletName: 'Vault 1',
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Transfer output 2 funds the payment.'),
          findsOneWidget,
        );
        expect(find.text('Change'), findsOneWidget);
        expect(find.text('0.0005 TAZ'), findsOneWidget);
        expect(find.text('0.0012 TAZ'), findsNWidgets(2));
        final blocks = tester
            .widgetList<AddressBlock>(find.byType(AddressBlock))
            .toList();
        expect(blocks.map((block) => block.address), [
          'tm${'1' * 33}',
          _testnetTex,
          _testnetTransparent,
          change,
        ]);
        for (final (index, kind) in [
          'Transparent, yours',
          'TEX address',
        ].indexed) {
          await tester.ensureVisible(find.byType(AddressBlock).at(index));
          await tester.pumpAndSettle();
          final full = ScreenCopy.fullAddress(blocks[index].address);
          expect(
            find.bySemanticsLabel(RegExp(RegExp.escape('$kind, $full'))),
            findsOneWidget,
          );
        }
      },
    );
  }

  for (final unusual in [false, true]) {
    testWidgets(
      'linked TEX decision review shows transfer change unusual=$unusual',
      (tester) async {
        const viewport = (
          name: '390-light',
          size: Size(390, 844),
          textScale: 1.0,
          brightness: Brightness.light,
        );
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => _linkedTexReviewWithTransferChange(
            service.defaultRoundReview(id),
            changeIndexUnusual: unusual,
          ),
        )..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                onExit: controller.close,
                cameraBuilder: _CameraPreview().build,
                presentationService: _PresentationService(),
              ),
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _pumpFrames(tester);
        await _finishScanCompletion(tester);
        expect(controller.phase, RequestPhase.reviewing);
        // Capture first so the same test records the pre-fix surface.
        if (unusual) {
          final scroll = Scrollable.of(
            tester.element(find.byKey(const ValueKey('verified-value-source'))),
          );
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'linked-tex-change-review',
            viewport: viewport,
            primaryControls: const ['Slide to approve', 'Transaction details'],
          );
        }
        final review = (controller.review! as SharedRoundReviewReady).review;
        expect(review.intermediates, isNotEmpty);
        expect(review.changeIndexUnusual, unusual);

        // The decision surface keeps the change distinct from the payment.
        final changeRow = find.widgetWithText(DetailRow, ScreenCopy.change);
        expect(changeRow, findsOneWidget);
        expect(
          find.descendant(of: changeRow, matching: find.text('0.0005 TAZ')),
          findsOneWidget,
        );
        final warnings = find.byType(ChangeIndexUnusualWarning);
        expect(warnings, unusual ? findsOneWidget : findsNothing);
        if (unusual) {
          final owner = find.ancestor(
            of: warnings,
            matching: find.byType(ReviewFactWithWarning),
          );
          expect(
            find.descendant(of: owner, matching: changeRow),
            findsOneWidget,
            reason: 'The change-address warning belongs to the Change fact',
          );
          expect(
            find.descendant(
              of: owner,
              matching: find.text(ScreenCopy.signingWith),
            ),
            findsNothing,
          );
        }
        expect(service.approvals, isEmpty);
        await _closeController(tester, controller);
      },
    );
  }

  test('round aggregates exclude intermediate roles consistently', () {
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final ownedPaymentSource = _sameRoundLinkedTexReview(
      service.defaultRoundReview(_handle),
      finalRole: 'owned_external_payment',
    );
    final ownedPayment = NativeSigningRoundReview.fromNative(
      ownedPaymentSource,
      expectedBinding: sharedSpendFixtureHandle,
    );
    final internalSource = _sameRoundLinkedTexReview(
      service.defaultRoundReview(_handle),
      intermediateRole: 'owned_internal',
      finalRole: 'owned_internal',
    );
    final internal = NativeSigningRoundReview.fromNative(
      internalSource,
      expectedBinding: sharedSpendFixtureHandle,
    );

    // The final owned payment row; the intermediate stays a dependency.
    expect(ownedPayment.members.last.amounts.destinationZat, 100000);
    expect(ownedPayment.hasExternalPayment, isFalse);
    expect(internal.hasExternalPayment, isFalse);
    expect(internal.internalOutputZat, 100000);
  });

  testWidgets('zero-value external round uses send intent and action', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => zeroExternalPaymentRoundMembersForDisplay(
        service.defaultRoundReview(id),
        count: 2,
      ),
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          onExit: controller.close,
          cameraBuilder: _CameraPreview().build,
          presentationService: _PresentationService(),
        ),
      ),
    );
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    final round = (controller.review! as SharedRoundReviewReady).review;
    final approvalLabel = ScreenCopy.slideTo(
      ScreenCopy.sendAmountVerb(formatReviewZecAmount(0)),
    );

    expect(round.externalOutgoingZat, 0);
    expect(round.hasExternalPayment, isTrue);
    expect(
      find.bySemanticsLabel('You send 0 TAZ\nin 2 separate transactions'),
      findsOneWidget,
    );
    expect(find.byType(KindChip), findsNothing);
    expect(
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
      approvalLabel,
    );
    expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
    expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
    await _closeController(tester, controller);
  });

  testWidgets('single owned-external payment preserves its verified amount', (
    tester,
  ) async {
    final source = jsonDecode(
      File('../fixtures/app/output-roles/self-mainnet.native-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    // Public member facts for a synthetic current presentation DTO only.
    // The historical envelope remains unchanged and is not parsed as a round.
    final member =
        source['content']['members'][0]['review'] as Map<String, dynamic>;
    final originalSource = jsonEncode(source);
    expect(source['schema_version'], 2);
    expect(member['schema_version'], 3);
    expect(member['opaque_zero_outputs'], isEmpty);
    addTearDown(() => expect(jsonEncode(source), originalSource));
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => signingRoundReviewFixture(id, member),
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
      expectedNetwork: SpendNetwork.mainnet,
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          onExit: controller.close,
          cameraBuilder: _CameraPreview().build,
          presentationService: _PresentationService(),
        ),
      ),
    );
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.review, isA<SharedRoundReviewReady>());
    final round = (controller.review! as SharedRoundReviewReady).review;
    final review = round.members.single.review.review;
    final amount = review.payments.single.amountZat;

    expect(review.payments.single.role, SpendOutputRole.ownedExternalPayment);
    expect(amount, greaterThan(0));
    expect(round.externalOutgoingZat, 0);
    expect(round.members.single.amounts.destinationZat, amount);
    expect(
      tester.widget<ReviewActionAmount>(find.byType(ReviewActionAmount)).action,
      ScreenCopy.youMove,
    );
    expect(
      tester.widget<AmountHero>(find.byType(AmountHero)).amount,
      formatReviewZecAmount(amount),
    );
    expect(find.textContaining(ScreenCopy.crossPoolAmounts), findsOneWidget);
    expect(round.network, SpendNetwork.mainnet);
    final approvalLabel = 'Slide to move 0.0001 ZEC';
    expect(tester.widget<AmountHero>(find.byType(AmountHero)).unit, 'ZEC');
    expect(
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
      approvalLabel,
    );
    expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
    await _closeController(tester, controller);
  });

  testWidgets('multi-member internal move uses the verified aggregate', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => internalMoveRoundMembersForDisplay(
        service.defaultRoundReview(id),
        count: 2,
      ),
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          onExit: controller.close,
          cameraBuilder: _CameraPreview().build,
          presentationService: _PresentationService(),
        ),
      ),
    );
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    final round = (controller.review! as SharedRoundReviewReady).review;
    final amount = formatReviewZecAmount(round.internalOutputZat);
    final approvalLabel = ScreenCopy.slideTo(ScreenCopy.moveAmountVerb(amount));

    expect(round.allMembersInternalMove, isTrue);
    expect(round.internalOutputZat, 2 * 990000);
    expect(
      tester.widget<AmountHero>(find.byType(AmountHero)).amount,
      formatReviewZecAmount(round.internalOutputZat),
    );
    expect(find.text('Stays in'), findsOneWidget);
    expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
    expect(
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
      approvalLabel,
    );
    expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
    await _closeController(tester, controller);
  });
  testWidgets('initial mixed-purpose preparation refusal has no guidance', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    final approvalsBeforeRefusal = service.approvals.length;
    service.transformReply = (method, reply) {
      if (method == 'acknowledgeSigningScanHidden') {
        throw PlatformException(code: 'vault_mixed_purpose');
      }
      return reply;
    };
    await controller.start();
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          onExit: () => controller.close(terminal: true),
          presentationService: _PresentationService(),
        ),
      ),
    );
    await _pumpFrames(tester);
    expect(find.text(ScreenCopy.requestVerificationFailed), findsOneWidget);
    expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
    final result = tester.widget<VaultResult>(find.byType(VaultResult));
    expect(result.detail, isEmpty);
    expect(result.supportDetails, isNull);
    expect(result.secondaryActions, isEmpty);
    expect(find.text(ScreenCopy.otherWalletRefusalDetail), findsNothing);
    expect(find.byType(SlideToApprove), findsNothing);
    expect(service.approvals.length, approvalsBeforeRefusal);
  });

  for (final code in [
    'mixed_purpose',
    'invalid_input',
    'resource_limit',
    'unsupported_request',
    'unreviewable_memo',
    'round_continuation_unavailable',
    'unsupported_version',
  ]) {
    testWidgets('$code continuation refusal preserves prior signature truth', (
      tester,
    ) async {
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
      )..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await _pumpFrames(tester);
      await controller.approve();
      await controller.hideResponse(completedNormally: true);
      expect(service.approvals, hasLength(1));
      service.transformReply = (method, reply) {
        if (method == 'acknowledgeSigningScanHidden') {
          throw PlatformException(code: 'vault_$code');
        }
        if (method == 'cancelSigningScan') {
          return {...reply as Map, 'retained': true};
        }
        return reply;
      };
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await _pumpFrames(tester);
      expect(controller.message, isNotNull);

      expect(controller.hasCleanupFault, isFalse);
      expect(controller.canRedisplayResponse, isTrue);
      expect(controller.hasOwner, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () => controller.close(terminal: true),
            presentationService: _PresentationService(),
          ),
        ),
      );
      await _pumpFrames(tester);
      expect(find.text(ScreenCopy.nothingWasSigned), findsNothing);
      if (code == 'mixed_purpose') {
        expect(controller.message, SharedRequestController.mixedPurposeMessage);
        expect(find.text(ScreenCopy.requestUnavailable), findsOneWidget);
        final result = tester.widget<VaultResult>(find.byType(VaultResult));
        expect(result.detail, ScreenCopy.requestVerificationFailed);
        expect(result.secondaryActions, isEmpty);
      } else {
        expect(find.text(ScreenCopy.thisRequestWasNotSigned), findsOneWidget);
        if (code == 'unsupported_version') {
          expect(find.text(ScreenCopy.howToUpdate), findsOneWidget);
        }
        if (code == 'invalid_input') {
          expect(find.text(ScreenCopy.scanAgain), findsOneWidget);
        }
      }
      expect(service.approvals, hasLength(1));
      expect(find.byType(SlideToApprove), findsNothing);
    });
  }

  testWidgets('a new scan after concealment owns the sole cancel action', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {...service.defaultRoundReview(id)},
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await controller.approve();
    await controller.hideResponse(completedNormally: true);
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.hasOwner, isTrue);
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: controller,
          cameraBuilder: _CameraPreview().build,
          onExit: () async {
            exits++;
            await controller.close(terminal: true);
          },
        ),
      ),
    );
    await _pumpFrames(tester);
    final close = vaultControl(VaultSemanticIds.requestCancel);
    expect(close.hitTestable(), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
    await tester.tap(close);
    await _pumpFrames(tester);
    expect(exits, 1);
    expect(service.terminated, [service.starts.first]);
    expect(controller.hasOwner, isFalse);
  });

  for (final (reduced, initialVerifying) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'verified scan exits without a success hold before review: reduced=$reduced initialVerifying=$initialVerifying',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = initialVerifying
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduced);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final impacts = <MethodCall>[];
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'HapticFeedback.vibrate') impacts.add(call);
            return null;
          },
        );
        addTearDown(
          () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        final value = rig();
        var confirmations = 0;
        value.id = '9' * 64;
        final session = SharedSpendScanSession.fromUnifiedReply({
          'version': 1,
          'id': value.id,
          'handle': _handle,
          'phase': 'scanning',

          'replacementCandidate': false,
          'signingRound': true,
        }, value.id!);
        final adoption = value.controller.prepareUnifiedSelection(
          session,
          initialVerifying
              ? UnifiedRequestState.scanReady
              : UnifiedRequestState.scanning,
          UnifiedScanProgress.fromNative({
            'uniqueFragments': 1,
            'expectedFragments': 9,
          }),
          confirmPresentation: () async {
            confirmations++;
          },
        );
        value.controller.commitUnifiedSelection(
          value.controller.prepareUnifiedSelectionCommit(adoption),
        );
        await _mountScreen(tester, value);
        if (!initialVerifying) {
          expect(
            find.byKey(const ValueKey('shared-camera-preview')),
            findsOneWidget,
          );
          await value.scanReady();
          await value.flush();
          await _pumpFrames(tester);
        } else {
          expect(value.controller.phase, RequestPhase.verifying);
          expect(value.controller.scanHandle, isNull);
          expect(value.controller.stableScanHandle, _handle);
        }
        expect(
          find.byKey(const ValueKey('shared-camera-preview')),
          findsNothing,
        );
        expect(find.byType(SlideToApprove), findsNothing);
        await value.reviewReady();
        await value.flush();
        await tester.pump();
        expect(value.controller.scanHandle, isNull);
        expect(confirmations, reduced ? 1 : 0);
        expect(
          find.byKey(const ValueKey('scan-verification-check')),
          findsNothing,
        );
        final ground = find.byKey(const ValueKey('scan-completion-ground'));
        expect(
          tester.widget<ColoredBox>(ground).color,
          initialVerifying ? VaultColors.dark.canvas : VaultColors.light.canvas,
        );
        expect(
          tester.getSize(ground),
          tester.view.physicalSize / tester.view.devicePixelRatio,
        );
        if (!reduced) {
          final ring = find.byType(ScanProgressBar);
          final completedState = tester.state(ring);
          var previousProgress = 0.0;
          void expectStableScan({required bool completed}) {
            expect(tester.state(ring), same(completedState));
            final painter =
                tester
                        .widget<CustomPaint>(
                          find.byKey(const ValueKey('scan-card-progress')),
                        )
                        .painter!
                    as ScanProgressBarPainter;
            if (completed) {
              expect(painter.progress, 1);
            } else {
              expect(painter.progress, inInclusiveRange(previousProgress, 1));
              previousProgress = painter.progress;
            }
            expect(find.byType(ScanPresentationCommit), findsNothing);
            expect(find.byType(SlideToApprove), findsNothing);
            expect(confirmations, 0);
          }

          // The completed ring pulse is still painted. Verified success emits
          // once at its boundary and immediately starts the existing exit.
          for (var frame = 0; frame < 40 && impacts.isEmpty; frame++) {
            await tester.pump(const Duration(milliseconds: 20));
            expectStableScan(completed: false);
          }
          expect(impacts.map((call) => call.arguments), [
            'HapticFeedbackType.successNotification',
          ]);
          expectStableScan(completed: true);
          expect(
            find.byKey(const ValueKey('scan-verification-check')),
            findsNothing,
          );
          await tester.pump(const Duration(milliseconds: 80));
          expectStableScan(completed: true);
          // Wait for the completed paint at the exit boundary, rather than
          // treating its millisecond endpoint as a rendered-frame receipt.
          for (
            var frame = 0;
            frame < 6 && ring.evaluate().isNotEmpty;
            frame++
          ) {
            await tester.pump(const Duration(milliseconds: 20));
            if (ring.evaluate().isNotEmpty) {
              expectStableScan(completed: true);
            }
          }
          expect(ring, findsNothing);
          expect(find.byType(ScanPresentationCommit), findsOneWidget);
          expect(
            tester
                .widget<ScanPresentationCommit>(
                  find.byType(ScanPresentationCommit),
                )
                .binding,
            isNull,
          );
          expect(
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).enabled,
            isFalse,
          );
          expect(confirmations, 0);
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            tester
                .widget<ScanPresentationCommit>(
                  find.byType(ScanPresentationCommit),
                )
                .binding,
            isNull,
          );
          expect(confirmations, 0);
        } else {
          for (var frame = 0; frame < 4 && impacts.isEmpty; frame++) {
            await tester.pump();
          }
          expect(impacts.map((call) => call.arguments), [
            'HapticFeedbackType.successNotification',
          ]);
        }
        await _finishScanCompletion(tester);
        expect(confirmations, 1);
        expect(value.controller.canApprove, isTrue);
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).enabled,
          isTrue,
        );
        expect(
          find.byKey(const ValueKey('scan-verification-check')),
          findsNothing,
        );
        await _closeController(tester, value.controller);
      },
    );
  }

  testWidgets(
    'cancel, failure and inactive retire scan completion without late review',
    (tester) async {
      var impacts = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate' &&
              call.arguments == 'HapticFeedbackType.successNotification') {
            impacts++;
          }
          return null;
        },
      );
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      for (final (exit, duringExit) in [
        ('cancel', false),
        ('failure', false),
        ('inactive', false),
        ('cancel', true),
        ('failure', true),
        ('inactive', true),
      ]) {
        impacts = 0;
        final value = rig();
        await value.controller.start();
        await _mountScreen(tester, value);
        await value.scanReady();
        await value.flush();
        await _pumpFrames(tester);
        if (duringExit) {
          await value.reviewReady();
          await value.flush();
          for (var frame = 0; frame < 40 && impacts == 0; frame++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(
            find.byKey(const ValueKey('scan-verification-check')),
            findsNothing,
          );
          await tester.pump(const Duration(milliseconds: 80));
          expect(find.byType(ScanProgressBar), findsOneWidget);
          expect(find.byType(ScanPresentationCommit), findsNothing);
          expect(impacts, 1);
        }
        if (exit == 'inactive') {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          value.controller.onLifecycle(AppLifecycleState.inactive);
        } else if (exit == 'failure') {
          await value.emit(
            _event(value.id!, 'error', {'code': 'unsupported_address'}),
          );
        } else {
          final closing = value.controller.close();
          await _pumpFrames(tester);
          await closing;
        }
        await _finishScanCompletion(tester);
        expect(impacts, duringExit ? 1 : 0);
        expect(
          find.byKey(const ValueKey('scan-verification-check')),
          findsNothing,
        );
        expect(find.byType(SlideToApprove), findsNothing);
        if (exit == 'inactive') {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          value.controller.onLifecycle(AppLifecycleState.resumed);
          await _pumpFrames(tester);
          expect(
            find.byKey(const ValueKey('scan-verification-check')),
            findsNothing,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await _closeController(tester, value.controller);
      }
    },
  );

  testWidgets(
    'passphrase context remains visible from review through approval',
    (tester) async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await _reachReview(tester, value, isPassphraseWallet: true);
      expect(find.text('Hidden vault'), findsNothing);
      final frozen = value.controller.review;
      expect(value.finishCalls, 0);
      await _completeApprovalSlide(tester, pointer: 2066);
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(find.text('Hidden vault'), findsNothing);
      expect(find.text(ScreenCopy.signingRequest), findsOneWidget);
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 1);
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        ...responseSchedule(1),
      });
      await value.flush();
      await _pumpFrames(tester);
      await _closeController(tester, value.controller);
    },
  );

  for (final signed in [false, true]) {
    final stage = signed ? 'response' : 'review';
    testWidgets('iOS capture closes the $stage', (tester) async {
      final viewport = captureViewports[1];
      configureCaptureViewport(tester, viewport, safeArea: true);
      final value = rig();
      await _reachReview(tester, value, walletName: 'Vault 1');
      expect(value.controller.phase, RequestPhase.reviewing);
      if (signed) {
        await value.controller.approve();
        await _pumpFrames(tester);
        expect(value.controller.phase, RequestPhase.responded);
      }

      await value.emit(_event(value.id!, 'revoked', {'cause': 'capture'}));
      await tester.pumpAndSettle();
      expect(
        find.text(ScreenCopy.screenRecordingOrMirroringIsOn),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.requestClosed), findsNothing);
      expect(find.text(ScreenCopy.requestClosedNextStep), findsNothing);
      expect(find.text(ScreenCopy.signingStopped), findsNothing);
      expect(
        find.text(ScreenCopy.signedResponseUnavailable),
        signed ? findsOneWidget : findsNothing,
      );
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.review, isNull);
      expect(value.controller.response, isNull);
      expect(value.controller.canRedisplayResponse, isFalse);
      expect(value.controller.hasUnconfirmedResponse, signed);
      expect(value.finishCalls, signed ? 1 : 0);
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'capture-closed-$stage',
        viewport: viewport,
        primaryControls: const [],
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('privacy revocation removes the frozen review and open details', (
    tester,
  ) async {
    final value = rig();
    await _reachReview(tester, value, walletName: 'Vault 1');
    final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentDetailsScreen), findsOneWidget);

    await value.emit(_event(value.id!, 'revoked', {'cause': 'other'}));
    await tester.pumpAndSettle();
    expect(find.byType(PaymentDetailsScreen), findsNothing);
    expect(find.byType(SlideToApprove), findsNothing);
    expect(find.text(ScreenCopy.requestClosed), findsOneWidget);
    expect(value.controller.review, isNull);
    expect(value.finishCalls, 0);
  });

  testWidgets('pending signing does not for the completed PIN again', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(finishReply: finish);
    await _reachReview(tester, value);
    final frozen = value.controller.review;
    final signing = value.controller.approve();
    await value.flush();
    await _pumpFrames(tester);
    try {
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(value.controller.review, same(frozen));
      expect(value.controller.canApprove, isFalse);
      expect(find.text(ScreenCopy.signingRequest), findsOneWidget);
      expect(find.text(ScreenCopy.enterWalletPasscode), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.liveRegion == true &&
              widget.properties.label == ScreenCopy.signingRequest,
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        ...responseSchedule(1),
      });
      await signing;
      await _pumpFrames(tester);
      await _closeController(tester, value.controller);
    }
  });

  testWidgets('internal move uses its verified flow during approval', (
    tester,
  ) async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(
      finishReply: finish,
      nativeReview: _nativeMigrationReview('migration-ironwood-input'),
    );
    await _reachReview(tester, value);
    expect(find.text('Review internal move'), findsOneWidget);
    final frozen = value.controller.review;
    final signing = value.controller.approve();
    await value.flush();
    await _pumpFrames(tester);
    expect(value.controller.phase, RequestPhase.authorizing);
    expect(find.text(ScreenCopy.signingRequest), findsOneWidget);
    expect(value.controller.review, same(frozen));
    finish.complete({
      'version': 1,
      'id': value.id,
      'phase': 'response',
      'displayId': _display,
      ...responseSchedule(1),
    });
    await signing;
    await _pumpFrames(tester);
    expect(value.controller.phase, RequestPhase.responded);
    await _closeController(tester, value.controller);
  });

  for (final viewport in <CaptureViewport>[
    (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ),
    (
      name: '375-dark',
      size: Size(375, 812),
      textScale: 1,
      brightness: Brightness.dark,
    ),
    (
      name: '320-200-light',
      size: Size(320, 568),
      textScale: 2,
      brightness: Brightness.light,
    ),
    (
      name: '320-200-dark',
      size: Size(320, 568),
      textScale: 2,
      brightness: Brightness.dark,
    ),
  ]) {
    for (final (amount, exact) in <(int, String)>[
      (1, '0.00000001'),
      (200000, '0.002'),
      (799999912345678, '7999999.12345678'),
      (2099999999990000, '20999999.9999'),
    ]) {
      testWidgets(
        'payment caption keeps exact intent $exact at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(
            tester,
            viewport,
            safeArea: true,
            devicePixelRatio: 3,
          );
          final native = _nativeMigrationReview('large-amount');
          for (final input in (native['inputs'] as List).cast<Map>()) {
            if (input['authorization'] == 'required') {
              input['value_zat'] = amount + 10000;
            }
          }
          ((native['outputs'] as List).single as Map)['amount_zat'] = amount;
          for (final pool in (native['pool_balances'] as List).cast<Map>()) {
            if (pool['pool'] == 'ironwood') {
              pool['input_zat'] = amount + 10000;
              pool['output_zat'] = amount;
            }
          }
          native['external_payment_zat'] = amount;
          native['external_debit_zat'] = amount + 10000;
          final value = rig(nativeReview: native);
          await _reachReview(tester, value, walletName: 'Vault 1');
          final slide = tester.widget<SlideToApprove>(
            find.byType(SlideToApprove),
          );
          expect(slide.label, 'Slide to send $exact TAZ');
          final frozen = value.controller.review!;
          expect(
            slide.binding,
            '${value.id}:${frozen.binding.toChannelValue().values.join(':')}:${value.controller.approvalAttempt}',
          );
          expect(
            value.finishCalls,
            0,
            reason: 'Rendering never requests protected signing access',
          );
          expect(value.controller.phase, RequestPhase.reviewing);
          expect(
            find.bySemanticsLabel('Slide to send $exact TAZ'),
            findsOneWidget,
          );
          _expectApprovalCaptionAndAmount(tester, exact);
          expect(
            tester
                .widget<ReviewActionAmount>(find.byType(ReviewActionAmount))
                .amountZat,
            amount,
          );
          expect(
            tester
                .getSemantics(
                  find.byKey(const ValueKey('review-action-amount')),
                )
                .label,
            'You send $exact TAZ',
          );
          final number = tester
              .widget<RichText>(
                find
                    .descendant(
                      of: find.byKey(const ValueKey('review-headline-number')),
                      matching: find.byType(RichText),
                    )
                    .first,
              )
              .text
              .toPlainText(includeSemanticsLabels: false);
          expect(
            number == exact || number == '$exact TAZ',
            isTrue,
            reason: 'The verified headline keeps the complete numeral unbroken; only the unit may move',
          );
          expect(tester.takeException(), isNull);
          await _expectPaymentAccountOnlyInDetails(tester, value);
          await _closeController(tester, value.controller);
        },
      );
    }
  }

  for (final (message, title, tone, body)
      in <(ControllerMessage, String, ResultTone, String?)>[
        (
          SharedRequestController.expiredMessage,
          'Review expired',
          ResultTone.warn,
          null,
        ),
        (
          SharedRequestController.wrongNetworkMessage,
          ScreenCopy.requestVerificationFailed,
          ResultTone.neutral,
          controllerMessageText(SharedRequestController.wrongNetworkMessage),
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.requestVerificationRetry,
          ),
          "Couldn't verify this request",
          ResultTone.warn,
          ScreenCopy.requestVerificationRetryNextStep,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.signedResponseUnavailable,
          ),
          'Signed response unavailable',
          ResultTone.warn,
          'Check Vizor Wallet before signing again.',
        ),
        (
          SharedRequestController.cleanupMessage,
          'Restart Vizor Vault',
          ResultTone.warn,
          controllerMessageText(SharedRequestController.cleanupMessage),
        ),
        (
          SharedRequestController.walletAccessMessage,
          'Wallet access unavailable',
          ResultTone.warn,
          controllerMessageText(SharedRequestController.walletAccessMessage),
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestClosed),
          'Request closed',
          ResultTone.warn,
          ScreenCopy.requestClosedNextStep,
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestStopped),
          'Request cancelled',
          ResultTone.warn,
          controllerMessageText(
            const ControllerMessage(ControllerMessageCode.requestStopped),
          ),
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestNotApproved),
          'Request not approved',
          ResultTone.warn,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingNotApproved),
          'Signing not approved',
          ResultTone.warn,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingStopped),
          'Signing stopped',
          ResultTone.warn,
          ScreenCopy.signingStoppedNextStep,
        ),
        (
          SharedRequestController.unsupportedAddressMessage,
          ScreenCopy.mixedSaplingRefusal,
          ResultTone.neutral,
          ScreenCopy.mixedSaplingRefusalDetail,
        ),
      ]) {
    testWidgets('failure status presents $title for its visible cause', (
      tester,
    ) async {
      final value = rig();
      await _mountScreen(tester, value);
      await value.controller.close(message: message);
      await _pumpFrames(tester);

      expect(find.text(title), findsOneWidget);
      expect(find.byType(ResultScaffold), findsOneWidget);
      expect(find.byType(CloseButtonRound), findsNothing);
      expect(tester.widget<ResultBadge>(find.byType(ResultBadge)).tone, tone);
      expect(
        find.text(controllerMessageText(message)),
        body == controllerMessageText(message) ? findsOneWidget : findsNothing,
      );
      if (body case final body?) expect(find.text(body), findsOneWidget);
    });
  }

  testWidgets('independent voting response offers only Done', (tester) async {
    configureCaptureViewport(tester, captureViewports.first, safeArea: true);
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {...service.votingRoundReview(id)},
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(captureViewports.first.brightness),
        home: SharedRequestScreen(
          controller: controller,
          onExit: controller.close,
          cameraBuilder: _CameraPreview().build,
          presentationService: _PresentationService(),
        ),
      ),
    );
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    expect(controller.phase, RequestPhase.reviewing);
    expect(find.text('Voting power'), findsOneWidget);
    await controller.approve();
    await _pumpFrames(tester, count: 12);
    expect(controller.phase, RequestPhase.responded);
    expect(find.text('Signed'), findsOneWidget);
    expect(find.text('Done').hitTestable(), findsOneWidget);
    expect(find.text('Sign next round'), findsNothing);
    expect(find.text('Scan next request'), findsNothing);
    expect(vaultControl('vault.action.scan_next_request'), findsNothing);
    expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);
  });

  for (final (viewport, platform) in [
    for (final viewport in captureViewports) (viewport, null),
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android])
      for (final brightness in Brightness.values)
        (
          (
            name: '393-axxxl-${platform.name}-${brightness.name}',
            size: const Size(393, 852),
            // Flutter's iOS AXXXL body scale is 53pt over the 17pt default.
            textScale: 53 / 17,
            brightness: brightness,
          ),
          platform,
        ),
  ]) {
    for (final more in [false, true]) {
      testWidgets('signed voting response more=$more at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => {
            ...service.votingRoundReview(id, memberCount: more ? 2 : 1),
          },
        )..installChannel();
        final display = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        service.presentationFrame =
            (display['frames'] as List).single as Map<String, dynamic>;
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        final boundary = GlobalKey();
        await controller.start();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness, platform: platform),
              home: SharedRequestScreen(
                controller: controller,
                onExit: controller.close,
                cameraBuilder: _CameraPreview().build,
                presentationService: _PresentationService(),
              ),
            ),
          ),
        );
        service.emitScanReady(controller.operationId!);
        await _pumpFrames(tester);
        await _finishScanCompletion(tester);
        expect(controller.phase, RequestPhase.reviewing);
        expect(find.text(ScreenCopy.votingPower), findsOneWidget);
        expect(
          find.text('Voting power · Round 1 of ${more ? 2 : 1}'),
          findsNothing,
        );
        expect(
          (controller.review as SharedRoundReviewReady).review.memberCount,
          more ? 2 : 1,
        );
        expect(find.byType(DetailsLink), findsOneWidget);
        final frozen = controller.review;
        await controller.approve();
        await _pumpFrames(tester, count: 12);
        expect(controller.phase, RequestPhase.responded);
        expect(service.approvals, hasLength(1));
        expect(controller.review, same(frozen));

        expect(find.byType(VaultStatusTitle), findsNothing);
        final responseScroll = tester.widget<SingleChildScrollView>(
          find.byKey(const ValueKey('shared-request-scroll')),
        );
        expect(responseScroll.padding, const EdgeInsets.fromLTRB(24, 8, 24, 8));
        const instruction = ScreenCopy.responseInstruction;
        expect(
          find.byWidgetPredicate(
            (widget) => widget is BalancedText && widget.data == instruction,
          ),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
        expect(find.text(ScreenCopy.scanResponse), findsOneWidget);
        expect(find.text(ScreenCopy.signed), findsOneWidget);
        expect(
          find.text('Round 1 of ${more ? 2 : 1} · Step 2 of 2'),
          findsNothing,
        );
        expect(find.text(instruction), findsOneWidget);
        final plateFinder = find.byKey(const ValueKey('qr-plate-square'));
        var plate = tester.getRect(plateFinder);
        final scroll = tester.getRect(find.byType(Scrollable).first);
        if (plate.bottom > scroll.bottom || plate.top < scroll.top) {
          await tester.ensureVisible(plateFinder);
          await _pumpFrames(tester);
          plate = tester.getRect(plateFinder);
        }
        expect(plate.width, greaterThanOrEqualTo(272));
        if (plate.height <= scroll.height) {
          expect(plate.bottom, lessThanOrEqualTo(scroll.bottom + 0.01));
          expect(plate.top, greaterThanOrEqualTo(scroll.top - 0.01));
        }
        const exitLabel = ScreenCopy.done;
        expect(find.text(exitLabel).hitTestable(), findsOneWidget);
        expect(find.text(ScreenCopy.done).hitTestable(), findsOneWidget);
        expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
        expect(find.text('Sign next round'), findsNothing);

        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: more ? 'voting-response-next' : 'voting-response-final',
          viewport: viewport,
          primaryControls: [exitLabel],
          evidence: {
            'fixture': 'frozen public QR raster for presentation only',
            'approvalCount': service.approvals.length,
            'plateSide': plate.width,
          },
        );

        await _closeController(tester, controller);
      });
    }
  }

  testWidgets('a prior signing attempt suppresses the unsigned note', (
    tester,
  ) async {
    final value = rig(cancelFirstPasscode: true);
    await _reachReview(tester, value);
    await _completeApprovalSlide(tester, pointer: 43);
    expect(value.controller.approvalAttempt, 1);
    final closing = value.controller.close(
      message: SharedRequestController.wrongNetworkMessage,
    );
    await _pumpFrames(tester);
    await closing;
    expect(find.text(ScreenCopy.requestVerificationFailed), findsOneWidget);
    expect(find.text(ScreenCopy.nothingWasSigned), findsNothing);
  });

  testWidgets('review and both decisions stay in one pane on resize', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final value = rig();
    await _reachReview(tester, value);
    final frozen = value.controller.review;
    final approve = vaultControl(VaultSemanticIds.reviewApprove);
    final cancel = vaultControl(VaultSemanticIds.requestCancel);
    final scroll = find.byKey(const ValueKey('shared-request-scroll'));
    final element = tester.element(scroll);

    tester.view
      ..physicalSize = const Size(864, 800)
      ..displayFeatures = const [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(420, 0, 24, 800),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
    await _pumpFrames(tester);
    expect(tester.element(scroll), same(element));
    expect(value.controller.review, same(frozen));
    expect(value.controller.canApprove, isTrue);
    for (final target in [
      scroll,
      find.byKey(const ValueKey('review-action-amount')),
      approve,
      cancel,
    ]) {
      final rect = tester.getRect(target);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(420));
    }
    final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
    await tester.ensureVisible(details);
    await _pumpFrames(tester);
    expect(details.hitTestable(), findsOneWidget);
    expect(approve.hitTestable(), findsOneWidget);
    expect(cancel.hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    await _pumpFrames(tester);
    expect(value.exitCalls, 1);
    expect(value.finishCalls, 0);
  });

  testWidgets(
    'signed response repaints after cover while the old frame drains',
    (tester) async {
      final value = rig();
      final gate = value.frameGate = Completer<void>();
      await _reachReview(tester, value);
      await value.controller.approve();
      await _pumpFrames(tester, count: 8);
      final response = value.controller.response!;
      final matrix = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is QrMatrixPainter,
      );
      int reads() => value.calls
          .where((c) => c.method == 'sharedSpendResponseFrame')
          .length;
      expect(reads(), 1);
      // A second interruption can also cover the waiting replacement.
      for (var cycle = 0; cycle < 2; cycle++) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        value.controller.onLifecycle(AppLifecycleState.inactive);
        await tester.pump();
        expect(matrix, findsNothing);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        value.controller.onLifecycle(AppLifecycleState.resumed);
        await _pumpFrames(tester, count: 8);
        expect(reads(), 1);
      }
      gate.complete();
      await _pumpFrames(tester, count: 8);
      expect(reads(), 2);
      expect(matrix, findsOneWidget);
      expect(value.controller.response, same(response));
      expect(value.finishCalls, 1);
      await _closeController(tester, value.controller);
    },
  );

  testWidgets('signed response stays in one window segment on resize', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: 'phone',
      size: const Size(390, 844),
      textScale: 1.0,
      brightness: Brightness.light,
    ), safeArea: true);
    addTearDown(tester.view.resetDisplayFeatures);
    final value = rig();
    final fixture = jsonDecode(
      File('../fixtures/native-vault/response-display.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final frame = Map<String, dynamic>.from(
      (fixture['frames'] as List).single as Map,
    );
    // Reuse the public frame to exercise playback controls on resize.
    value.captureFrames = [frame, frame];
    await _reachReview(tester, value);
    await value.controller.approve();
    await value.flush();
    await _pumpFrames(tester, count: 8);
    const hinge = Rect.fromLTWH(420, 0, 24, 800);
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    final done = vaultControl(VaultSemanticIds.responseDone);
    final player = tester.state(find.byType(LazyQrFramePlayer));
    for (final width in [390.0, 864.0, 320.0]) {
      if (width == 864) {
        tester.view.physicalSize = const Size(864, 800);
        tester.view.displayFeatures = [
          ui.DisplayFeature(
            bounds: hinge,
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      } else if (width == 320) {
        tester.view.resetDisplayFeatures();
        tester.view.physicalSize = const Size(320, 740);
      }
      await _pumpFrames(tester);
      expect(tester.state(find.byType(LazyQrFramePlayer)), same(player));
      expect(
        tester.getSize(plate),
        Size.square(width == 320 ? VaultQrPlate.responseSide : 327),
      );
      expect(done.hitTestable(), findsOneWidget);
      final matrix = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is QrMatrixPainter,
      );
      expect(tester.getRect(matrix), tester.getRect(plate).deflate(16));
      final painter =
          tester.widget<CustomPaint>(matrix).painter! as QrMatrixPainter;
      expect(painter.quietZoneOutside, 16);
      for (final target in [
        find.text(ScreenCopy.scanResponse),
        find.text(ScreenCopy.signed),
        plate,
        find.text(ScreenCopy.scanNotWorking),
        find.text(ScreenCopy.responseInstruction),
        done,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(
          rect.right,
          lessThanOrEqualTo(width == 864 ? hinge.left : width),
        );
      }
    }
    expect(value.finishCalls, 1);
    await _closeController(tester, value.controller);
  });

  testWidgets('untimed response shows no time-left pill', (tester) async {
    final value = rig();
    await _reachReview(tester, value);
    await value.controller.approve();
    await value.flush();
    await _pumpFrames(tester, count: 8);

    expect(value.controller.phase, RequestPhase.responded);

    expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
    expect(find.textContaining('Closes in'), findsNothing);
    await _closeController(tester, value.controller);
  });

  testWidgets('migration response keeps its player', (tester) async {
    final value = rig(nativeReview: _nativeMigrationReview())
      ..captureFrames = [
        {'size': 21, 'modules': '1${List.filled(440, '0').join()}'},
        {'size': 21, 'modules': '1${List.filled(440, '0').join()}'},
      ];
    await _reachReview(tester, value);
    final frozen = value.controller.review;
    await value.controller.approve();
    await value.flush();
    await _pumpFrames(tester, count: 8);

    expect(value.controller.phase, RequestPhase.responded);
    expect(value.controller.review, same(frozen));
    expect(value.finishCalls, 1);

    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('shared-request-scroll')),
    );
    expect(scroll.padding, const EdgeInsets.fromLTRB(24, 8, 24, 8));
    expect(
      find.widgetWithText(VaultStatusTitle, ScreenCopy.scanResponse),
      findsNothing,
    );
    expect(find.text(ScreenCopy.responseInstruction), findsOneWidget);
    expect(find.textContaining(' public'), findsNothing);
    expect(find.textContaining('Sapling activity'), findsNothing);
    expect(find.byKey(const ValueKey('response-qr-card')), findsOneWidget);
    expect(find.textContaining('Part '), findsNothing);
    await tester.tap(find.text(ScreenCopy.scanNotWorking));
    await _pumpFrames(tester);
    expect(find.textContaining('Part '), findsOneWidget);
    final pause = vaultControl(VaultSemanticIds.qrPause);
    expect(pause, findsOneWidget);
    await tester.ensureVisible(pause);
    await tester.pump();
    await tester.tap(pause);
    await tester.pump();
    expect(find.bySemanticsLabel(ScreenCopy.playQr), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.responseDone), findsOneWidget);

    expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);

    expect(tester.takeException(), isNull);
    await _closeController(tester, value.controller);
  });

  for (final (amount, expected) in const [
    (1, '0.00000001'),
    (200000, '0.002'),
    (100000000, '1'),
    (100000001, '1.00000001'),
  ]) {
    testWidgets(
      'payment headline and approval agree exactly at $amount zatoshis',
      (tester) async {
        // Public presentation facts only; this does not claim native PCZT admission.
        final source = jsonDecode(jsonEncode(_review)) as Map<String, dynamic>;
        source['external_payment_zat'] = amount;
        source['external_debit_zat'] = amount + 10000;
        (source['inputs'] as List).singleWhere(
          (input) => input['authorization'] == 'required',
        )['value_zat'] = amount + 800000;
        (source['outputs'] as List).first['amount_zat'] = amount;
        final pool = (source['pool_balances'] as List)[1] as Map;
        pool['input_zat'] = amount + 800000;
        pool['output_zat'] = amount + 790000;
        final value = rig(nativeReview: source);
        await _reachReview(tester, value, walletName: 'Vault 1');
        final number = find.descendant(
          of: find.byKey(const ValueKey('review-headline-number')),
          matching: find.byType(RichText),
        );
        final visibleLines = number
            .evaluate()
            .map(
              (e) => (e.widget as RichText).text.toPlainText(
                includeSemanticsLabels: false,
              ),
            )
            .toList();
        expect(visibleLines, [expected, 'TAZ']);
        final hero = tester.widget<AmountHero>(find.byType(AmountHero));
        expect(hero.amount, expected);
        expect(hero.unit, 'TAZ');
        final valueLine = find.descendant(
          of: find.byType(AmountHero),
          matching: find.text(expected),
        );
        final unitLine = find.descendant(
          of: find.byType(AmountHero),
          matching: find.text('TAZ'),
        );
        expect(
          tester.getTopLeft(unitLine).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(valueLine).dy),
        );
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Slide to send $expected TAZ',
        );
        expect(find.bySemanticsLabel('You send $expected TAZ'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _expectPaymentAccountOnlyInDetails(tester, value);
        await _closeController(tester, value.controller);
      },
    );
  }

  for (final (viewport, fixture, count) in [
    for (final viewport in captureViewports) ...[
      (viewport, 'fidelity-distinct-mixed-recipients', 3),
      (viewport, 'many-recipients', 8),
    ],
  ]) {
    final scenario = count == 3
        ? 'shared-multiple-recipient'
        : 'shared-eight-recipient';
    testWidgets(
      'multiple recipients retain every address and fixed dock $fixture ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final value = rig(
          nativeReview: _nativeMigrationReview(fixture),
          captureOverlay: true,
        );
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        value.captureFrames = [
          Map<String, dynamic>.from((publicQr['frames'] as List).single as Map),
        ];
        await _reachReview(tester, value);
        final selected = value.controller.review! as SharedRoundReviewReady;
        final outputs = selected.review.members.single.review.review.payments;
        expect(outputs, hasLength(count));
        if (count == 3) {
          expect(
            outputs.map((output) => output.address).toSet(),
            hasLength(count),
          );
          expect(
            outputs.map((output) => output.amountZat).toSet(),
            hasLength(count),
          );
          expect(
            outputs.map((output) => output.memo?.decodedText).toSet(),
            hasLength(count),
          );
          expect(outputs[2].pool, SpendPool.transparent);
        }
        final dock = tester.getRect(find.byType(SlideToApprove));
        final approval = tester
            .widget<SlideToApprove>(find.byType(SlideToApprove))
            .label;
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: '$scenario-review',
          viewport: viewport,
          primaryControls: ['Cancel request', approval],
          evidence: {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'recipientCount': count,
          },
        );
        for (var index = 0; index < count; index++) {
          final row = vaultControl(VaultSemanticIds.reviewOutputSummary(index));
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          expect(row.hitTestable(), findsOneWidget);
          expect(tester.getRect(find.byType(SlideToApprove)), dock);
          final expected = outputs[index];
          final summary = tester.widget<NavRow>(
            find.ancestor(of: row, matching: find.byType(NavRow)),
          );
          expect(summary.subtitle, compactReviewAddress(expected.address));
          expect(summary.trailing, formatZat(expected.amountZat));
          await tester.tap(row);
          await tester.pumpAndSettle();
          expect(find.byType(SlideToApprove), findsNothing);
          final address = vaultControl(
            VaultSemanticIds.reviewOutputAddress(index),
          );
          final eyebrow = find.text('Recipient ${index + 1} of $count');
          expect(eyebrow.hitTestable(), findsOneWidget);
          expect(find.text(ScreenCopy.to).hitTestable(), findsOneWidget);
          final amount = find.byType(AmountHero);
          expect(amount.hitTestable(), findsOneWidget);
          expect(
            tester.widget<AmountHero>(amount).amount,
            formatReviewZecAmount(expected.amountZat),
          );
          final label = expected.pool == SpendPool.transparent
              ? ScreenCopy.transparent
              : ScreenCopy.shieldedAddressKind;
          expect(find.text(label), findsOneWidget);
          if (expected.pool == SpendPool.transparent) {
            final type = find.text(label);
            expect(
              tester.widget<Text>(type).style?.color,
              tester.element(type).colors.warnInk,
            );
          }
          final memo = find.byWidgetPredicate(
            (widget) =>
                widget is ReviewMessageRow &&
                widget.value == expected.memo?.decodedText &&
                widget.status ==
                    (expected.pool == SpendPool.transparent
                        ? ScreenCopy.noTransparentMemo
                        : ScreenCopy.intentNone),
          );
          expect(memo, findsOneWidget);
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position;
          expect(position.pixels, 0);
          final full = tester.widget<Text>(
            find.descendant(
              of: address,
              matching: find.text(outputs[index].address),
            ),
          );
          expect(
            full.semanticsLabel,
            ScreenCopy.fullAddress(outputs[index].address),
          );
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: '$scenario-address-${index + 1}',
            viewport: viewport,
            primaryControls: const ['Back to summary'],
            evidence: {
              'recipientOrdinal': index + 1,
              'recipientCount': count,
              'fullAddressPreserved': true,
              'captureAtHeader': true,
              'pool': expected.pool.name,
              'presentationOnly': true,
            },
          );
          await Scrollable.ensureVisible(
            tester.element(address),
            alignment: .5,
          );
          await _pumpFrames(tester);
          expect(address.hitTestable(), findsOneWidget);
          await tester.tap(find.text('Back to summary'));
          await tester.pumpAndSettle();
          expect(tester.getRect(find.byType(SlideToApprove)), dock);
          expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
          expect(value.controller.review, same(selected));
          expect(value.finishCalls, 0);
        }
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await value.flush();
        await _pumpFrames(tester, count: 6);
        expect(value.controller.phase, RequestPhase.responded);
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: '$scenario-response',
          viewport: viewport,
          primaryControls: const ['Done'],
          evidence: {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'recipientCount': count,
            'qrIllustration': 'frozen public ordinary response raster; not a generated multi-recipient response',
          },
        );
        await _closeController(tester, value.controller);
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'a 100-recipient payment reviews as two transactions under one approval',
    (tester) async {
      configureCaptureViewport(tester, captureViewports.first, safeArea: true);
      final value = rig(
        nativeReview: _nativeMigrationReview('recipients-50'),
        roundTransform: (round) =>
            repeatIndependentRoundMembers(round, count: 2),
      );
      await _reachReview(tester, value);
      final selected = value.controller.review! as SharedRoundReviewReady;
      expect(selected.review.members, hasLength(2));
      for (final member in selected.review.members) {
        expect(member.review.review.payments, hasLength(50));
      }
      expect(find.text('Review 2 transactions'), findsOneWidget);
      final dock = tester.getRect(find.byType(SlideToApprove));
      for (var index = 0; index < 2; index++) {
        final row = vaultControl(VaultSemanticIds.reviewOutputSummary(index));
        await tester.ensureVisible(row);
        await tester.pump();
        expect(row.hitTestable(), findsOneWidget);
        final summary = tester.widget<NavRow>(
          find.ancestor(of: row, matching: find.byType(NavRow)),
        );
        expect(summary.title, 'Transaction ${index + 1}');
        expect(summary.subtitle, contains(ScreenCopy.recipients(50)));
        expect(tester.getRect(find.byType(SlideToApprove)), dock);
      }
      await tester.tap(vaultControl(VaultSemanticIds.reviewOutputSummary(1)));
      await tester.pumpAndSettle();
      expect(find.text('Transaction 2 of 2').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _closeController(tester, value.controller);
    },
  );

  testWidgets('approval timeout requires another slide on the frozen review', (
    tester,
  ) async {
    final value = rig()..expireFirstApproval = true;
    await _reachReview(tester, value);
    final review = value.controller.review;
    await _completeApprovalSlide(tester, pointer: 41);
    await tester.pumpAndSettle();
    expect(
      find.text('Approval timed out. Slide to sign again.'),
      findsOneWidget,
    );
    expect(value.controller.review, same(review));
    expect(value.finishCalls, 1);
    await _completeApprovalSlide(tester, pointer: 42);
    expect(value.finishCalls, 2);
    expect(value.controller.phase, RequestPhase.responded);
    await _closeController(tester, value.controller);
  });

  testWidgets(
    'review cancellation restores the same review for a fresh slide',
    (tester) async {
      var now = Duration.zero;
      final value = rig(cancelFirstPasscode: true, now: () => now);
      await _reachReview(tester, value);
      final review = value.controller.review;

      now = const Duration(minutes: 4);
      await tester.pump(const Duration(seconds: 1));

      now += const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));

      await _completeApprovalSlide(tester, pointer: 41);

      expect(value.controller.phase, RequestPhase.reviewing);
      expect(value.controller.review, same(review));
      expect(value.controller.canApprove, isTrue);
      expect(value.finishCalls, 1);
      expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);

      await _completeApprovalSlide(tester, pointer: 42);

      expect(value.finishCalls, 2);
      expect(value.controller.phase, RequestPhase.responded);
      expect(value.controller.response, isNotNull);
      final closing = value.controller.close(terminal: true);
      await _pumpFrames(tester);
      await closing;
    },
  );

  testWidgets('signed response frame failure preserves its unavailable cause', (
    tester,
  ) async {
    final unavailable = rig(failResponseFrame: true);
    await _reachReview(tester, unavailable);
    await unavailable.controller.approve();
    await _pumpFrames(tester, count: 12);

    expect(unavailable.controller.phase, RequestPhase.idle);

    expect(find.text('Signed response unavailable'), findsOneWidget);
    expect(find.text('Signed response expired'), findsNothing);
  });

  testWidgets(
    'response frame failure keeps generic copy and bounds collapsed support details',
    (tester) async {
      final value = rig(
        responseFrameFailure: PlatformException(
          code: 'vault_busy',
          message: 'private provider failure',
          details: const {
            'version': 1,
            'phase': 'signing-response-frame-0',
            'reason': 'native',
            'nativeStatus': 8,
          },
        ),
      );
      await _reachReview(tester, value);
      await value.controller.approve();
      await _pumpFrames(tester, count: 12);

      expect(value.controller.phase, RequestPhase.idle);
      expect(find.text(ScreenCopy.signedResponseUnavailable), findsOneWidget);
      expect(
        find.text('Check Vizor Wallet before signing this transaction again.'),
        findsOneWidget,
      );
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.text('Response boundary: response frame'), findsNothing);
      expect(find.text('Code: busy'), findsNothing);
      expect(
        find.text('Signing phase: signing-response-frame-0'),
        findsNothing,
      );
      expect(find.text('Native status: 8'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await _pumpFrames(tester);

      expect(find.text('Response boundary: response frame'), findsOneWidget);
      expect(find.text('Code: busy'), findsOneWidget);
      expect(
        find.text('Signing phase: signing-response-frame-0'),
        findsOneWidget,
      );
      expect(find.text('Failure reason: native'), findsOneWidget);
      expect(find.text('Native status: 8'), findsOneWidget);
      expect(find.textContaining('private provider failure'), findsNothing);
      expect(find.textContaining(value.id!), findsNothing);
    },
  );

  testWidgets('verified move stays exact across review, signing and response', (
    tester,
  ) async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(
      finishReply: finish,
      nativeReview: _nativeMigrationReview(),
    );
    final semantics = tester.ensureSemantics();
    await _reachReview(tester, value, walletName: 'Vault 1');
    expect(value.controller.phase, RequestPhase.reviewing);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.screenReview),
      findsOneWidget,
    );
    expect(find.text('Move to Ironwood'), findsOneWidget);
    expect(
      tester.widget<AmountHero>(find.byType(AmountHero)).amount,
      '142.22500001',
    );
    expect(find.text('Review payment'), findsNothing);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('review-action-amount')))
          .label,
      'You move 142.22500001 TAZ\nFrom Vault 1\n · Zcash testnet\n1 note in one transaction',
    );
    expect(find.text('Spending from'), findsNothing);
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.pump();
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.byType(PaymentDetailsScreen), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
    expect(find.text(ScreenCopy.inputs), findsOneWidget);
    expect(find.byType(AddressBlock), findsWidgets);
    await tester.tap(find.text('Back to review'));
    await tester.pumpAndSettle();
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('Migration complete in'), findsNothing);
    expect(find.textContaining('after broadcast'), findsNothing);
    final frozen = value.controller.review;

    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.reviewApprove));
    await value.flush();
    await _pumpFrames(tester);
    expect(value.controller.phase, RequestPhase.authorizing);
    final requestRoute = ModalRoute.of(
      tester.element(find.byType(SharedRequestScreen)),
    )!;
    expect(requestRoute.popDisposition, RoutePopDisposition.doNotPop);
    expect(value.controller.review, same(frozen));
    await tester.scrollUntilVisible(
      find.text(ScreenCopy.signingRequest),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await _pumpFrames(tester);
    expect(find.text(ScreenCopy.signingRequest), findsOneWidget);

    finish.complete({
      'version': 1,
      'id': value.id,
      'phase': 'response',
      'displayId': _display,
      ...responseSchedule(1),
    });
    await value.flush();
    await _pumpFrames(tester, count: 6);
    expect(value.controller.phase, RequestPhase.responded);
    expect(requestRoute.popDisposition, RoutePopDisposition.doNotPop);
    expect(value.controller.review, same(frozen));
    expect(find.text('Show to Vizor Wallet'), findsOneWidget);
    expect(find.byKey(const ValueKey('response-qr-card')), findsOneWidget);
    expect(find.text('142.22500001\u00a0TAZ'), findsNothing);
    expect(find.text('0\u00a0TAZ'), findsNothing);
    expect(find.text('Transaction details'), findsNothing);
    expect(find.text('Signed payment details'), findsNothing);
    expect(find.textContaining('actual confirmation'), findsNothing);
    expect(tester.takeException(), isNull);
    await _closeController(tester, value.controller);
    semantics.dispose();
  });

  testWidgets(
    'Payment details keep the warning, facts and back controls in one pane',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.reset);
      final value = rig(
        nativeReview: _nativeMigrationReview('transparent-output'),
      );
      await _reachReview(tester, value);
      final frozen = value.controller.review;
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.byType(PaymentDetailsScreen), findsOneWidget);
      final back = vaultControl(VaultSemanticIds.actionBack);
      final footer = find.text('Back to review');
      final warning = find.textContaining(ScreenCopy.publicRecipients(1));
      final expiry = find.text('Expires at block');
      for (final target in [
        back,
        find.text(ScreenCopy.transactionDetails),
        find.text(ScreenCopy.signingWith),
        warning,
        find.text('Fee'),
        expiry,
        footer,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      expect(warning.hitTestable(), findsOneWidget);
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      await tester.ensureVisible(expiry);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(expiry.hitTestable(), findsOneWidget);
      expect(back.hitTestable(), findsOneWidget);
      expect(footer.hitTestable(), findsOneWidget);
      await tester.tap(footer);
      await tester.pumpAndSettle();
      expect(find.byType(PaymentDetailsScreen), findsNothing);
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 0);
      await _closeController(tester, value.controller);
    },
  );

  for (final back in ['header', 'footer', 'system']) {
    testWidgets('Details page returns to its frozen review through $back', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final value = rig();
      await _reachReview(tester, value);
      final frozen = value.controller.review;
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      final page = find.byType(PaymentDetailsScreen);
      expect(page, findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      final route = ModalRoute.of(tester.element(page))!;
      expect(route, isA<PageRoute<void>>());
      expect(route.transitionDuration, Duration.zero);
      expect(route.reverseTransitionDuration, Duration.zero);
      // Both controls are the unchanged base page controls.
      expect(vaultControl(VaultSemanticIds.actionBack), findsOneWidget);
      expect(find.text('Back to review'), findsOneWidget);
      if (back == 'system') {
        await tester.binding.handlePopRoute();
      } else if (back == 'header') {
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      } else {
        await tester.tap(find.text('Back to review'));
      }
      await tester.pumpAndSettle();
      expect(page, findsNothing);
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 0);
      expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
      await _closeController(tester, value.controller);
      semantics.dispose();
    });
  }

  for (final exit in ['close', 'expired', 'inactive', 'paused']) {
    testWidgets('bound Details and nested pools retire on $exit', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: '390-light',
        size: const Size(390, 844),
        textScale: 1,
        brightness: Brightness.light,
      ), safeArea: true);
      final semantics = tester.ensureSemantics();
      if (exit == 'close') {
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      }
      final value = rig(nativeReview: _nativeMigrationReview('mixed-pools'));
      await _reachReview(tester, value);
      final frozen = value.controller.review;
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      final detailsPage = find.byType(PaymentDetailsScreen);
      expect(detailsPage, findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      final pools = find.descendant(
        of: detailsPage,
        matching: find.bySemanticsLabel(
          RegExp('From pools, .*Show pool amounts'),
        ),
      );
      await tester.ensureVisible(pools);
      await tester.pumpAndSettle();
      await tester.tap(pools);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 0);
      if (exit == 'close') {
        final heading = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('From'),
        );
        await expectSheetExit(
          tester,
          heading,
          () => tester.tap(vaultControl(VaultSemanticIds.actionClose)),
        );
        expect(detailsPage, findsOneWidget);
        expect(value.controller.review, same(frozen));
        await _closeController(tester, value.controller);
        semantics.dispose();
        return;
      }
      if (exit == 'expired') {
        await value.controller.close(
          message: SharedRequestController.expiredMessage,
        );
      } else {
        value.controller.onLifecycle(
          exit == 'inactive'
              ? AppLifecycleState.inactive
              : AppLifecycleState.paused,
        );
      }
      await tester.pumpAndSettle();
      expect(detailsPage, findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(value.finishCalls, 0);
      if (exit == 'inactive') {
        value.controller.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(value.controller.review, same(frozen));
        expect(find.byType(BottomSheet), findsNothing);
      }
      await _closeController(tester, value.controller);
      semantics.dispose();
    });
  }

  testWidgets('ordinary send details keep the exact frozen facts available', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final value = rig();
    await _reachReview(tester, value);
    final review = (value.controller.review! as SharedRoundReviewReady)
        .review
        .members
        .single
        .review
        .review;
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.pump();
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();

    expect(find.byType(PaymentDetailsScreen), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(
      vaultControl(VaultSemanticIds.reviewApprove).hitTestable(),
      findsNothing,
    );
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
    expect(find.text(ScreenCopy.signingWith), findsOneWidget);
    expect(find.text(ScreenCopy.networkLabel), findsOneWidget);
    expect(find.text(ScreenCopy.requestDigest), findsNothing);
    expect(find.text(ScreenCopy.inputs), findsOneWidget);
    expect(find.text(ScreenCopy.outputs), findsOneWidget);
    for (final output in review.outputs.where(
      (output) => output.amountZat > 0,
    )) {
      final address = find.descendant(
        of: find.byType(PaymentDetailsScreen),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AddressBlock && widget.address == output.address,
        ),
      );
      expect(address, findsOneWidget);
      await tester.ensureVisible(address);
      await tester.pumpAndSettle();
      expect(address.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Back to review'));
    await tester.pumpAndSettle();
    await _closeController(tester, value.controller);
    semantics.dispose();
  });

  testWidgets(
    'signing failure shows bounded status only in collapsed support details',
    (tester) async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await _reachReview(tester, value);
      unawaited(value.controller.approve());
      finish.complete(
        _event(value.id!, 'error', {
          'code': 'native',
          'diagnostic': {
            'version': 1,
            'phase': 'signing-round-finish',
            'reason': 'native',
            'nativeStatus': 8,
          },
        }),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);

      expect(find.text(ScreenCopy.requestSigningFailed), findsOneWidget);
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.text('Signing phase: signing-round-finish'), findsNothing);
      expect(find.text('Native status: 8'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await _pumpFrames(tester);
      expect(find.text('Signing phase: signing-round-finish'), findsOneWidget);
      expect(
        find.textContaining('Network: '),
        findsOneWidget,
        reason: 'A support photo of this sheet states the selected network.',
      );
      expect(find.text('Failure reason: native'), findsOneWidget);
      expect(find.text('Native status: 8'), findsOneWidget);
      expect(find.textContaining(value.id!), findsNothing);
      for (final forbidden in const [
        'request digest',
        'review hash',
        'account commitment',
        'UFVK',
        'address',
        'seed',
        'QR',
      ]) {
        expect(
          find.textContaining(forbidden, findRichText: true),
          findsNothing,
        );
      }
      await _closeController(tester, value.controller);
    },
  );

  testWidgets(
    'protected attribute signing failure keeps custody class and support details',
    (tester) async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await _reachReview(tester, value);
      unawaited(value.controller.approve());
      finish.complete(
        _event(value.id!, 'error', {
          'code': 'custody_corrupt',
          'diagnostic': {
            'version': 1,
            'phase': 'signing-admission',
            'reason': 'IOS-A03',
          },
        }),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);

      expect(value.controller.custodyFault?.kind, CustodyFaultKind.corrupt);
      expect(value.controller.supportDiagnostic?.reason, 'IOS-A03');
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.text('Failure reason: IOS-A03'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await _pumpFrames(tester);
      expect(find.text('Signing phase: signing-admission'), findsOneWidget);
      expect(find.text('Failure reason: IOS-A03'), findsOneWidget);
      expect(find.textContaining('OSStatus:'), findsNothing);
      expect(find.textContaining('Native status:'), findsNothing);
      await _closeController(tester, value.controller);
    },
  );

  testWidgets(
    'response keeps QR and controls without repeating payment details',
    (tester) async {
      final value = rig(
        nativeReview: _nativeMigrationReview('migration-multiple-outputs'),
      );
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);
      expect(find.text('Review internal move'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Total leaving'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Total leaving'), findsOneWidget);
      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.reviewApprove),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);
      expect(value.controller.phase, RequestPhase.responded);
      expect(find.byKey(const ValueKey('response-qr-card')), findsOneWidget);
      expect(find.text('Sent'), findsNothing);
      expect(find.text('To'), findsNothing);
      expect(find.text('Transaction details'), findsNothing);
      expect(find.text('0.00990000\u00a0TAZ'), findsNothing);
      expect(find.text('This account'), findsNothing);
      expect(find.bySemanticsLabel('0 TAZ'), findsNothing);
      expect(tester.takeException(), isNull);
      await _closeController(tester, value.controller);
      semantics.dispose();
    },
  );

  for (final viewport in captureViewports) {
    for (final stage in ['review', 'response']) {
      testWidgets('capture shared migration $stage at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final value = rig(nativeReview: _nativeMigrationReview());
        await _reachReview(tester, value);
        expect(
          Theme.of(tester.element(find.byType(SharedRequestScreen))).brightness,
          viewport.brightness,
        );
        if (stage == 'response') {
          unawaited(value.controller.approve());
          await value.flush();
          await _pumpFrames(tester, count: 6);
          expect(value.controller.phase, RequestPhase.responded);
        }
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'shared-migration-$stage',
          viewport: viewport,
          primaryControls: stage == 'review'
              ? [
                  tester
                      .widget<SlideToApprove>(find.byType(SlideToApprove))
                      .label,
                  'Cancel request',
                ]
              : ['Done'],
          evidence: {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'producerIntentAuthenticated': false,
          },
        );
        if (stage == 'response') {
          expect(find.text('142.22500001\u00a0TAZ'), findsNothing);
          expect(find.text('Transaction details'), findsNothing);
          expect(
            find.byKey(const ValueKey('response-qr-card')),
            findsOneWidget,
          );
        }
        await _closeController(tester, value.controller);
      });
    }
  }

  for (final viewport in captureViewports) {
    for (final transparent in [false]) {
      testWidgets(
        'compact payment review ${transparent ? 'transparent' : 'ordinary'} ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          addTearDown(tester.view.resetPadding);
          final value = rig(captureOverlay: true);
          await _reachReview(tester, value, walletName: 'Vault 1');
          final native = value.controller.review!;
          final address = switch (native) {
            SharedRoundReviewReady() =>
              native
                  .review
                  .members
                  .single
                  .review
                  .review
                  .payments
                  .single
                  .address,
          };
          final recipient = find.byKey(
            const ValueKey('verified-value-output-address-0'),
          );
          final full = tester.widget<Text>(
            find.descendant(of: recipient, matching: find.text(address)),
          );
          expect(full.semanticsLabel, ScreenCopy.fullAddress(address));
          expect(find.text('Signing with'), findsNothing);
          expect(find.text('Tx fee'), findsOneWidget);
          expect(find.text('Total leaving'), findsOneWidget);
          expect(find.text('Spending from'), findsNothing);
          expect(find.text('Spending from (checked total)'), findsNothing);
          expect(find.text('Account 0 · Zcash testnet'), findsNothing);
          expect(find.text(' · Zcash testnet'), findsNothing);
          final scroll = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('shared-request-scroll')),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          if (viewport.textScale == 1) {
            expect(scroll.position.pixels, 0);
            expect(recipient.hitTestable(), findsOneWidget);
            final dock = tester.getRect(find.byType(SlideToApprove));
            final details = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(details);
            await tester.pumpAndSettle();
            expect(details.hitTestable(), findsOneWidget);
            expect(tester.getRect(find.byType(SlideToApprove)), dock);
            expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
            scroll.position.jumpTo(0);
            await tester.pumpAndSettle();
          }
          expect(tester.takeException(), isNull);
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario:
                'compact-${transparent ? 'transparent' : 'ordinary'}-review',
            viewport: viewport,
            primaryControls: [
              'Cancel request',
              tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            ],
            evidence: {
              'bodyMaxScrollExtent': scroll.position.maxScrollExtent,
              'safeAreaTop': 47,
              'safeAreaBottom': 34,
              'fullAddressMatchesNativeReview': true,
            },
          );
          if (viewport.textScale > 1) {
            await _captureRouteGuidance(
              tester,
              value,
              viewport,
              'compact-${transparent ? 'transparent' : 'ordinary'}-review-route',
            );
          }
          await _expectPaymentAccountOnlyInDetails(tester, value);
          await _closeController(tester, value.controller);
        },
      );
    }
  }

  const capture390 = (
    name: '390-light',
    size: Size(390, 844),
    textScale: 1.0,
    brightness: Brightness.light,
  );
  const capture320 = (
    name: '320-short-200-light',
    size: Size(320, 568),
    textScale: 2.0,
    brightness: Brightness.light,
  );
  for (final scenario in const [
    (
      name: 'shared-request-scanning',
      state: 'scanning',
      viewport: capture390,
      controls: ['Cancel'],
    ),
    (
      name: 'shared-request-review',
      state: 'review',
      viewport: capture390,
      controls: ['Cancel request', 'Slide to sign'],
    ),
    (
      name: 'shared-request-response',
      state: 'response',
      viewport: capture390,
      controls: ['Done'],
    ),
    (
      name: 'shared-request-response',
      state: 'response',
      viewport: capture320,
      controls: ['Done'],
    ),
  ]) {
    testWidgets('capture ${scenario.name} at ${scenario.viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, scenario.viewport, safeArea: true);
      final value = rig();
      if (scenario.state == 'scanning') {
        await value.controller.start();
        await _mountScreen(tester, value);
      } else {
        await _reachReview(tester, value);
      }
      if (scenario.state == 'response') {
        final approval = value.controller.approve();
        await _pumpFrames(tester, count: 6);
        await approval;
        await _pumpFrames(tester, count: 6);
        expect(
          find.descendant(
            of: find.byType(LazyQrFramePlayer),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint && widget.painter is QrMatrixPainter,
            ),
          ),
          findsOneWidget,
        );
      }

      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: scenario.name,
        viewport: scenario.viewport,
        primaryControls: scenario.state == 'review'
            ? [
                'Cancel request',
                tester
                    .widget<SlideToApprove>(find.byType(SlideToApprove))
                    .label,
              ]
            : scenario.controls,
        evidence: {
          'renderPath': 'SharedRequestScreen with real SharedRequestController and PlatformSigningRoundClient',
          'fixture': '../fixtures/app/spend_v2_review.json',
          'nativeAuthenticationExecuted': false,
          'physicalDeviceTested': false,
          'capturePosition': 'initial viewport',
        },
      );
      await _closeController(tester, value.controller);
    });
  }

  for (final viewport in captureViewports) {
    testWidgets('capture unsupported address at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final value = rig();
      await value.controller.start();
      await _mountScreen(tester, value);
      await value.emit(
        _event(value.id!, 'error', {'code': 'unsupported_address'}),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);

      expect(value.controller.hasCleanupFault, isFalse);
      expect(value.controller.hasOwner, isFalse);
      expect(find.text(ScreenCopy.mixedSaplingRefusalDetail), findsOneWidget);
      expect(find.textContaining('shield or move them first'), findsNothing);
      expect(find.textContaining('unsupported_address'), findsNothing);
      expect(find.text(ScreenCopy.close).hitTestable(), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(tester.takeException(), isNull);

      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'unsupported-address',
        viewport: viewport,
        primaryControls: const [ScreenCopy.close],
        evidence: {
          'renderPath': 'SharedRequestScreen with real SharedRequestController and PlatformSigningRoundClient',
          'nativeAuthenticationExecuted': false,
          'physicalDeviceTested': false,
          'failureCode': 'unsupported_address',
          'failureCodeVisible': false,
          'nextAction': ScreenCopy.mixedSaplingRefusalDetail,
        },
      );
      await _closeController(tester, value.controller);
    });
  }

  testWidgets('wrong-network refusal returns Home without opening Settings', (
    tester,
  ) async {
    final value = rig();
    await _mountScreen(tester, value);
    await value.controller.close(
      message: SharedRequestController.wrongNetworkMessage,
    );
    await _pumpFrames(tester);
    expect(vaultControl(VaultSemanticIds.settingsEntry), findsNothing);
    final closeButton = vaultControl(VaultSemanticIds.actionCloseRequest);
    expect(closeButton.hitTestable(), findsOneWidget);
    await tester.tap(closeButton);
    await _pumpFrames(tester);
    expect(value.exitCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one-time refusal closes without offering a hidden setting', (
    tester,
  ) async {
    final value = rig();
    await value.controller.start();
    await _mountScreen(tester, value);
    await value.emit(
      _event(value.id!, 'error', {
        'code': 'one_time_address_verification_disabled',
      }),
    );
    await value.flush();
    await _pumpFrames(tester, count: 6);

    expect(value.controller.hasCleanupFault, isFalse);
    expect(value.controller.hasOwner, isFalse);
    expect(find.text(ScreenCopy.oneTimeOffRefusal), findsOneWidget);
    expect(find.text(ScreenCopy.oneTimeOffRefusalDetail), findsOneWidget);
    expect(find.byType(SlideToApprove), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(vaultControl(VaultSemanticIds.settingsEntry), findsNothing);
    expect(find.textContaining('Settings'), findsNothing);
    final closeButton = vaultControl(VaultSemanticIds.actionCloseRequest);
    expect(closeButton.hitTestable(), findsOneWidget);
    await tester.tap(closeButton);
    await _pumpFrames(tester, count: 6);
    expect(value.exitCompleted, isTrue);
  });
  for (final viewport in captureViewports) {
    for (final scene in [
      'scan',
      'verifying',
      'refusal',
      'response',
      'preparing',
      'review',
    ]) {
      const kind = 'design';
      testWidgets('request $kind $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final hidden = scene == 'verifying' ? Completer<void>() : null;
        if (hidden != null) {
          addTearDown(() {
            if (!hidden.isCompleted) hidden.complete();
          });
        }
        final value = rig(hiddenFrameGate: hidden);

        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        final frame = Map<String, dynamic>.from(
          (publicQr['frames'] as List).single as Map,
        );
        // Repeating one frozen public QR exercises two-part control geometry.
        // It is not a generated multipart response or a current pairing claim.
        value.captureFrames = [frame, frame];

        if (scene == 'preparing') value.presentation.gate = Completer<void>();
        if (scene == 'scan' || scene == 'verifying' || scene == 'refusal') {
          await value.controller.start();
          await _mountScreen(tester, value);
          if (scene == 'scan') {
            await value.progress(unique: 5, expected: 20);
          } else if (scene == 'verifying') {
            await value.scanReady();
          } else {
            await value.emit(
              _event(value.id!, 'error', {'code': 'unsupported_address'}),
            );
          }
        } else {
          await _reachReview(tester, value);
          if (!scene.startsWith('review')) await value.controller.approve();
        }
        await value.flush();
        await _pumpFrames(tester, count: 8);
        if (scene == 'response') {
          final matrix = find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          );
          for (var frame = 0; frame < 8 && matrix.evaluate().isEmpty; frame++) {
            await tester.pump(const Duration(milliseconds: 1));
          }
          expect(matrix, findsOneWidget);
        }
        if (scene == 'verifying') {
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('Checking request…'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('shared-camera-preview')),
            findsNothing,
          );
          expect(find.byType(ScanProgressBar), findsOneWidget);
          expect(
            tester
                .widget<SharedScanViewport>(find.byType(SharedScanViewport))
                .semanticsMessage,
            '${ScreenCopy.checkingRequest} · 100%',
          );
          expect(
            tester
                .widget<SharedScanPresentation>(
                  find.byType(SharedScanPresentation),
                )
                .camera,
            isA<ColoredBox>().having(
              (box) => box.color,
              'pending camera fill',
              Colors.black,
            ),
          );
        }
        if (scene == 'scan' || scene == 'verifying') {
          final camera = tester.getRect(
            find.byKey(const ValueKey('scan-viewport-square')),
          );
          final visible = tester.getRect(
            find.byKey(const ValueKey('scan-modal-card')),
          );
          expect(
            vaultControl(VaultSemanticIds.requestCancel).hitTestable(),
            findsOneWidget,
          );
          expect(camera.top, greaterThanOrEqualTo(visible.top));
          expect(camera.bottom, lessThanOrEqualTo(visible.bottom));
        }
        if (scene == 'preparing') {
          expect(find.text('Preparing QR…'), findsOneWidget);
          expect(
            find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is QrMatrixPainter,
            ),
            findsNothing,
          );
        }
        if (scene == 'response') {
          expect(find.textContaining('Closes in'), findsNothing);
        }
        if (scene == 'review') {
          expect(find.textContaining('Review closes in'), findsNothing);
        }
        if (viewport.textScale == 1 && scene.startsWith('review')) {
          final dock = tester.getRect(find.byType(SlideToApprove));
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          final scroll = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          expect(scroll.position.pixels, 0);
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          expect(details.hitTestable(), findsOneWidget);
          expect(tester.getRect(find.byType(SlideToApprove)), dock);
          expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
          scroll.position.jumpTo(0);
          await tester.pumpAndSettle();
        } else if (viewport.textScale == 1) {
          for (final e in find.byType(Scrollable).evaluate()) {
            final scroll = (e as StatefulElement).state as ScrollableState;
            expect(
              scroll.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        if (scene == 'response' || scene == 'preparing') {
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final scroll = tester.getRect(find.byType(Scrollable).first);
          expect(plate.top, greaterThanOrEqualTo(scroll.top));
          expect(plate.bottom, lessThanOrEqualTo(scroll.bottom));
        }
        if (((scene != 'scan' && scene != 'verifying') ||
            const bool.fromEnvironment('UIUX_ROUND2_CAPTURE'))) {
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'request-design-$scene',
            viewport: viewport,
            primaryControls: [
              if (scene.startsWith('review'))
                tester
                    .widget<SlideToApprove>(find.byType(SlideToApprove))
                    .label,
              scene == 'response' || scene == 'preparing' ? 'Done' : 'Cancel',
            ],
            evidence: {
              'safeAreaTop': 47,
              'safeAreaBottom': 34,
              'nativeAuthenticationExecuted': false,
              'qrFixture': scene.startsWith('review')
                  ? 'none; public fixture review model'
                  : 'frozen public native-vault response-display; one static frame repeated for control geometry only',
              'currentPairingOrMultipartAcceptance': false,
            },
          );
        }
        final preparingPlate = scene == 'preparing'
            ? tester.getRect(find.byKey(const ValueKey('qr-plate-square')))
            : null;
        value.presentation.gate?.complete();
        if (preparingPlate != null) {
          await _pumpFrames(tester, count: 8);
          expect(
            tester.getRect(find.byKey(const ValueKey('qr-plate-square'))),
            preparingPlate,
          );
        }
        hidden?.complete();
        await _pumpFrames(tester);
        await _closeController(tester, value.controller);
      });
    }
  }
}
