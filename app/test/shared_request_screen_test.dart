import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/controller_messages.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/lazy_qr_frame_player.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/linked_tex_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/transparent_operation_fixtures.dart';

const _channel = MethodChannel('com.chainapsis.seal/native');
const _codec = StandardMethodCodec();
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';

final _review = jsonDecode(
  File('test/fixtures/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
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

Map<String, dynamic> _binding([Map<String, dynamic>? source]) {
  final review = source ?? _review;
  return {
    'handle': _handle,
    'requestId': review['request_id'],
    'requestDigest': review['request_digest'],
    'accountCommitment': review['account_commitment'],
    'reviewHash': review['review_hash'],
    'effectHash': review['effect_hash'],
    'shieldedSighash': review['shielded_sighash'],
  };
}

Map<String, dynamic> _nativeMigrationReview([
  String scenario = 'migration-full-precision',
]) {
  Object? nativeValue(Object? value) {
    if (value is List && value.every((byte) => byte is int)) {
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
      } else if ('ZEC'.contains(text[index])) {
        currency.add((char: text[index], rect: rect));
      }
    }
  }
  expect(visible.toString(), contains('Slide to send'));
  expect(visible.toString(), contains('ZEC'));
  expect(currency.map((g) => g.char).join(), 'ZEC');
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
    this.cancelFirstAuthentication = false,
    this.failResponseFrame = false,
    this.responseFrameFailure,
    this.linkedTex = false,
    this.transparentPresentation,
    this.accountName = AccountDisplayName.defaultAccount0,
    Duration Function()? now,
    Map<String, dynamic>? nativeReview,
  }) : nativeReview = nativeReview ?? _review {
    messenger.setMockMethodCallHandler(_channel, _handleCall);
    controller = SharedRequestController(
      PlatformSharedSpendService(),
      waitForHiddenFrame: () async {
        hiddenFrames++;
        await hiddenFrameGate?.future;
      },
      camera: _AllowedCamera(),
      now: now,
    );
  }

  final Completer<Map<String, dynamic>>? finishReply;
  final Completer<void>? hiddenFrameGate;
  final bool cancelFirstAuthentication;
  final bool failResponseFrame;
  final Object? responseFrameFailure;
  final bool linkedTex;
  final String? transparentPresentation;
  final AccountDisplayName accountName;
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
  int exitCalls = 0;
  bool exitCompleted = false;
  List<Map<String, dynamic>>? captureFrames;
  int? responseLifetimeMs;
  int reviewLifetimeMs = 300000;
  int finishCalls = 0;

  Future<Map<String, dynamic>> _finish(String operationId) async {
    finishCalls++;
    if (cancelFirstAuthentication && finishCalls == 1) {
      throw PlatformException(code: 'vault_authentication_cancelled');
    }
    return finishReply?.future ??
        {
          'version': 1,
          'id': operationId,
          'phase': 'response',
          'displayId': _display,
          'frameCount': captureFrames?.length ?? 1,
          'lifetime': {
            'kind': 'timed',
            'remainingMs':
                responseLifetimeMs ??
                (linkedTex || transparentPresentation != null
                    ? 120000
                    : 300000),
          },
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
        'lifetime': {'kind': 'timed', 'remainingMs': 300000},
      },
      'acknowledgeSigningScanHidden' =>
        Completer<Map<String, dynamic>>().future,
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
        'modules':
            captureFrames?[arguments['index'] as int]['modules'] ??
            '1${List.filled(440, '0').join()}',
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
      'lifetime': {'kind': 'timed', 'remainingMs': 240000},
    }),
  );

  Future<void> scanReady() => emit(
    _event(id!, 'scanReady', {
      'handle': _handle,
      'lifetime': {'kind': 'timed', 'remainingMs': 300000},
    }),
  );

  Future<void> reviewReady() => emit(
    _event(id!, 'review', {
      ...(transparentPresentation != null
          ? transparentOperationReviewResult(
              presentation: transparentPresentation!,
              handle: _handle,
            )
          : linkedTex
          ? linkedTexReviewResult(handle: _handle)
          : {'binding': _binding(nativeReview), 'review': nativeReview}),
      'lifetime': {'kind': 'timed', 'remainingMs': reviewLifetimeMs},
    }),
  );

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
}) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: RepaintBoundary(
        key: rig.boundaryKey,
        child: SharedRequestScreen(
          controller: rig.controller,
          accountName: rig.accountName,
          onExit: rig.closeFromScreen,
          cameraBuilder: rig.camera.build,
          presentationService: rig.presentation,
          onOpenVaultSettings: onOpenVaultSettings,
        ),
      ),
    ),
  );
  await _pumpFrames(tester);
}

