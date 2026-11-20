import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/copy/controller_messages.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/lazy_qr_frame_player.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/review_details_components.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/review_presentation.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/scan_progress_bar.dart';
import 'package:vault/ui/scan_presentation_commit.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/vault_icon_finders.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/native');
const _codec = StandardMethodCodec();
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';
const _vault2064Capture = bool.fromEnvironment(
  'VAULT2064_SEND_DETAILS_CAPTURE',
);
const _vault2064ProductRevision = '92bd3b6b053eae7fddbb77b84f89d5b0d447272e';
const _vault2090FinancialCapture = bool.fromEnvironment(
  'VAULT2090_FINANCIAL_CAPTURE',
);

final _review = jsonDecode(
  File('test/fixtures/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

final class _DeniedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => false;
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

final class _PresentationService implements QrPresentationService {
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

  return {
    for (final entry in spendReviewFields(scenario).entries)
      entry.key: nativeValue(entry.value),
    'scope': {'kind': 'single'},
    'review_hash': _review['review_hash'],
  };
}

Map<String, dynamic> _sameRoundLinkedTexReview(
  Map<String, dynamic> source, {
  String intermediateRole = 'external_payment',
  String finalRole = 'external_payment',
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
    ..['global_ordinal'] = 0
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
    ..['global_ordinal'] = 1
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
        'address': 'textest1${List.filled(32, 'q').join()}',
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
  result['end_ordinal'] = 2;
  content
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
  return result;
}

void _expectApprovalNumeralLines(WidgetTester tester, String exact) {
  final label = find.byKey(const ValueKey('slide-to-approve-label'));
  final paragraphs = find.descendant(
    of: label,
    matching: find.byType(RichText),
    matchRoot: true,
  );
  final glyphs = <({String char, Rect rect})>[];
  final currency = <({String char, Rect rect})>[];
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
      final numeric = RegExp(r'[0-9.]').hasMatch(text[index]);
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
        reason: 'Each visible amount character must be laid out',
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
      if (numeric) {
        glyphs.add((char: text[index], rect: rect));
      } else if ('TAZ'.contains(text[index])) {
        currency.add((char: text[index], rect: rect));
      }
    }
  }
  expect(visible.toString(), contains('Slide to send'));
  expect(visible.toString(), contains('TAZ'));
  expect(currency.map((g) => g.char).join(), 'TAZ');
  expect(
    glyphs.map((g) => g.char).join(),
    exact,
    reason:
        'The visible control retains every exact digit and the decimal point',
  );
  final dot = glyphs.indexWhere((g) => g.char == '.');
  final integer = dot == -1 ? glyphs : glyphs.sublist(0, dot);
  final fraction = dot == -1
      ? <({String char, Rect rect})>[]
      : glyphs.sublist(dot + 1);
  for (final run in [integer, fraction, currency]) {
    if (run.isEmpty) continue;
    for (final glyph in run) {
      expect(
        (glyph.rect.center.dy - run.first.rect.center.dy).abs(),
        lessThan(1),
        reason: 'Only the decimal boundary may reflow; never split the integer or fractional digits',
      );
    }
  }
  if (dot != -1) {
    final y = glyphs[dot].rect.center.dy;
    expect(
      (y - integer.last.rect.center.dy).abs() < 1 ||
          (y - fraction.first.rect.center.dy).abs() < 1,
      isTrue,
      reason: 'The decimal point must stay with one complete numeric run',
    );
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
    CameraService? permissionCamera,
  }) : nativeReview = nativeReview ?? _review {
    messenger.setMockMethodCallHandler(_channel, _handleCall);
    controller = SharedRequestController(
      PlatformSharedSpendService(),
      waitForHiddenFrame: () async {
        hiddenFrames++;
        await hiddenFrameGate?.future;
      },
      camera: permissionCamera ?? _AllowedCamera(),
      now: now,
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
  int? responseLifetimeMs;
  bool untimedLifetime = false;
  int reviewLifetimeMs = 300000;
  int finishCalls = 0;

  Future<Map<String, dynamic>> _finish(String operationId) async {
    finishCalls++;
    if (cancelFirstPasscode && finishCalls == 1) {
      throw PlatformException(code: 'vault_cancelled');
    }
    return finishReply?.future ??
        {
          'version': 1,
          'id': operationId,
          'phase': 'response',
          'displayId': _display,
          'frameCount': captureFrames?.length ?? 1,
          'lifetime': untimedLifetime
              ? {'kind': 'untimed'}
              : {'kind': 'timed', 'remainingMs': responseLifetimeMs ?? 300000},
        };
  }

  Future<Object?> _handleCall(MethodCall call) async {
    calls.add(call);
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final operationId = arguments['id'] as String;
    id ??= operationId;
    return switch (call.method) {
      'startSigningScan' => {
        'version': 1,
        'id': operationId,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': true,
        'lifetime': untimedLifetime
            ? {'kind': 'untimed'}
            : {'kind': 'timed', 'remainingMs': 300000},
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
        'count': captureFrames?.length ?? 1,
        'size': captureFrames?[arguments['index'] as int]['size'] ?? 21,
        'modules': Uint8List.fromList(
          (captureFrames?[arguments['index'] as int]['modules'] as String? ??
                  '1${List.filled(440, '0').join()}')
              .codeUnits,
        ),
      },
      'cancelSigningScan' => {
        'version': 1,
        'id': operationId,
        'status': 'revoked',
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
      'lifetime': untimedLifetime
          ? {'kind': 'untimed'}
          : {'kind': 'timed', 'remainingMs': 240000},
    }),
  );

  Future<void> scanReady() => emit(
    _event(id!, 'scanReady', {
      'handle': _handle,
      'lifetime': untimedLifetime
          ? {'kind': 'untimed'}
          : {'kind': 'timed', 'remainingMs': 300000},
    }),
  );

  Future<void> reviewReady() async {
    if (!_reviewReply.isCompleted) {
      _reviewReply.complete({
        'version': 1,
        'id': id!,
        'outcome': 'reviewed',
        'phase': 'reviewing',
        'ownerId': id!,
        'reviewId': _handle,
        'binding': _handle,
        'review': signingRoundReviewFixture(id!, nativeReview),
        'lifetime': untimedLifetime
            ? {'kind': 'untimed'}
            : {'kind': 'timed', 'remainingMs': reviewLifetimeMs},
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
    messenger.setMockMethodCallHandler(_channel, null);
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

Future<void> _mountScreen(
  WidgetTester tester,
  _ScreenRig rig, {
  Future<void> Function()? onOpenVaultSettings,
  Future<void> Function()? onOpenApplicationSettings,
  bool isPassphraseWallet = false,
}) async {
  final screen = SharedRequestScreen(
    controller: rig.controller,
    accountName: rig.accountName,
    isPassphraseWallet: isPassphraseWallet,
    onExit: rig.closeFromScreen,
    cameraBuilder: rig.camera.build,
    presentationService: rig.presentation,
    onOpenVaultSettings: onOpenVaultSettings,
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
}) async {
  await rig.controller.start();
  await _mountScreen(tester, rig, isPassphraseWallet: isPassphraseWallet);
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
  await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
  await tester.pumpAndSettle();
  final route = find.byType(ReviewRoute);
  if (route.evaluate().isEmpty) {
    await tester.ensureVisible(find.text(ScreenCopy.signingWith));
    await _pumpFrames(tester);
    expect(find.text(ScreenCopy.toRecipient), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(ScreenCopy.intentTotal),
      ),
      findsOneWidget,
    );
    await captureDesignSurface(
      tester,
      boundaryKey: rig.boundaryKey,
      scenario: scenario,
      viewport: viewport,
      primaryControls: [ScreenCopy.close],
      evidence: {'singleSendDetails': true, 'routeSummaryRemoved': true},
    );
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    return;
  }
  await tester.ensureVisible(route);
  await _pumpFrames(tester);
  final routeRect = tester.getRect(route);
  final bodyRect = tester.getRect(
    find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        )
        .last,
  );
  expect(routeRect.top, greaterThanOrEqualTo(bodyRect.top));
  expect(routeRect.bottom, lessThanOrEqualTo(bodyRect.bottom));
  for (final element
      in find.descendant(of: route, matching: find.byType(Text)).evaluate()) {
    final widget = element.widget as Text;
    final text = widget.data!;
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byWidget(widget),
    );
    expect(
      paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      ),
      hasLength(1),
      reason: 'The full route fact "$text" is readable without splitting',
    );
  }
  expect(
    vaultControl(VaultSemanticIds.actionClose).last.hitTestable(),
    findsOneWidget,
  );
  await captureDesignSurface(
    tester,
    boundaryKey: rig.boundaryKey,
    scenario: scenario,
    viewport: viewport,
    primaryControls: const ['Close'],
    evidence: const {
      'sourceAndDestinationFullyVisible': true,
      'routeFactsRemainWhole': true,
      'existingDetailsCloseReachable': true,
    },
  );
  await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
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

Future<void> _captureVault2064SendDetails(
  WidgetTester tester,
  _ScreenRig rig,
  CaptureViewport viewport,
) async {
  await _reachReview(tester, rig);
  final review = (rig.controller.review! as SharedRoundReviewReady)
      .review
      .members
      .single
      .review
      .review;
  await tester.ensureVisible(
    vaultControl(VaultSemanticIds.reviewTransactionDetails),
  );
  await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
  await tester.pumpAndSettle();

  final sheet = find.byType(BottomSheet);
  expect(sheet, findsOneWidget);
  final verticalScroll = find.descendant(
    of: sheet,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is SingleChildScrollView &&
          widget.scrollDirection == Axis.vertical,
    ),
  );
  expect(verticalScroll, findsOneWidget);
  final position = tester
      .state<ScrollableState>(
        find.descendant(of: verticalScroll, matching: find.byType(Scrollable)),
      )
      .position;
  expect(
    find.descendant(
      of: sheet,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is VaultChunkedValue &&
            widget.value == review.payments.single.address,
      ),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(
      of: sheet,
      matching: find.text(ScreenCopy.offlineChainLimit),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(
      of: sheet,
      matching: find.text(ScreenCopy.technicalDetails),
    ),
    findsOneWidget,
  );
  expect(find.text(ScreenCopy.requestDigest), findsNothing);

  final maxScrollExtent = position.maxScrollExtent;
  for (final (name, offset) in [
    ('top', 0.0),
    ('middle', maxScrollExtent / 2),
    ('end', maxScrollExtent),
  ]) {
    position.jumpTo(offset);
    await _pumpFrames(tester);
    expect(position.pixels, closeTo(offset, 0.01));
    await captureDesignSurface(
      tester,
      boundaryKey: rig.boundaryKey,
      scenario: 'vault2064-single-send-details-$name',
      viewport: viewport,
      devicePixelRatio: 3,
      primaryControls: const [ScreenCopy.close],
      evidence: {
        'position': name,
        'scrollOffset': position.pixels,
        'maxScrollExtent': maxScrollExtent,
        'productSourceRevision': _vault2064ProductRevision,
        'fixture': 'spend_v2_review.json via SharedRequestScreen',
        'actualTransactionDetailsSheet': true,
        'fullAddressPreserved': true,
        'warningPreserved': ScreenCopy.offlineChainLimit,
        'technicalDetailsCollapsed': true,
        'externalPaymentZat': review.externalPaymentZat,
        'feeZat': review.feeZat,
        'externalDebitZat': review.externalDebitZat,
      },
    );
  }

  await tester.tap(vaultControl(VaultSemanticIds.actionClose));
  await tester.pumpAndSettle();
  await _closeController(tester, rig.controller);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final rigs = <_ScreenRig>[];

  for (final (code, title, body, retry) in [
    (
      'invalid_input',
      ScreenCopy.requestMalformed,
      ScreenCopy.retryUnreadableRequest,
      true,
    ),
    (
      'binding_mismatch',
      ScreenCopy.requestAccountMismatch,
      ScreenCopy.checkRequestAccount,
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
      ScreenCopy.requestUnavailable,
      controllerMessageText(
        const ControllerMessage(ControllerMessageCode.unsupportedRequest),
      ),
      false,
    ),
    (
      'unsupported_version',
      ScreenCopy.requestUnavailable,
      controllerMessageText(
        const ControllerMessage(
          ControllerMessageCode.unsupportedRequestVersion,
        ),
      ),
      false,
    ),
    (
      'round_continuation_unavailable',
      ScreenCopy.requestUnavailable,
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
            home: SharedRequestScreen(
              controller: controller,
              onExit: () async {},
              presentationService: _PresentationService(),
            ),
          ),
        );
        final starting = controller.start();
        await _pumpFrames(tester, count: 12);
        await starting;
        expect(find.text(title), findsOneWidget);
        expect(find.text(body), findsOneWidget);
        expect(
          find.text(ScreenCopy.tryAgain),
          retry ? findsOneWidget : findsNothing,
        );
        expect(find.text("Request could not be opened"), findsNothing);
        expect(find.text(ScreenCopy.scanNewRequest), findsNothing);
        expect(controller.responseFailureCode, code);
        expect(find.text(ScreenCopy.failureCode(code)), findsNothing);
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
        expect(
          find.textContaining('Update Vizor Vault'),
          code == 'unsupported_request' || code == 'unsupported_version'
              ? findsOneWidget
              : findsNothing,
        );
        expect(service.approvals, isEmpty);
      },
    );
  }

  setUpAll(loadCaptureFonts);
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
    Completer<Map<String, dynamic>>? finishReply,
    Completer<void>? hiddenFrameGate,
    bool cancelFirstPasscode = false,
    bool failResponseFrame = false,
    Object? responseFrameFailure,
    AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
    bool captureOverlay = false,
    Map<String, dynamic>? nativeReview,
    CameraService? permissionCamera,
    Duration Function()? now,
  }) {
    final value = _ScreenRig(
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
    );
    rigs.add(value);
    return value;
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
          expect(find.text('Net in'), findsNothing);
          expect(find.text('Net out'), findsNothing);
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

  for (final viewport in const <CaptureViewport>[
    (
      name: '390-light',
      size: Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ),
    (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ),
    (
      name: '320-200-light',
      size: Size(320, 740),
      textScale: 2,
      brightness: Brightness.light,
    ),
  ]) {
    for (final scene in [
      'single',
      'multipart-paused',
      'timed',
      'round-position',
    ]) {
      testWidgets('vault2086 response $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        final frame = Map<String, dynamic>.from(
          (publicQr['frames'] as List).single as Map,
        );
        late SharedRequestController controller;
        late GlobalKey boundary;
        if (scene == 'round-position') {
          final native = jsonDecode(
            File('test/fixtures/signing_round_owned_transparent_review.json')
                .readAsStringSync(),
          ) as Map<String, dynamic>;
          final service = RecordingSharedSpendService(
            canonicalRound: true,
            autoClose: false,
            roundReviewBuilder: (id) => {
              ...native,
              'operation_id': id,
              'review_binding': sharedSpendFixtureHandle,
            },
          )..presentationFrame = frame;
          service.installChannel();
          controller = SharedRequestController(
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
          boundary = GlobalKey();
          await controller.start();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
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
        } else {
          final value = rig(captureOverlay: true)
            ..captureFrames = scene == 'single' ? [frame] : [frame, frame]
            ..untimedLifetime = scene != 'timed'
            ..responseLifetimeMs = 125000;
          await _reachReview(tester, value);
          controller = value.controller;
          boundary = value.boundaryKey;
        }
        expect(controller.phase, RequestPhase.reviewing);
        await controller.approve();
        await _pumpFrames(tester, count: 12);
        expect(controller.phase, RequestPhase.responded);
        final matrix = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is QrMatrixPainter,
        );
        for (var tick = 0; tick < 10 && matrix.evaluate().isEmpty; tick++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(matrix, findsOneWidget);
        if (scene != 'single') {
          await tester.ensureVisible(vaultControl(VaultSemanticIds.qrPause));
          await tester.pump();
          await tester.tap(vaultControl(VaultSemanticIds.qrPause));
          await tester.pump(const Duration(milliseconds: 160));
          expect(find.text('Play'), findsOneWidget);
          expect(find.text('Next'), findsOneWidget);
        }
        if (scene == 'round-position') {
          expect(find.text(ScreenCopy.requestOf(2, 2)), findsOneWidget);
        }
        if (scene == 'timed') {
          expect(find.byKey(const ValueKey('qr-time-left')), findsOneWidget);
        }
        final responseScroll = tester
            .widget<SingleChildScrollView>(
              find.byKey(const ValueKey('shared-request-scroll')),
            )
            .controller!;
        responseScroll.jumpTo(0);
        await tester.pump();
        Future<void> snapshot(String suffix) => captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'vault2086-response-$scene$suffix',
          viewport: viewport,
          primaryControls: const [],
          devicePixelRatio: 3,
          evidence: const {
            'productSource': String.fromEnvironment(
              'VAULT_CAPTURE_SOURCE_REVISION',
              defaultValue: 'working-tree',
            ),
            'renderingDartFile': 'app/lib/ui/shared_request_screen.dart;app/lib/ui/qr_frame_player.dart',
            'fixture': 'fixtures/native-vault/response-display.json; repeated raster for multipart geometry only',
            'nativeAuthenticationExecuted': false,
            'physicalDeviceTested': false,
          },
        );
        await snapshot('');
        final scroll = tester
            .widget<SingleChildScrollView>(
              find.byKey(const ValueKey('shared-request-scroll')),
            )
            .controller!;
        if (scroll.position.maxScrollExtent > 1) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
          await tester.pump();
          await snapshot('-bottom');
        }
        await _closeController(tester, controller);
      }, skip: !const bool.fromEnvironment('VAULT2086_RESPONSE_CAPTURE'));
    }
  }

  void expectRequestBodyTop(
    WidgetTester tester, {
    required double bottom,
    bool qrAligned = false,
  }) {
    final finder = find.byKey(const ValueKey('shared-request-scroll'));
    final scroll = tester.widget<SingleChildScrollView>(finder);
    final content = scroll.child! as Container;
    final column = find
        .descendant(of: finder, matching: find.byType(Column))
        .first;
    final headerBottom = tester.getBottomLeft(find.byType(AppBar)).dy;
    final viewport = tester.getSize(finder).height;
    final free = (viewport - 20 - bottom - tester.getSize(column).height).clamp(
      0.0,
      double.infinity,
    );
    expect(
      tester.getTopLeft(column).dy - headerBottom,
      closeTo(20 + (qrAligned ? free * .4 : 0), .01),
    );
    expect(
      content.constraints!.minHeight,
      closeTo(viewport - 20 - bottom, .01),
    );
  }

  for (final viewport in remainingScreenViewports) {
    testWidgets('request permission card ${viewport.name}', (tester) async {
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
      expect(find.byType(VaultStatusPanel), findsNothing);
      expect(find.byType(OutlinedButton), findsOneWidget);
      expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
      expect(
        find.text(controllerMessageText(value.controller.message!)),
        findsOneWidget,
      );
      final close = vaultControl(VaultSemanticIds.requestCancel);
      expect(tester.getSemantics(close).label, ScreenCopy.cancelRequest);
      final button = vaultControlDescendant<IconButton>(
        VaultSemanticIds.requestCancel,
      );
      expect(tester.getSize(button), const Size(44, 44));
      final style = tester
          .widget<Text>(find.text(ScreenCopy.scanRequest))
          .style!;
      expect(style.fontFamily, 'Young Serif');
      expect(style.fontSize, 24);
      expect(style.height, closeTo(28 / 24, .001));
      expect(
        vaultControl(VaultSemanticIds.actionCloseRequest).hitTestable(),
        findsOneWidget,
      );

      if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'request-camera-denied',
          viewport: viewport,
          primaryControls: ['Open Settings', 'Close request'],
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
            primaryControls: ['Open Settings', 'Close request'],
          );
        }
      }
      final settings = vaultControl(VaultSemanticIds.actionOpenSettings);
      await tester.ensureVisible(settings);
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

  for (final code in [
    ControllerMessageCode.cameraAccessReturnAndRetry,
    ControllerMessageCode.cameraAccessRetry,
    ControllerMessageCode.applicationSettingsOpenFailed,
  ]) {
    testWidgets('request access failure remains inside the card: $code', (
      tester,
    ) async {
      final value = rig(permissionCamera: _DeniedCamera());
      value.controller.message = ControllerMessage(code);
      await _mountScreen(tester, value, onOpenApplicationSettings: () async {});
      expect(find.byType(SharedScanPresentation), findsOneWidget);
      expect(find.byType(VaultStatusPanel), findsNothing);
      expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
      expect(
        find.text(controllerMessageText(ControllerMessage(code))),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.actionOpenSettings), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionCloseRequest), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionRetry));
      await _pumpFrames(tester);
      expect(
        value.controller.message?.code,
        ControllerMessageCode.cameraPermissionRequired,
      );
    });
  }

  for (final viewport in captureViewports.where(
    (v) => v.brightness == Brightness.light,
  )) {
    testWidgets('common request review and approval spacing ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await _reachReview(tester, value);
      expectRequestBodyTop(tester, bottom: 0);
      expect(
        find.byKey(const ValueKey('review-request-context')),
        findsNothing,
      );
      final frozen = value.controller.review;
      final signing = value.controller.approve();
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(value.controller.review, same(frozen));
      expectRequestBodyTop(tester, bottom: 0);
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        'frameCount': 1,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      });
      await signing;
      await _pumpFrames(tester, count: 8);
      expect(value.controller.phase, RequestPhase.responded);
      expectRequestBodyTop(tester, bottom: 16, qrAligned: true);
      if (viewport.textScale == 1) {
        final scroll = tester.widget<SingleChildScrollView>(
          find.byKey(const ValueKey('shared-request-scroll')),
        );
        expect(scroll.controller!.position.maxScrollExtent, 0);
      }
      await _closeController(tester, value.controller);
    });

    testWidgets('common request voting spacing ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => service.votingRoundReview(id),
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
      service.emitScanReady(controller.operationId!, remainingMs: 300000);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);
      expect(find.text(ScreenCopy.delegateVotingPower), findsOneWidget);
      expectRequestBodyTop(tester, bottom: 20);
      await _closeController(tester, controller);
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'linked request context stays before sender through approval $scale',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'context',
          size: scale == 1 ? const Size(390, 844) : const Size(320, 740),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        final native = jsonDecode(
          File('test/fixtures/signing_round_owned_transparent_review.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        final service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => {
            ...native,
            'operation_id': id,
            'review_binding': sharedSpendFixtureHandle,
          },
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
          final group = find.byKey(const ValueKey('review-request-context'));
          final position = find.text(ScreenCopy.requestOf(2, 2));
          final linked = find.text(ScreenCopy.linkedSequence);
          final sender = find.byKey(const ValueKey('verified-value-source'));
          expect(linked, findsOneWidget);
          expect(
            find.descendant(of: group, matching: position),
            findsOneWidget,
          );
          expect(find.descendant(of: group, matching: linked), findsOneWidget);
          expect(
            tester.getTopLeft(group).dy -
                tester.getBottomLeft(find.byType(AppBar)).dy,
            closeTo(20, .01),
          );
          expect(
            tester.getTopLeft(linked).dy,
            tester.getBottomLeft(position).dy,
          );
          expect(
            tester.getTopLeft(sender).dy - tester.getBottomLeft(group).dy,
            closeTo(16, .01),
          );
          for (final item in [position, linked]) {
            final style = tester.widget<Text>(item).style!;
            expect(style.fontSize, 16);
            expect(style.height, 21 / 16);
            expect(style.color, tester.element(item).secondaryText);
          }
          expect(find.text(ScreenCopy.zcashTestnet), findsNothing);
          expect(find.text(' · ${ScreenCopy.zcashTestnet}'), findsNothing);
        }

        expectContext();
        final frozen = controller.review;
        final signing = controller.approve();
        await _pumpFrames(tester);
        expect(controller.phase, RequestPhase.authorizing);
        expect(controller.review, same(frozen));
        expectContext();
        finish.complete();
        await signing;
        await _pumpFrames(tester);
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
      service.emitScanReady(controller.operationId!, remainingMs: 300000);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);
      final round = (controller.review! as SharedRoundReviewReady).review;
      final amount = formatReviewZecAmount(round.shieldedValueIncreaseZat);
      final approvalLabel = ScreenCopy.slideTo(
        ScreenCopy.protectAmountVerb(amount),
      );

      expect(round.allMembersShielding, isTrue);
      expect(round.shieldedValueIncreaseZat, count * 90000);
      expect(find.text(ScreenCopy.youShield), findsOneWidget);
      expect(find.text(ScreenCopy.transactionCount(count)), findsOneWidget);
      expect(find.text(ScreenCopy.retainedPublicInputPrivacy), findsOneWidget);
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
          service.emitScanReady(controller.operationId!, remainingMs: 300000);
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
            find.text(ScreenCopy.retainedPublicInputPrivacy),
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

  testWidgets(
    'same-round linked TEX excludes its temporary transparent output from approval',
    (tester) async {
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
      service.emitScanReady(controller.operationId!, remainingMs: 300000);
      await _pumpFrames(tester);
      await _finishScanCompletion(tester);

      final round = (controller.review! as SharedRoundReviewReady).review;
      final rawMemberPaymentZat = round.members.fold<int>(
        0,
        (sum, member) => sum + member.review.review.externalPaymentZat,
      );
      final approvalLabel = ScreenCopy.slideTo(
        ScreenCopy.sendAmountVerb(
          formatReviewZecAmount(round.paymentOutputZat),
        ),
      );

      expect(rawMemberPaymentZat, 210000);
      expect(round.intermediates, hasLength(1));
      expect(round.intermediates.single.parentOrdinal, 0);
      expect(round.intermediates.single.pool, SpendPool.transparent);
      expect(round.intermediates.single.actionIndex, 0);
      expect(round.intermediates.single.valueZat, 110000);
      expect(round.paymentOutputZat, 100000);
      expect(round.hasExternalPayment, isTrue);
      expect(approvalLabel, 'Slide to send 0.001 TAZ');
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        approvalLabel,
      );
      expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
      expect(find.text('Slide to send 0.0021 TAZ'), findsNothing);
      await _closeController(tester, controller);
    },
  );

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

    expect(ownedPayment.paymentOutputZat, 100000);
    expect(ownedPayment.hasExternalPayment, isFalse);
    expect(internal.paymentOutputZat, 0);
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
    service.emitScanReady(controller.operationId!, remainingMs: 300000);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    final round = (controller.review! as SharedRoundReviewReady).review;
    final approvalLabel = ScreenCopy.slideTo(
      ScreenCopy.sendAmountVerb(formatReviewZecAmount(0)),
    );

    expect(round.externalOutgoingZat, 0);
    expect(round.hasExternalPayment, isTrue);
    expect(find.text(ScreenCopy.youSend), findsOneWidget);
    expect(find.text(ScreenCopy.privateIntent), findsOneWidget);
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
      File('test/fixtures/output-roles/self-mainnet.native-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ...source,
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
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
    service.emitScanReady(controller.operationId!, remainingMs: 300000);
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
    expect(round.paymentOutputZat, amount);
    expect(find.text(ScreenCopy.youSend), findsOneWidget);
    expect(find.text(ScreenCopy.retainedCrossPoolPrivacy), findsOneWidget);
    final approvalLabel = ScreenCopy.slideTo(
      ScreenCopy.sendAmountVerb(formatReviewZecAmount(amount)),
    );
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
    service.emitScanReady(controller.operationId!, remainingMs: 300000);
    await _pumpFrames(tester);
    await _finishScanCompletion(tester);
    final round = (controller.review! as SharedRoundReviewReady).review;
    final amount = formatReviewZecAmount(round.internalOutputZat);
    final approvalLabel = ScreenCopy.slideTo(ScreenCopy.moveAmountVerb(amount));

    expect(round.allMembersInternalMove, isTrue);
    expect(round.internalOutputZat, 2 * 990000);
    expect(find.text(ScreenCopy.youMove), findsOneWidget);
    expect(find.text(ScreenCopy.movedWithinWallet), findsOneWidget);
    expect(
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
      approvalLabel,
    );
    expect(find.bySemanticsLabel(approvalLabel), findsOneWidget);
    await _closeController(tester, controller);
  });
  testWidgets('common request remaining round owns the sole header close', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ...service.defaultRoundReview(id),
        'roundCount': 2,
        'final_round': false,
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
    service.emitScanReady(controller.operationId!);
    await _pumpFrames(tester);
    await controller.approve();
    await controller.hideResponse(completedNormally: true);
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.remainingRoundExitFence, isNotNull);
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
    expect(find.byType(VaultCloseButton), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.requestCancel), findsNothing);
    await tester.tap(
      vaultControlDescendant<IconButton>(VaultSemanticIds.actionClose),
    );
    await _pumpFrames(tester);
    expect(exits, 1);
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
          'lifetime': {'kind': 'timed', 'remainingMs': 120000},
          'stagedFinalCandidate': false,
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
          value.controller.prepareUnifiedSelectionCommit(
            adoption,
            const TimedQrLifetime(Duration(seconds: 120)),
          ),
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
          initialVerifying ? AppColors.darkGround : AppColors.lightGround,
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
      expect(find.byType(PassphraseWalletBadge), findsOneWidget);
      final frozen = value.controller.review;
      expect(value.finishCalls, 0);
      await _completeApprovalSlide(tester, pointer: 2066);
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(find.byType(PassphraseWalletBadge), findsOneWidget);
      expect(find.text(ScreenCopy.signingRequest), findsOneWidget);
      expect(value.controller.review, same(frozen));
      expect(value.finishCalls, 1);
      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        'frameCount': 1,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      });
      await value.flush();
      await _pumpFrames(tester);
      await _closeController(tester, value.controller);
    },
  );

  testWidgets('pending signing does not ask for the completed PIN again', (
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
        'frameCount': 1,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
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
    expect(find.text('Approve payment'), findsNothing);
    expect(value.controller.review, same(frozen));
    finish.complete({
      'version': 1,
      'id': value.id,
      'phase': 'response',
      'displayId': _display,
      'frameCount': 1,
      'lifetime': {'kind': 'timed', 'remainingMs': 120000},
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
          await _reachReview(tester, value);
          final slide = tester.widget<SlideToApprove>(
            find.byType(SlideToApprove),
          );
          expect(slide.label, 'Slide to send $exact TAZ');
          expect(slide.compactLabel, 'Slide to send $exact TAZ');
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
          _expectApprovalNumeralLines(tester, exact);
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
            'You send $exact TAZ\nFrom Account 0\n · Zcash testnet',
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
          await _closeController(tester, value.controller);
        },
      );
    }
  }

  for (final (message, title, icon, body)
      in <(ControllerMessage, String, VaultGlyph, String?)>[
        (
          SharedRequestController.expiredMessage,
          'Review expired',
          VaultGlyph.timerOff,
          null,
        ),
        (
          SharedRequestController.wrongNetworkMessage,
          'Wrong network',
          VaultGlyph.swap,
          ScreenCopy.wrongNetworkCause,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.requestVerificationRetry,
          ),
          "Couldn't verify this request",
          VaultGlyph.shieldAlert,
          null,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.signedResponseUnavailable,
          ),
          'Signed response unavailable',
          VaultGlyph.qr,
          'Check your wallet app before signing again.',
        ),
        (
          SharedRequestController.cleanupMessage,
          'Restart Vizor Vault',
          VaultGlyph.retry,
          controllerMessageText(SharedRequestController.cleanupMessage),
        ),
        (
          SharedRequestController.walletAccessMessage,
          'Wallet access unavailable',
          VaultGlyph.wallet,
          controllerMessageText(SharedRequestController.walletAccessMessage),
        ),
        (
          SharedRequestController.resourceLimitMessage,
          'Request exceeds supported limits',
          VaultGlyph.warning,
          'Return to your wallet app to prepare a new request.',
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestClosed),
          'Request closed',
          VaultGlyph.close,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestStopped),
          'Request cancelled',
          VaultGlyph.close,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestNotApproved),
          'Request not approved',
          VaultGlyph.lock,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingNotApproved),
          'Signing not approved',
          VaultGlyph.lock,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingStopped),
          'Signing stopped',
          VaultGlyph.stopCircle,
          'Signing stopped. Scan a new request when you are ready.',
        ),
        (
          SharedRequestController.unsupportedAddressMessage,
          "This payment can't be signed here",
          VaultGlyph.blocked,
          controllerMessageText(
            SharedRequestController.unsupportedAddressMessage,
          ),
        ),
        (
          SharedRequestController.consensusBranchExpiryMessage,
          'Expiry height is too early',
          VaultGlyph.timerOff,
          controllerMessageText(
            SharedRequestController.consensusBranchExpiryMessage,
          ),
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
      expect(
        find.descendant(
          of: find.byType(VaultStatusPanel),
          matching: findVaultIcon(icon),
        ),
        findsOneWidget,
      );
      expect(
        find.text(controllerMessageText(message)),
        body == controllerMessageText(message) ? findsOneWidget : findsNothing,
      );
      if (body case final body?) expect(find.text(body), findsOneWidget);
      expect(find.text('Could not open this request'), findsNothing);
    });
  }

  testWidgets('a timed signed response preserves its known expiry cause', (
    tester,
  ) async {
    var now = Duration.zero;
    final value = rig(now: () => now)..responseLifetimeMs = 1000;
    await _reachReview(tester, value);
    await value.controller.approve();
    await value.flush();
    await _pumpFrames(tester, count: 6);
    expect(value.controller.phase, RequestPhase.responded);

    now = const Duration(seconds: 1);
    await tester.pump(const Duration(seconds: 1));
    await value.flush();
    await _pumpFrames(tester, count: 8);

    expect(find.text('Signed response expired'), findsOneWidget);
    expect(findVaultIcon(VaultGlyph.timerOff), findsOneWidget);
    expect(find.text('Could not open this request'), findsNothing);
  });

  testWidgets(
    'timed response shows retained time below its card without live-announcing ticks',
    (tester) async {
      var now = Duration.zero;
      final value = rig(now: () => now)
        ..responseLifetimeMs = 125000
        ..captureFrames = [
          {'size': 21, 'modules': '1${List.filled(440, '0').join()}'},
          {'size': 21, 'modules': '1${List.filled(440, '0').join()}'},
        ];
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);
      await value.controller.approve();
      await value.flush();
      await _pumpFrames(tester, count: 8);

      final controls = find.byKey(const ValueKey('qr-frame-controls'));
      final pill = find.byKey(const ValueKey('qr-time-left'));
      expect(value.controller.phase, RequestPhase.responded);
      expect(
        find.descendant(of: controls, matching: find.text('Part 1 of 2')),
        findsOneWidget,
      );
      expect(find.descendant(of: controls, matching: pill), findsNothing);
      expect(
        tester.getRect(pill).top,
        greaterThan(
          tester.getRect(find.byKey(const ValueKey('response-qr-card'))).bottom,
        ),
      );
      expect(find.text('Closes in 2:05'), findsOneWidget);
      var data = tester.getSemantics(pill).getSemanticsData();
      expect(data.value, 'Closes in 2:05');
      expect(data.flagsCollection.isLiveRegion, isFalse);

      now = const Duration(seconds: 61);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 1:04'), findsOneWidget);
      expect(value.controller.responseRemaining, const Duration(seconds: 64));

      now = const Duration(milliseconds: 124200);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 0:01'), findsOneWidget);

      now = const Duration(seconds: 126);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 0:00'), findsOneWidget);
      expect(value.controller.responseRemaining, Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      data = tester.getSemantics(pill).getSemanticsData();
      expect(data.value, 'Closes in 0:00');
      expect(data.flagsCollection.isLiveRegion, isFalse);
      await _closeController(tester, value.controller);
      semantics.dispose();
    },
  );

  testWidgets('untimed response shows no time-left pill', (tester) async {
    final value = rig()..untimedLifetime = true;
    await _reachReview(tester, value);
    await value.controller.approve();
    await value.flush();
    await _pumpFrames(tester, count: 8);

    expect(value.controller.phase, RequestPhase.responded);
    expect(value.controller.hasTimedResponseDeadline, isFalse);
    expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
    expect(find.textContaining('Closes in'), findsNothing);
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
        await _reachReview(tester, value);
        final number = find.descendant(
          of: find.byKey(const ValueKey('review-headline-number')),
          matching: find.byType(RichText),
        );
        final visible = number
            .evaluate()
            .map(
              (e) => (e.widget as RichText).text.toPlainText(
                includeSemanticsLabels: false,
              ),
            )
            .join();
        expect(visible, '$expected TAZ');
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Slide to send $expected TAZ',
        );
        expect(
          find.bySemanticsLabel(
            'You send $expected TAZ\nFrom Account 0\n · Zcash testnet',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await _closeController(tester, value.controller);
      },
    );
  }

  for (final viewport in captureViewports) {
    testWidgets(
      'multiple recipients retain every address and fixed dock ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final value = rig(
          nativeReview: _nativeMigrationReview('many-recipients'),
        );
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        value.captureFrames = [
          Map<String, dynamic>.from((publicQr['frames'] as List).single as Map),
        ];
        await _reachReview(tester, value);
        final dock = tester.getRect(find.byType(SlideToApprove));
        final approval = tester
            .widget<SlideToApprove>(find.byType(SlideToApprove))
            .label;
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'shared-multiple-recipient-review',
          viewport: viewport,
          primaryControls: ['Cancel request', approval],
          evidence: const {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'recipientCount': 8,
          },
        );
        for (var index = 0; index < 8; index++) {
          final address = find.byKey(
            ValueKey('verified-value-output-address-$index'),
          );
          await tester.ensureVisible(address);
          await _pumpFrames(tester);
          expect(address.hitTestable(), findsOneWidget);
          final full = tester.widget<VaultChunkedValue>(
            find.descendant(
              of: address,
              matching: find.byType(VaultChunkedValue),
            ),
          );
          expect(full.semanticsLabel, ScreenCopy.fullAddress(full.value));
          expect(tester.getRect(find.byType(SlideToApprove)), dock);
          expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'shared-multiple-recipient-address-${index + 1}',
            viewport: viewport,
            primaryControls: ['Cancel request', approval],
            evidence: {
              'recipientOrdinal': index + 1,
              'recipientCount': 8,
              'fullAddressVisible': true,
              'presentationOnly': true,
            },
          );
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
          scenario: 'shared-multiple-recipient-response',
          viewport: viewport,
          primaryControls: const ['Done'],
          evidence: const {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'recipientCount': 8,
            'qrIllustration': 'frozen public ordinary response raster; not a generated multi-recipient response',
          },
        );
        await _closeController(tester, value.controller);
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'review countdown appears at 60 seconds and keeps the original expiry',
    (tester) async {
      var now = Duration.zero;
      final value = rig(now: () => now);
      await _reachReview(tester, value);
      final boundReview = value.controller.review;
      for (final (elapsed, label) in <(int, String?)>[
        (239, null),
        (240, 'Review closes in 1:00'),
        (241, 'Review closes in 0:59'),
      ]) {
        now = Duration(seconds: elapsed);
        await tester.pump(const Duration(seconds: 1));
        if (label == null) {
          expect(find.textContaining('Review closes in'), findsNothing);
          expect(
            find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
            findsNothing,
          );
        } else {
          expect(find.text(label), findsOneWidget);
          expect(
            find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
            elapsed == 240 ? findsOneWidget : findsNothing,
          );
        }
        expect(value.controller.remaining.inSeconds, 300 - elapsed);
        expect(identical(value.controller.review, boundReview), isTrue);
        expect(
          value.calls.where((call) => call.method == 'finishSharedSpend'),
          isEmpty,
        );
      }
      now = const Duration(minutes: 5);
      await tester.pump(const Duration(minutes: 5));
      await _pumpFrames(tester, count: 8);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.message, SharedRequestController.expiredMessage);
      expect(find.textContaining('Review closes in'), findsNothing);
      expect(
        value.calls.where((call) => call.method == 'finishSharedSpend'),
        isEmpty,
      );
    },
  );

  testWidgets(
    'passcode cancellation restores the same review for a fresh slide',
    (tester) async {
      var now = Duration.zero;
      final value = rig(cancelFirstPasscode: true, now: () => now);
      await _reachReview(tester, value);
      final review = value.controller.review;

      now = const Duration(minutes: 4);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsOneWidget,
      );
      now += const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsNothing,
      );

      await _completeApprovalSlide(tester, pointer: 41);

      expect(value.controller.phase, RequestPhase.reviewing);
      expect(value.controller.review, same(review));
      expect(value.controller.canApprove, isTrue);
      expect(value.finishCalls, 1);
      expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsNothing,
      );

      await _completeApprovalSlide(tester, pointer: 42);

      expect(value.finishCalls, 2);
      expect(value.controller.phase, RequestPhase.responded);
      expect(value.controller.response, isNotNull);
      final closing = value.controller.close(terminal: true);
      await _pumpFrames(tester);
      await closing;
    },
  );

  testWidgets(
    'last-minute review announcement is not delayed until foreground',
    (tester) async {
      var now = Duration.zero;
      final value = rig(now: () => now);
      await _reachReview(tester, value);
      final binding = tester.binding;
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );

      now = const Duration(seconds: 239);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsNothing,
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      now = const Duration(seconds: 241);
      await tester.pump(const Duration(seconds: 2));
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsNothing,
      );

      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(value.controller.phase, RequestPhase.reviewing);
      expect(
        find.bySemanticsLabel(ScreenCopy.reviewOneMinuteAnnouncement),
        findsNothing,
      );
      await _closeController(tester, value.controller);
    },
  );

  testWidgets('only timed signed-response expiry sets the expiry disposition', (
    tester,
  ) async {
    var now = Duration.zero;
    final expired = rig(now: () => now)..responseLifetimeMs = 1000;
    await _reachReview(tester, expired);
    await expired.controller.approve();
    await _pumpFrames(tester);

    now = const Duration(seconds: 1);
    await tester.pump(const Duration(seconds: 1));
    await _pumpFrames(tester, count: 8);

    expect(expired.controller.phase, RequestPhase.idle);
    expect(expired.controller.signedResponseExpired, isTrue);
    expect(find.text('Signed response expired'), findsOneWidget);
    await expired.controller.start();
    expect(expired.controller.signedResponseExpired, isFalse);
    await expired.controller.close(terminal: true);

    final unavailable = rig(failResponseFrame: true);
    await _reachReview(tester, unavailable);
    await unavailable.controller.approve();
    await _pumpFrames(tester, count: 12);

    expect(unavailable.controller.phase, RequestPhase.idle);
    expect(unavailable.controller.signedResponseExpired, isFalse);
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
        find.text(
          'Check your wallet app before signing this transaction again.',
        ),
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
    await _reachReview(tester, value);
    expect(value.controller.phase, RequestPhase.reviewing);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.screenReview),
      findsOneWidget,
    );
    expect(find.text('Review migration'), findsOneWidget);
    expect(find.text('Review payment'), findsNothing);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('review-action-amount')))
          .label,
      'You move 142.22500001 TAZ\nFrom Account 0\n · Zcash testnet',
    );
    expect(find.text('Spending from'), findsNothing);
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.reviewFundingDetails),
      findsOneWidget,
    );
    expect(find.text('Funding'), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Migration complete in'), findsNothing);
    expect(find.textContaining('after broadcast'), findsNothing);
    final frozen = value.controller.review;

    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.reviewApprove));
    await value.flush();
    await _pumpFrames(tester);
    expect(value.controller.phase, RequestPhase.authorizing);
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
      'frameCount': 1,
      'lifetime': {'kind': 'timed', 'remainingMs': 300000},
    });
    await value.flush();
    await _pumpFrames(tester, count: 6);
    expect(value.controller.phase, RequestPhase.responded);
    expect(value.controller.review, same(frozen));
    expect(find.text('Scan response'), findsOneWidget);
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

  testWidgets('ordinary send opens the approved single details sheet', (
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
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.byType(ReviewActionAmount)),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.byType(ReviewValueBar)),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.text(ScreenCopy.accountLabel)),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.text(ScreenCopy.signingWith)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text(ScreenCopy.intentTotal)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text(ScreenCopy.backToYou)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is VaultChunkedValue &&
              widget.value == review.payments.single.address,
        ),
      ),
      findsOneWidget,
    );
    for (final identifier in [
      VaultSemanticIds.reviewOutputSummary(0),
      VaultSemanticIds.reviewOutputPool(0),
      VaultSemanticIds.reviewOutputAddress(0),
    ]) {
      expect(
        find.descendant(
          of: sheet,
          matching: find.bySemanticsIdentifier(identifier),
        ),
        findsOneWidget,
      );
    }
    expect(find.text(ScreenCopy.funding), findsOneWidget);
    expect(find.text(ScreenCopy.feeAndExpiry), findsOneWidget);
    expect(find.text(ScreenCopy.inputs), findsWidgets);
    expect(find.text(ScreenCopy.outputs), findsWidgets);
    expect(find.text(ScreenCopy.technicalDetails), findsOneWidget);
    expect(find.text(ScreenCopy.requestDigest), findsNothing);

    Text sectionHeading(Finder section, String label) => tester.widget<Text>(
      find.descendant(of: section, matching: find.text(label)).first,
    );

    final fundingSection = find.byKey(const ValueKey('single-send-funding'));
    final feeSection = find.byKey(const ValueKey('single-send-fee-expiry'));
    final outputsSection = find.byKey(const ValueKey('single-send-outputs'));
    final technicalSection = find.byKey(
      const ValueKey('single-send-technical'),
    );
    for (final (section, label) in [
      (fundingSection, ScreenCopy.funding),
      (feeSection, ScreenCopy.feeAndExpiry),
      (outputsSection, ScreenCopy.outputs),
      (technicalSection, ScreenCopy.technicalDetails),
    ]) {
      final style = sectionHeading(section, label).style!;
      expect(style.fontSize, 16);
      expect(style.fontWeight, FontWeight.w600);
      expect(style.letterSpacing, .2);
      expect(style.color, AppColors.lightHeading);
    }

    final feeLabel = tester.widget<Text>(
      find.descendant(
        of: feeSection,
        matching: find.text(ScreenCopy.networkFee),
      ),
    );
    expect(feeLabel.style!.fontSize, 16);
    expect(feeLabel.style!.fontWeight, FontWeight.w400);
    expect(feeLabel.style!.color, AppColors.lightSecondary);
    final feeValue = tester.widget<VaultAmountText>(
      find.descendant(
        of: find.byKey(const ValueKey('single-send-fee-0')),
        matching: find.byType(VaultAmountText),
      ),
    );
    expect(feeValue.style!.fontFamily, 'Geist Mono');
    expect(feeValue.style!.fontSize, 14);
    expect(feeValue.style!.fontWeight, FontWeight.w400);

    final netBalance = review.poolBalances.firstWhere(
      (balance) => balance.inputZat != 0 || balance.outputZat != 0,
    );
    final netRow = find.byKey(
      ValueKey('single-send-funding-${netBalance.pool.name}-net'),
    );
    final netLabel = tester.widget<Text>(
      find.descendant(of: netRow, matching: find.text(ScreenCopy.net)),
    );
    expect(netLabel.style!.fontSize, 16);
    expect(netLabel.style!.fontWeight, FontWeight.w500);
    expect(netLabel.style!.color, AppColors.lightHeading);
    expect(tester.getSize(netRow).height, greaterThanOrEqualTo(48));

    final feeRow = find.byKey(const ValueKey('single-send-fee-0'));
    final expiryRow = find.byKey(const ValueKey('single-send-fee-1'));
    final chainNote = find.descendant(
      of: feeSection,
      matching: find.text(ScreenCopy.offlineChainLimit),
    );
    expect(
      tester.getTopLeft(feeRow).dy,
      lessThan(tester.getTopLeft(expiryRow).dy),
    );
    expect(
      tester.getTopLeft(expiryRow).dy,
      lessThan(tester.getTopLeft(chainNote).dy),
    );
    final chainNoteStyle = tester.widget<Text>(chainNote).style!;
    expect(chainNoteStyle.fontSize, 16);
    expect(chainNoteStyle.height, 19 / 16);
    expect(chainNoteStyle.color, AppColors.lightSecondary);

    Finder dividedRows(Finder section) => find.descendant(
      of: section,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).border != null,
      ),
    );
    expect(dividedRows(feeSection), findsOneWidget);
    expect(
      dividedRows(outputsSection),
      findsNWidgets(review.payments.length + review.internalOutputs.length - 1),
    );
    final firstOutputRow = find.ancestor(
      of: find.byKey(const ValueKey('verified-value-output-detail-0')),
      matching: find.byWidgetPredicate(
        (widget) => widget is Container && widget.constraints?.minHeight == 48,
      ),
    );
    expect(firstOutputRow, findsOneWidget);
    expect(tester.getSize(firstOutputRow).height, greaterThanOrEqualTo(48));
    final outputBadge = find.descendant(
      of: outputsSection,
      matching: find.byType(ReviewInputAddressBadge),
    );
    expect(outputBadge, findsOneWidget);
    expect(
      tester.getSize(outputBadge).width,
      lessThan(tester.getSize(firstOutputRow).width),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    await _closeController(tester, value.controller);
    semantics.dispose();
  });

  for (final viewport in captureViewports) {
    testWidgets('vault2064 single-send details capture ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      await _captureVault2064SendDetails(
        tester,
        rig(captureOverlay: true),
        viewport,
      );
    }, skip: !_vault2064Capture);
  }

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
        find.text('Total'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Total'), findsOneWidget);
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
          final value = rig();
          await _reachReview(tester, value);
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
          final chunked = tester.widget<VaultChunkedValue>(
            find.descendant(
              of: recipient,
              matching: find.byType(VaultChunkedValue),
            ),
          );
          expect(chunked.value, address);
          expect(chunked.semanticsLabel, ScreenCopy.fullAddress(address));
          expect(find.text('Signing with'), findsNothing);
          expect(find.text('Network fee'), findsOneWidget);
          expect(find.text('Total'), findsOneWidget);
          expect(find.text('Spending from'), findsNothing);
          expect(find.text('Spending from (checked total)'), findsNothing);
          expect(find.text(' · Zcash testnet'), findsOneWidget);
          final scroll = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('shared-request-scroll')),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          if (viewport.textScale == 1) {
            expect(
              scroll.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: 'Single payment fits at 390x844',
            );
            expect(recipient.hitTestable(), findsOneWidget);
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
          'renderPath': 'SharedRequestScreen with real SharedRequestController and PlatformSharedSpendService',
          'fixture': 'test/fixtures/spend_v2_review.json',
          'nativeAuthenticationExecuted': false,
          'physicalDeviceTested': false,
          'capturePosition': 'initial viewport',
        },
      );
      await _closeController(tester, value.controller);
    });
  }

  for (final viewport in captureViewports.where(
    (value) =>
        const {'390-light', '390-dark', '320-200-light'}.contains(value.name),
  )) {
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

      expect(
        find.text(
          controllerMessageText(
            SharedRequestController.unsupportedAddressMessage,
          ),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('unsupported_address'), findsNothing);
      expect(find.text('Close request').hitTestable(), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(tester.takeException(), isNull);

      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'unsupported-address',
        viewport: viewport,
        primaryControls: const ['Close request'],
        evidence: {
          'renderPath': 'SharedRequestScreen with real SharedRequestController and PlatformSharedSpendService',
          'nativeAuthenticationExecuted': false,
          'physicalDeviceTested': false,
          'failureCode': 'unsupported_address',
          'failureCodeVisible': false,
          'nextAction': controllerMessageText(
            SharedRequestController.unsupportedAddressMessage,
          ),
        },
      );
      await _closeController(tester, value.controller);
    });
  }

  testWidgets('wrong-network dock keeps eight pixels between actions', (
    tester,
  ) async {
    final value = rig();
    await _mountScreen(tester, value, onOpenVaultSettings: () async {});
    await value.controller.close(
      message: SharedRequestController.wrongNetworkMessage,
    );
    await _pumpFrames(tester);
    final settingsButton = find.byWidgetPredicate(
      (w) =>
          w is VaultButton &&
          w.semanticsIdentifier == VaultSemanticIds.settingsEntry,
    );
    final closeButton = find.byWidgetPredicate(
      (w) =>
          w is VaultButton &&
          w.semanticsIdentifier == VaultSemanticIds.actionCloseRequest,
    );
    expect(
      tester.getRect(closeButton).top - tester.getRect(settingsButton).bottom,
      8,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'experimental refusal stays before review and opens Vault Settings',
    (tester) async {
      final value = rig();
      var settingsCalls = 0;
      await value.controller.start();
      await _mountScreen(
        tester,
        value,
        onOpenVaultSettings: () async {
          settingsCalls++;
          await value.closeFromScreen();
        },
      );
      await value.emit(
        _event(value.id!, 'error', {
          'code': 'one_time_address_verification_disabled',
        }),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);

      expect(find.text('Experimental feature is off'), findsOneWidget);
      expect(
        find.text(
          'Enable one-time address verification in Settings to use this request.',
        ),
        findsOneWidget,
      );
      expect(find.byType(SlideToApprove), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(find.text('Open Vault settings').hitTestable(), findsOneWidget);
      final settingsButton = find.byWidgetPredicate(
        (w) =>
            w is VaultButton &&
            w.semanticsIdentifier == VaultSemanticIds.settingsEntry,
      );
      final closeButton = find.byWidgetPredicate(
        (w) =>
            w is VaultButton &&
            w.semanticsIdentifier == VaultSemanticIds.actionCloseRequest,
      );
      expect(
        tester.getRect(closeButton).top - tester.getRect(settingsButton).bottom,
        8,
      );

      await tester.tap(find.text('Open Vault settings').hitTestable());
      await _pumpFrames(tester, count: 6);
      expect(settingsCalls, 1);
      expect(value.exitCompleted, isTrue);
    },
  );
  for (final viewport in captureViewports) {
    for (final scene in [
      'scan',
      'verifying',
      'refusal',
      'response',
      'preparing',
      'last-minute',
      'review',
      'review-last-minute',
    ]) {
      testWidgets('request design $scene ${viewport.name}', (tester) async {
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
        if (scene == 'last-minute') value.responseLifetimeMs = 59000;
        if (scene == 'review-last-minute') value.reviewLifetimeMs = 59000;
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
        ({ScrollPosition position, double offset})? timerScroll;
        if (scene == 'response' || scene == 'last-minute') {
          final matrix = find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          );
          for (var frame = 0; frame < 8 && matrix.evaluate().isEmpty; frame++) {
            await tester.pump(const Duration(milliseconds: 1));
          }
          expect(matrix, findsOneWidget);
          if (viewport.textScale > 1) {
            final position = (tester.state<ScrollableState>(
              find.byType(Scrollable).first,
            )).position;
            timerScroll = (position: position, offset: position.pixels);
            await tester.ensureVisible(
              find.byKey(const ValueKey('qr-time-left')),
            );
            await _pumpFrames(tester);
          }
        }
        if (scene == 'verifying') {
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.byKey(const ValueKey('shared-camera-preview')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('shared-scan-verifying-indicator')),
            findsOneWidget,
          );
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
              const Color(0xFF232828),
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
        if (scene == 'response' || scene == 'last-minute') {
          expect(find.textContaining('Closes in'), findsOneWidget);
          if (timerScroll case final saved?) {
            saved.position.jumpTo(saved.offset);
            await _pumpFrames(tester);
          }
        }
        if (scene == 'review') {
          expect(find.textContaining('Review closes in'), findsNothing);
        } else if (scene == 'review-last-minute') {
          expect(find.textContaining('Review closes in'), findsOneWidget);
        }
        if (viewport.textScale == 1) {
          for (final e in find.byType(Scrollable).evaluate()) {
            final scroll = (e as StatefulElement).state as ScrollableState;
            expect(
              scroll.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        if (scene == 'response' ||
            scene == 'preparing' ||
            scene == 'last-minute') {
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final scroll = tester.getRect(find.byType(Scrollable).first);
          expect(plate.top, greaterThanOrEqualTo(scroll.top));
          expect(plate.bottom, lessThanOrEqualTo(scroll.bottom));
        }
        if ((scene != 'scan' && scene != 'verifying') ||
            const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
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
              scene == 'response' ||
                      scene == 'preparing' ||
                      scene == 'last-minute'
                  ? 'Done'
                  : 'Cancel',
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
          if (viewport.textScale > 1 &&
              (scene == 'response' || scene == 'last-minute')) {
            await tester.ensureVisible(
              find.byKey(const ValueKey('qr-time-left')),
            );
            await _pumpFrames(tester);
            expect(find.textContaining('Closes in'), findsOneWidget);
            await captureDesignSurface(
              tester,
              boundaryKey: value.boundaryKey,
              scenario: 'request-design-$scene-timer-position',
              viewport: viewport,
              primaryControls: const ['Done'],
              evidence: const {
                'safeAreaTop': 47,
                'safeAreaBottom': 34,
                'nativeAuthenticationExecuted': false,
                'qrFixture': 'frozen public native-vault response-display; one static frame repeated for control geometry only',
                'currentPairingOrMultipartAcceptance': false,
                'capturePosition': 'large-text scroll position with the time-left pill visible; primary capture preserves QR plate geometry',
              },
            );
          }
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