Future<void> _reachReview(WidgetTester tester, _ScreenRig rig) async {
  await rig.controller.start();
  await _mountScreen(tester, rig);
  await rig.scanReady();
  await rig.flush();
  await _pumpFrames(tester);
  await rig.reviewReady();
  await rig.flush();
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

Future<void> _dragReviewGutterUntilVisible(
  WidgetTester tester, {
  required Finder target,
  required String targetName,
  required ScrollController controller,
  required Rect cancelRect,
  required Rect slideRect,
}) async {
  final scroll = find.byKey(const ValueKey('shared-request-scroll'));
  for (var attempt = 0; attempt < 24; attempt++) {
    if (target.hitTestable().evaluate().length == 1) return;

    final viewport = tester.getRect(scroll);
    final before = controller.offset;
    final gesture = await tester.startGesture(
      Offset(viewport.right - 12, viewport.bottom - 96),
    );
    await gesture.moveBy(
      const Offset(0, -120),
      timeStamp: const Duration(milliseconds: 180),
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      controller.offset,
      greaterThan(before),
      reason: '$targetName did not advance after short gutter drag $attempt',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('review-cancel-request'))),
      cancelRect,
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('slide-to-approve-control'))),
      slideRect,
    );
    expect(
      find.byKey(const ValueKey('review-cancel-request')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('slide-to-approve-control')).hitTestable(),
      findsOneWidget,
    );
  }
  expect(
    target.hitTestable(),
    findsOneWidget,
    reason: '$targetName never entered the review viewport',
  );
}

Future<void> _captureRouteGuidance(
  WidgetTester tester,
  _ScreenRig rig,
  CaptureViewport viewport,
  String scenario,
) async {
  final route = find.byType(ReviewRoute);
  await tester.ensureVisible(route);
  await _pumpFrames(tester);
  final routeRect = tester.getRect(route);
  final bodyRect = tester.getRect(find.byType(Scrollable).first);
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
  expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
  await captureDesignSurface(
    tester,
    boundaryKey: rig.boundaryKey,
    scenario: scenario,
    viewport: viewport,
    primaryControls: [
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
      'Cancel request',
    ],
    evidence: const {
      'sourceAndDestinationFullyVisible': true,
      'routeFactsRemainWhole': true,
      'decisionDockReachable': true,
    },
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final rigs = <_ScreenRig>[];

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
    bool cancelFirstAuthentication = false,
    bool failResponseFrame = false,
    Object? responseFrameFailure,
    bool linkedTex = false,
    String? transparentPresentation,
    AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
    Map<String, dynamic>? nativeReview,
    Duration Function()? now,
  }) {
    final value = _ScreenRig(
      finishReply: finishReply,
      hiddenFrameGate: hiddenFrameGate,
      cancelFirstAuthentication: cancelFirstAuthentication,
      failResponseFrame: failResponseFrame,
      responseFrameFailure: responseFrameFailure,
      linkedTex: linkedTex,
      transparentPresentation: transparentPresentation,
      accountName: accountName,
      nativeReview: nativeReview,
      now: now,
    );
    rigs.add(value);
    return value;
  }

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
    expect(find.text('Approve internal move'), findsOneWidget);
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
    testWidgets(
      'polish3 linked TEX labels both transactions ${viewport.name}',
      (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final value = rig(linkedTex: true);
        await _reachReview(tester, value);
        expect(find.text('Transaction 1 of 2'), findsOneWidget);
        expect(find.text('Transaction 2 of 2'), findsOneWidget);
        expect(
          find.text(
            'This payment uses two linked transactions, signed together.',
          ),
          findsOneWidget,
        );
        expect(find.text('1 of 2'), findsNothing);
        final slide = tester.widget<SlideToApprove>(
          find.byType(SlideToApprove),
        );
        expect(slide.label, 'Slide to send 0.00075 ZEC');
        expect(slide.compactLabel, 'Slide to send 0.00075 ZEC');
        expect(
          find.bySemanticsLabel('Slide to send 0.00075 ZEC'),
          findsOneWidget,
        );
        _expectApprovalNumeralLines(tester, '0.00075');
        if (const bool.fromEnvironment('POLISH3_FLOW_CAPTURE')) {
          final scroll = tester
              .widget<SingleChildScrollView>(
                find.byKey(const ValueKey('shared-request-scroll')),
              )
              .controller!;
          var segment = 0;
          while (true) {
            await captureDesignSurface(
              tester,
              boundaryKey: value.boundaryKey,
              scenario: 'linked-tex-review-s${++segment}',
              viewport: viewport,
              devicePixelRatio: 3,
              primaryControls: [
                tester
                    .widget<SlideToApprove>(find.byType(SlideToApprove))
                    .label,
              ],
              evidence: {
                'flow': 'Linked TEX',
                'screen_id': 'linked-tex-review',
                'segment': segment,
                'scrollOffset': scroll.offset,
                'maxScrollExtent': scroll.position.maxScrollExtent,
                'renderPath': 'SharedRequestScreen production linked TEX review; public fixture',
                'nativeAdmissionOrAuthenticationExecuted': false,
              },
            );
            if (scroll.offset >= scroll.position.maxScrollExtent - .5) break;
            scroll.jumpTo(
              (scroll.offset + scroll.position.viewportDimension * .8).clamp(
                0,
                scroll.position.maxScrollExtent,
              ),
            );
            await tester.pump();
          }
        }
        expect(tester.takeException(), isNull);
        await _closeController(tester, value.controller);
      },
    );
  }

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
          expect(slide.label, 'Slide to send $exact ZEC');
          expect(slide.compactLabel, 'Slide to send $exact ZEC');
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
            find.bySemanticsLabel('Slide to send $exact ZEC'),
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
            'Send $exact ZEC',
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
            number == exact || number == '$exact ZEC',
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
      in <(ControllerMessage, String, IconData, String?)>[
        (
          SharedRequestController.expiredMessage,
          'Review expired',
          Icons.timer_off_outlined,
          null,
        ),
        (
          SharedRequestController.wrongNetworkMessage,
          'Wrong network',
          Icons.swap_horiz_rounded,
          null,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.cameraPermissionRequired,
          ),
          'Camera access needed',
          Icons.no_photography_outlined,
          null,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.requestVerificationRetry,
          ),
          "Couldn't verify this request",
          Icons.gpp_maybe_outlined,
          null,
        ),
        (
          const ControllerMessage(
            ControllerMessageCode.signedResponseUnavailable,
          ),
          'Signed response unavailable',
          Icons.qr_code_2_outlined,
          'Check your wallet app before signing again.',
        ),
        (
          SharedRequestController.cleanupMessage,
          'Restart Vizor Vault',
          Icons.restart_alt_rounded,
          controllerMessageText(SharedRequestController.cleanupMessage),
        ),
        (
          SharedRequestController.walletAccessMessage,
          'Wallet access unavailable',
          Icons.wallet_outlined,
          controllerMessageText(SharedRequestController.walletAccessMessage),
        ),
        (
          SharedRequestController.resourceLimitMessage,
          'Request exceeds supported limits',
          Icons.warning_amber_rounded,
          'Return to your wallet app to prepare a new request.',
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestClosed),
          'Request closed',
          Icons.close_rounded,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestStopped),
          'Request cancelled',
          Icons.close_rounded,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.requestNotApproved),
          'Request not approved',
          Icons.lock_outline,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingNotApproved),
          'Signing not approved',
          Icons.lock_outline,
          null,
        ),
        (
          const ControllerMessage(ControllerMessageCode.signingStopped),
          'Signing stopped',
          Icons.stop_circle_outlined,
          'Signing stopped. Scan a new request when you are ready.',
        ),
        (
          SharedRequestController.unsupportedAddressMessage,
          "This payment can't be signed here",
          Icons.block_outlined,
          controllerMessageText(
            SharedRequestController.unsupportedAddressMessage,
          ),
        ),
        (
          SharedRequestController.consensusBranchExpiryMessage,
          'Expiry height is too early',
          Icons.event_busy_outlined,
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
      expect(find.byIcon(icon), findsOneWidget);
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
    expect(find.byIcon(Icons.timer_off_outlined), findsOneWidget);
    expect(find.text('Could not open this request'), findsNothing);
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
        (source['inputs'] as List).first['value_zat'] = amount + 800000;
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
        expect(visible, '$expected ZEC');
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Slide to send $expected ZEC',
        );
        expect(find.bySemanticsLabel('Send $expected ZEC'), findsOneWidget);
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
          final full = tester.widget<HazeChunkedValue>(
            find.descendant(
              of: address,
              matching: find.byType(HazeChunkedValue),
            ),
          );
          expect(full.semanticsLabel, 'Full address, ${full.value}');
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
        } else {
          expect(find.text(label), findsOneWidget);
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
    'authentication cancellation restores the same review for a fresh slide',
    (tester) async {
      final value = rig(cancelFirstAuthentication: true);
      await _reachReview(tester, value);
      final review = value.controller.review;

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
      expect(find.text('Signed response unavailable'), findsOneWidget);
      expect(
        find.text(
          'Check your wallet app before signing this transaction again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.text('Response boundary: response frame'), findsNothing);
      expect(find.text('Failure code: busy'), findsNothing);
      expect(
        find.text('Signing phase: signing-response-frame-0'),
        findsNothing,
      );
      expect(find.text('Native status: 8'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await _pumpFrames(tester);

      expect(find.text('Response boundary: response frame'), findsOneWidget);
      expect(find.text('Failure code: busy'), findsOneWidget);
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
      'Move 142.22500001 ZEC',
    );
    expect(find.text('Spending from'), findsNothing);
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Spending from'), findsOneWidget);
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
      find.text('Approve migration'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await _pumpFrames(tester);
    expect(find.text('Approve migration'), findsOneWidget);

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
    expect(find.text('Step 2 of 2'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('142.22500001\u00a0ZEC'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await _pumpFrames(tester);
    expect(find.text('142.22500001\u00a0ZEC'), findsOneWidget);
    expect(find.text('0\u00a0ZEC'), findsNothing);
    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.text('Signed payment details'), findsNothing);
    expect(find.textContaining('actual confirmation'), findsNothing);
    expect(tester.takeException(), isNull);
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

      expect(find.text('Signed response unavailable'), findsOneWidget);
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.text('Signing phase: signing-round-finish'), findsNothing);
      expect(find.text('Native status: 8'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await _pumpFrames(tester);
      expect(find.text('Signing phase: signing-round-finish'), findsOneWidget);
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
    'response summarizes all retained outputs without a zero payment',
    (tester) async {
      final value = rig(
        nativeReview: _nativeMigrationReview('migration-multiple-outputs'),
      );
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);
      expect(find.text('Review internal move'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Total leaving Account\u00a00'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.reviewApprove),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);
      expect(value.controller.phase, RequestPhase.responded);
      await tester.scrollUntilVisible(
        find.text('0.00990000\u00a0ZEC'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('0.00990000\u00a0ZEC'), findsOneWidget);
      expect(find.text('This account'), findsOneWidget);
      expect(find.bySemanticsLabel('0 ZEC'), findsNothing);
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
          await tester.scrollUntilVisible(
            find.text('142.22500001\u00a0ZEC'),
            160,
            scrollable: find.byType(Scrollable).first,
          );
          await _pumpFrames(tester);
          expect(find.text('0\u00a0ZEC'), findsNothing);
          await captureDesignSurface(
            tester,
            boundaryKey: value.boundaryKey,
            scenario: 'shared-migration-response-summary',
            viewport: viewport,
            primaryControls: ['Done'],
            evidence: {'presentationOnly': true, 'exactTargetVisible': true},
          );
        }
        await _closeController(tester, value.controller);
      });
    }
  }

  testWidgets('linked TEX keeps the complete pair bound through response', (
    tester,
  ) async {
    final value = rig(
      linkedTex: true,
      accountName: AccountDisplayName.fromLocalInput('Main vault'),
    );
    final semantics = tester.ensureSemantics();
    await _reachReview(tester, value);

    expect(value.controller.phase, RequestPhase.reviewing);
    expect(find.text('Review payment'), findsOneWidget);
    expect(find.text('Transparent'), findsWidgets);
    expect(
      find.byKey(const ValueKey('verified-value-output-address-0')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.reviewOutputSummary(0)),
      findsOneWidget,
    );
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.reviewOutputAddress(0)),
      findsOneWidget,
    );
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.reviewTransactionDetails),
      findsOneWidget,
    );
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Not shown on your wallet app'), findsNothing);
    expect(find.text('Two linked transactions'), findsNothing);
    expect(find.text('1. Fund temporary address'), findsNothing);
    expect(find.text('2. Pay TEX recipient'), findsNothing);
    expect(find.text('Funding fee'), findsNothing);
    expect(find.text('Payment fee'), findsNothing);
    expect(find.text('Recipient receives'), findsNothing);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('review-action-amount')))
          .label,
      'Send 0.00075 ZEC',
    );
    await tester.scrollUntilVisible(
      find.text('Total leaving Main vault (Account\u00a00)'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.text('Total leaving Main vault (Account\u00a00)'),
      findsOneWidget,
    );
    expect(
      tester.widget<HazeScopeLine>(find.byType(HazeScopeLine).first).labels,
      ['Zcash testnet'],
    );
    expect(find.text('Signing with'), findsNothing);
    expect(
      tester
          .getSemantics(
            find.byWidgetPredicate(
              (w) =>
                  w is HazeChunkedValue &&
                  w.value == 'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00',
            ),
          )
          .label,
      'Full address, textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00',
    );
    expect(find.textContaining('linked digest'), findsNothing);
    expect(find.textContaining('review hash'), findsNothing);

    final frozen = value.controller.review;
    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.reviewApprove));
    await value.flush();
    await _pumpFrames(tester, count: 6);

    expect(value.controller.phase, RequestPhase.responded);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.screenResponse),
      findsOneWidget,
    );
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.screenReview),
      findsNothing,
    );
    expect(value.controller.review, same(frozen));
    expect(find.text('Step 2 of 2'), findsOneWidget);
    expect(find.text('0.00075000\u00a0ZEC'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.responseDone),
      findsOneWidget,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -800));
    await _pumpFrames(tester);
    expect(find.text('Transaction details'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _closeController(tester, value.controller);
    semantics.dispose();
  });

  for (final (presentation, title, recipientLabel) in [
    ('payment', 'Review payment', 'Includes public funds'),
    ('linked_payment', 'Review payment', 'Transparent'),
    ('shielding', 'Review shielding', 'Becomes private'),
  ]) {
    testWidgets(
      'transparent operation $presentation stays bound through response',
      (tester) async {
        final value = rig(transparentPresentation: presentation);
        final semantics = tester.ensureSemantics();
        await _reachReview(tester, value);

        expect(value.controller.phase, RequestPhase.reviewing);
        expect(
          value.controller.review,
          isA<SharedTransparentOperationReviewReady>(),
        );
        expect(find.text(title), findsOneWidget);
        expect(find.text(recipientLabel), findsOneWidget);
        expect(find.text('Network fee'), findsOneWidget);
        expect(find.text('Not shown on your wallet app'), findsNothing);
        expect(find.text('Transaction details'), findsOneWidget);
        if (presentation == 'shielding') {
          expect(find.text('Transparent'), findsOneWidget);
          expect(find.text('Becomes private'), findsOneWidget);
          expect(find.text('Public recipient'), findsNothing);
        } else if (presentation == 'linked_payment') {
          expect(find.text('Two linked transactions'), findsNothing);
          expect(find.text('Public recipient'), findsOneWidget);
        } else {
          expect(find.text('Send'), findsOneWidget);
          expect(find.text('Public recipient'), findsNothing);
        }

        final ready =
            value.controller.review! as SharedTransparentOperationReviewReady;
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await value.flush();
        await _pumpFrames(tester, count: 6);

        expect(value.controller.phase, RequestPhase.responded);
        expect(find.text('Step 2 of 2'), findsOneWidget);
        expect(
          find.text('0.00075000\u00a0ZEC'),
          presentation == 'shielding' ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('0.00099000\u00a0ZEC'),
          presentation == 'shielding' ? findsOneWidget : findsNothing,
        );
        expect(
          value.calls
              .where((call) => call.method == 'finishSharedSpend')
              .single
              .arguments,
          {
            'version': 1,
            'id': value.id,
            'binding': ready.binding.toChannelValue(),
          },
        );
        expect(tester.takeException(), isNull);
        await _closeController(tester, value.controller);
        semantics.dispose();
      },
    );
  }

  for (final viewport in captureViewports) {
    for (final presentation in ['payment', 'linked_payment', 'shielding']) {
      testWidgets('capture transparent $presentation at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final value = rig(transparentPresentation: presentation);
        final semantics = tester.ensureSemantics();
        await _reachReview(tester, value);
        if (presentation == 'shielding') {
          final tag = find.text('Transparent');
          await tester.ensureVisible(tag);
          await _pumpFrames(tester);
          final paragraph = tester.renderObject<RenderParagraph>(tag);
          expect(
            paragraph.getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 11),
            ),
            hasLength(1),
            reason: 'The verified source pool must be readable as one token',
          );
          final tagRect = tester.getRect(tag);
          final visibleBody = tester.getRect(find.byType(Scrollable).first);
          final dock = tester.getRect(find.byType(SlideToApprove));
          expect(tagRect.top, greaterThanOrEqualTo(visibleBody.top));
          expect(tagRect.bottom, lessThanOrEqualTo(visibleBody.bottom));
          expect(tagRect.bottom, lessThanOrEqualTo(dock.top));
          expect(tagRect.left, greaterThanOrEqualTo(visibleBody.left));
          expect(tagRect.right, lessThanOrEqualTo(visibleBody.right));
        }
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'shared-transparent-$presentation-review',
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: {
            'syntheticOnly': true,
            'nativeAdmissionEstablished': false,
            'presentation': presentation,
          },
        );
        if (presentation == 'shielding' && viewport.textScale > 1) {
          await _captureRouteGuidance(
            tester,
            value,
            viewport,
            'shared-transparent-shielding-route',
          );
        }
        await tester.scrollUntilVisible(
          find.text('Total leaving Account\u00a00'),
          320,
          scrollable: find.byType(Scrollable).first,
        );
        await _pumpFrames(tester);
        expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'shared-transparent-$presentation-decision',
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: const {'decisionDockReachable': true},
        );
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await value.flush();
        await _pumpFrames(tester, count: 6);
        expect(value.controller.phase, RequestPhase.responded);
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'shared-transparent-$presentation-response',
          viewport: viewport,
          primaryControls: const ['Done'],
          evidence: const {'completeOperationResponse': true},
        );
        await _closeController(tester, value.controller);
        semantics.dispose();
      });
    }
    testWidgets('capture linked TEX response at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final value = rig(linkedTex: true);
      final publicQr = jsonDecode(
        File('../fixtures/native-vault/response-display.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      value.captureFrames = [
        Map<String, dynamic>.from((publicQr['frames'] as List).single as Map),
      ];
      await _reachReview(tester, value);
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
        scenario: 'shared-linked-tex-response',
        viewport: viewport,
        primaryControls: const ['Done'],
        evidence: const {
          'presentationOnly': true,
          'nativeAdmissionEstablished': false,
          'twoTransactionsBound': true,
          'qrIllustration': 'frozen public ordinary response raster; not a generated linked response',
        },
      );
      await _closeController(tester, value.controller);
      semantics.dispose();
    });
    testWidgets('capture linked TEX review at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final value = rig(linkedTex: true);
      await _reachReview(tester, value);

      expect(
        Theme.of(tester.element(find.byType(SharedRequestScreen))).brightness,
        viewport.brightness,
      );
      expect(find.text('Review payment'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'shared-linked-tex-review-top',
        viewport: viewport,
        primaryControls: [
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Cancel request',
        ],
        evidence: const {
          'syntheticOnly': true,
          'nativeAdmissionEstablished': false,
          'twoTransactionsBound': true,
        },
      );

      final slide = find.byType(SlideToApprove);
      await tester.scrollUntilVisible(
        find.text('Total leaving Account\u00a00'),
        320,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpFrames(tester);
      expect(slide.hitTestable(), findsOneWidget);
      expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'shared-linked-tex-review-decision',
        viewport: viewport,
        primaryControls: [
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Cancel request',
        ],
        evidence: const {
          'syntheticOnly': true,
          'completeAddressReachable': true,
          'decisionDockReachable': true,
        },
      );
      await tester.scrollUntilVisible(
        find.text('Transaction details'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Funding fee'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpFrames(tester);
      expect(find.text('Funding fee'), findsOneWidget);
      expect(find.text('Payment fee'), findsOneWidget);
      expect(
        slide.hitTestable(),
        findsNothing,
        reason: 'Support sheet blocks approval until it is closed',
      );
      await captureDesignSurface(
        tester,
        boundaryKey: value.boundaryKey,
        scenario: 'shared-linked-tex-review-details',
        viewport: viewport,
        primaryControls: [
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          'Cancel request',
        ],
        evidence: const {
          'syntheticOnly': true,
          'supportDetailsExpanded': true,
          'individualFeesReachable': true,
        },
      );
      await _closeController(tester, value.controller);
    });
  }

  testWidgets(
    'scanner opens directly and estimated fragment counts never create review',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final value = rig();
      await value.controller.start();
      await _mountScreen(tester, value);

      expect(find.byType(SharedScanPresentation), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.screenRequestScan),
        findsOneWidget,
      );
      expect(find.text('Scan request'), findsOneWidget);
      expect(
        find.text('Scan the request shown in your wallet app.'),
        findsNothing,
      );
      expect(find.text('Cancel'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shared-camera-preview')),
        findsOneWidget,
      );
      expect(value.camera.handle, _handle);
      expect(find.text('Point your camera at the request'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0,
      );

      await value.progress(unique: 3, expected: 2);
      await _pumpFrames(tester);
      expect(find.text('Receiving request… 95% estimated'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .95,
      );
      expect(value.controller.phase, RequestPhase.scanning);
      expect(find.byType(ReviewApprovalDock), findsNothing);

      value.camera.result!({
        'ok': true,
        'review': _review,
        'binding': _binding(),
      });
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.scanning);
      expect(value.controller.review, isNull);
      expect(
        find.byKey(const ValueKey('shared-camera-preview')),
        findsOneWidget,
      );
      expect(find.byType(ReviewApprovalDock), findsNothing);
      expect(tester.takeException(), isNull);
      await _closeController(tester, value.controller);
    },
  );

  for (final testCase
      in <({String source, String support, ControllerMessage message})>[
        (
          source: 'camera_inactive',
          support: 'camera_inactive',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_invalid_frame',
          support: 'camera_invalid_frame',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_invalid_handle',
          support: 'camera_invalid_handle',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_native',
          support: 'camera_native',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_permission',
          support: 'camera_permission',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_resource_limit',
          support: 'camera_resource_limit',
          message: SharedRequestController.resourceLimitMessage,
        ),
        (
          source: 'camera_unavailable',
          support: 'camera_unavailable',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_start_failed',
          support: 'camera_unavailable',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
        (
          source: 'camera_result_invalid',
          support: 'invalid_camera_result',
          message: SharedRequestController.cameraUnavailableMessage,
        ),
      ]) {
    testWidgets(
      'selected camera failure retains bounded support code ${testCase.source}',
      (tester) async {
        final value = rig();
        await value.controller.start();
        await _mountScreen(tester, value);
        value.camera.result!({'ok': false, 'error': testCase.source});
        await value.flush();
        await _pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('shared-camera-preview')),
          findsNothing,
        );
        expect(find.byType(ReviewApprovalDock), findsNothing);
        expect(value.controller.message, testCase.message);
        expect(value.controller.responseFailureCode, testCase.support);
        if (testCase.source == 'camera_resource_limit') {
          expect(find.text('Request exceeds supported limits'), findsOneWidget);
          expect(
            find.text('Return to your wallet app to prepare a new request.'),
            findsOneWidget,
          );
          expect(
            find.text(controllerMessageText(value.controller.message!)),
            findsNothing,
          );
        } else {
          expect(
            find.text(controllerMessageText(value.controller.message!)),
            findsOneWidget,
          );
        }
        expect(find.text('Details for support'), findsOneWidget);
        expect(find.text('Failure code: ${testCase.support}'), findsNothing);
        await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
        await _pumpFrames(tester);
        expect(find.text('Failure code: ${testCase.support}'), findsOneWidget);
        expect(
          value.calls.where((call) => call.method == 'finishSharedSpend'),
          isEmpty,
        );
        expect(
          value.calls.where((call) => call.method == 'cancelSigningScan'),
          hasLength(1),
        );
        await _closeController(tester, value.controller);
      },
    );
  }

  for (final testCase in <({String name, Map<String, dynamic> result})>[
    (
      name: 'unknown code',
      result: {'ok': false, 'error': 'vendor_camera_payload'},
    ),
    (
      name: 'extra payload',
      result: {
        'ok': false,
        'error': 'camera_resource_limit',
        'detail': 'private camera data',
      },
    ),
  ]) {
    testWidgets(
      'selected camera ${testCase.name} retains only protocol failure',
      (tester) async {
        final value = rig();
        await value.controller.start();
        await _mountScreen(tester, value);
        value.camera.result!(testCase.result);
        await value.flush();
        await _pumpFrames(tester);

        expect(
          value.controller.message,
          SharedRequestController.cameraUnavailableMessage,
        );
        expect(value.controller.responseFailureCode, 'invalid_camera_result');
        expect(find.textContaining('vendor_camera_payload'), findsNothing);
        expect(find.textContaining('private camera data'), findsNothing);
        expect(find.text('Details for support'), findsOneWidget);
        expect(find.text('Failure code: invalid_camera_result'), findsNothing);
        await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
        await _pumpFrames(tester);
        expect(
          find.text('Failure code: invalid_camera_result'),
          findsOneWidget,
        );
        expect(
          value.calls.where((call) => call.method == 'finishSharedSpend'),
          isEmpty,
        );
        expect(
          value.calls.where((call) => call.method == 'cancelSigningScan'),
          hasLength(1),
        );
        await _closeController(tester, value.controller);
      },
    );
  }

  testWidgets(
    'scanReady hides the scanner before ACK and binds only the native review',
    (tester) async {
      final hidden = Completer<void>();
      final value = rig(hiddenFrameGate: hidden);
      await value.controller.start();
      await _mountScreen(tester, value);

      await value.scanReady();
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.verifying);
      expect(find.byKey(const ValueKey('shared-camera-preview')), findsNothing);
      expect(find.text('Checking this request…'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        1,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('system prompt'), findsNothing);
      expect(value.hiddenFrames, 1);
      expect(
        value.calls.where(
          (call) => call.method == 'acknowledgeSigningScanHidden',
        ),
        isEmpty,
      );

      hidden.complete();
      await value.flush();
      await value.reviewReady();
      await value.flush();
      await _pumpFrames(tester);

      expect(find.text('Review payment'), findsOneWidget);
      expect(find.byKey(const ValueKey('shared-bound-review')), findsOneWidget);
      expect(find.byType(ReviewApprovalDock), findsOneWidget);
      expect(find.byType(SlideToApprove), findsOneWidget);
      expect(
        value.calls.where(
          (call) => call.method == 'acknowledgeSigningScanHidden',
        ),
        hasLength(1),
      );
      for (final digest in _binding().values.cast<String>()) {
        expect(find.textContaining(digest), findsNothing);
      }
      for (final diagnostic in const [
        'request digest',
        'review hash',
        'effect hash',
        'shielded sighash',
        'native binding',
      ]) {
        expect(
          find.textContaining(diagnostic, findRichText: true),
          findsNothing,
        );
      }
      expect(tester.takeException(), isNull);
      await _closeController(tester, value.controller);
    },
  );

  testWidgets(
    'pending authorization keeps the frozen review and Done closes once',
    (tester) async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);
      final frozen = value.controller.review;

      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.reviewApprove),
      );
      await value.flush();
      await _pumpFrames(tester);
      expect(value.controller.phase, RequestPhase.authorizing);
      expect(value.controller.review, same(frozen));
      expect(find.byKey(const ValueKey('shared-bound-review')), findsOneWidget);
      expect(find.text('Done'), findsNothing);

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
      expect(find.text('Step 2 of 2'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(value.presentation.beginIds, [_display]);

      await tester.tap(vaultControl(VaultSemanticIds.responseDone));
      await value.flush();
      for (var frame = 0; frame < 20 && !value.exitCompleted; frame++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(value.exitCalls, 1);
      expect(value.exitCompleted, isTrue);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.response, isNull);
      expect(
        value.controller.message,
        SharedRequestController.unconfirmedResponseMessage,
      );
      expect(find.text('Signed response unavailable'), findsOneWidget);
      expect(
        value.calls.where((call) => call.method == 'cancelSigningScan'),
        hasLength(1),
      );
      expect(
        value.calls.where(
          (call) => call.method == 'acknowledgeSharedSpendHidden',
        ),
        hasLength(1),
      );
      expect(value.presentation.endIds, [_display]);
      expect(find.text('Done'), findsNothing);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets(
    'short review gutter drags reveal signer facts without moving the dock',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final value = rig();
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);

      final recipient =
          (_review['outputs'] as List<dynamic>)
                  .cast<Map<String, dynamic>>()
                  .singleWhere(
                    (output) => output['role'] == 'external_payment',
                  )['address']
              as String;
      final fullAddress = find.byKey(
        const ValueKey('verified-value-output-address-0'),
      );
      await tester.scrollUntilVisible(
        fullAddress,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester
            .getSemantics(
              find.descendant(
                of: fullAddress,
                matching: find.byType(HazeChunkedValue),
              ),
            )
            .label,
        'Full address, $recipient',
      );
      expect(fullAddress.hitTestable(), findsOneWidget);

      final scroll = find.byKey(const ValueKey('shared-request-scroll'));
      final controller = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!;
      final cancel = find.byKey(const ValueKey('review-cancel-request'));
      final slide = find.byKey(const ValueKey('slide-to-approve-control'));
      final cancelRect = tester.getRect(cancel);
      final slideRect = tester.getRect(slide);
      expect(find.text('Signing with'), findsNothing);

      for (final target in <(String, Finder)>[
        ('Back to you', find.text('Back to you')),
        ('Total leaving Account 0', find.text('Total leaving Account\u00a00')),
        ('Transaction details', find.text('Transaction details')),
      ]) {
        await _dragReviewGutterUntilVisible(
          tester,
          targetName: target.$1,
          target: target.$2,
          controller: controller,
          cancelRect: cancelRect,
          slideRect: slideRect,
        );
      }

      expect(controller.offset, greaterThan(0));
      expect(cancel.hitTestable(), findsOneWidget);
      expect(slide.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _closeController(tester, value.controller);
      semantics.dispose();
    },
  );

  testWidgets(
    'compact large text keeps controls and the QR quiet zone intact',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final value = rig();
      final semantics = tester.ensureSemantics();
      await _reachReview(tester, value);
      expect(
        tester.getSize(find.byKey(const ValueKey('review-cancel-request'))),
        const Size.square(48),
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('slide-to-approve-control')))
            .height,
        greaterThanOrEqualTo(80),
      );
      expect(tester.takeException(), isNull);

      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.reviewApprove),
      );
      await value.flush();
      await _pumpFrames(tester, count: 6);

      final qr = find.descendant(
        of: find.byType(LazyQrFramePlayer),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is QrMatrixPainter,
        ),
      );
      expect(
        tester
            .widget<LazyQrFramePlayer>(find.byType(LazyQrFramePlayer))
            .maximumFrameCount,
        12,
      );
      expect(
        tester
            .widget<LazyQrFramePlayer>(find.byType(LazyQrFramePlayer))
            .frameInterval,
        const Duration(milliseconds: 500),
      );
      expect(qr, findsOneWidget);
      final qrRect = tester.getRect(qr);
      expect(qrRect.width, greaterThan(0));
      expect(qrRect.width, closeTo(qrRect.height, 0.01));
      expect(qrRect.left, greaterThanOrEqualTo(0));
      expect(qrRect.right, lessThanOrEqualTo(320));
      expect(
        find.text('Scan this response with your wallet app.'),
        findsNothing,
      );
      expect(tester.getRect(find.text('Done')).overlaps(qrRect), isFalse);

      expect(find.text('Done').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        final boundary =
            value.boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        int red(double x, double y) =>
            bytes!.getUint8((y.floor() * image.width + x.floor()) * 4);
        final step = qrRect.width / 29;
        expect(red(qrRect.left + 1, qrRect.top + 1), 255);
        expect(red(qrRect.left + step * 4.5, qrRect.top + step * 4.5), 0);
        image.dispose();
      });
      await _closeController(tester, value.controller);
      semantics.dispose();
    },
  );

  for (final viewport in captureViewports) {
    for (final transparent in [false, true]) {
      testWidgets(
        'compact payment review ${transparent ? 'transparent' : 'ordinary'} ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          addTearDown(tester.view.resetPadding);
          final value = rig(
            transparentPresentation: transparent ? 'payment' : null,
          );
          await _reachReview(tester, value);
          final native = value.controller.review!;
          final address = switch (native) {
            SharedSpendReviewReady() =>
              native.review.review.payments.single.address,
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
            SharedTransparentOperationReviewReady() =>
              native.review.recipient!.address,
            _ => throw StateError('Expected a single payment'),
          };
          final recipient = find.byKey(
            const ValueKey('verified-value-output-address-0'),
          );
          final chunked = tester.widget<HazeChunkedValue>(
            find.descendant(
              of: recipient,
              matching: find.byType(HazeChunkedValue),
            ),
          );
          expect(chunked.value, address);
          expect(chunked.semanticsLabel, 'Full address, $address');
          expect(find.text('Signing with'), findsNothing);
          expect(find.text('Network fee'), findsOneWidget);
          expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
          expect(find.text('Spending from'), findsNothing);
          expect(find.text('Spending from (checked total)'), findsNothing);
          final scope = tester.widget<HazeScopeLine>(
            find.byType(HazeScopeLine).first,
          );
          expect(scope.labels, ['Zcash testnet']);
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
      expect(find.text('Open Vault Settings').hitTestable(), findsOneWidget);

      await tester.tap(find.text('Open Vault Settings').hitTestable());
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
        if (scene == 'verifying') {
          expect(
            find.byKey(const ValueKey('shared-camera-preview')),
            findsNothing,
          );
          expect(find.text('Checking this request…'), findsOneWidget);
        }
        if (scene == 'scan' || scene == 'verifying') {
          final camera = tester.getRect(
            find.byKey(const ValueKey('scan-viewport-square')),
          );
          final visible = tester.getRect(find.byType(Scrollable).first);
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
          expect(find.textContaining('QR closes in'), findsNothing);
        }
        if (scene == 'last-minute') {
          expect(find.textContaining('QR closes in'), findsOneWidget);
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
        await captureDesignSurface(
          tester,
          boundaryKey: value.boundaryKey,
          scenario: 'request-design-$scene',
          viewport: viewport,
          primaryControls: [
            if (scene.startsWith('review'))
              tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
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
                ? 'none; public synthetic review model'
                : 'frozen public native-vault response-display; one static frame repeated for control geometry only',
            'currentPairingOrMultipartAcceptance': false,
          },
        );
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
