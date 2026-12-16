import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/screens/recovery_input_screen.dart';
import 'package:vizor_vault/features/setup/widgets/recovery_word_stack.dart';

import 'recovery_input_screen_test.dart' as input;
import 'support/design_capture.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  testWidgets(
    'split restore keeps its empty editor and dock together above the keyboard',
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
      final (flow, native) = await input.restoreFlow();
      addTearDown(flow.dispose);
      final actor = input.InputActor();
      await input.mount(tester, flow, actor);
      await tester.pumpAndSettle();
      final field = find.byType(VaultSecretTextField);
      final original = tester.widget<VaultSecretTextField>(field);
      final dock = find.byKey(
        const ValueKey('vault.recovery.input.actionSlot'),
      );
      final back = find.bySemanticsIdentifier('vault.action.back');
      for (final inset in [0.0, 450.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pumpAndSettle();
        for (final target in [
          field,
          dock,
          back,
          find.text('Enter your secret passphrase'),
        ]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        expect(tester.getRect(dock).bottom, lessThanOrEqualTo(800 - inset));
        final editor = tester.widget<VaultSecretTextField>(field);
        expect(editor.controller, same(original.controller));
        expect(editor.controller.isEmpty, isTrue);
        expect(editor.focusNode!.hasFocus, isTrue);
        expect(field.hitTestable(), findsOneWidget);
        if (inset > 0) {
          final scroll = Scrollable.of(tester.element(field)).position;
          expect(scroll.maxScrollExtent, greaterThan(0));
          final fixed = tester.getRect(dock);
          await tester.drag(
            find.byType(SingleChildScrollView).first,
            const Offset(0, -100),
          );
          await tester.pumpAndSettle();
          expect(scroll.pixels, greaterThan(0));
          expect(tester.getRect(dock), fixed);
        }
      }
      expect(actor.begins, hasLength(1));
      expect(actor.submissions, 0);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(native.cancellations, 1);
      expect(actor.cancelled, hasLength(1));
    },
  );

  testWidgets('mini restore reserves the card, status and one action slot', (
    tester,
  ) async {
    const viewport = (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    configureCaptureViewport(tester, viewport, safeArea: true);
    tester.view.viewInsets = const FakeViewPadding(bottom: 291);
    addTearDown(tester.view.resetViewInsets);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/keyboard_toolbar'),
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.keplr.vizor.vault/keyboard_toolbar'),
        null,
      ),
    );
    final (flow, _) = await input.restoreFlow();
    final actor = input.InputActor();
    addTearDown(flow.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RecoveryInputScreen(
            flow: flow,
            frame: flow.publicFrame!,
            client: actor,
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> capture(String scene) async {
      if (!const bool.fromEnvironment('VAULT_RECOVERY_CAPTURE_BEFORE')) return;
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'before-$scene',
        viewport: viewport,
        primaryControls: const ['Continue'],
      );
    }

    await capture('empty');
    final initialCard = tester.getRect(find.byType(RecoveryWordStack));
    var editor = tester.widget<VaultSecretTextField>(
      find.byType(VaultSecretTextField),
    );
    editor.controller.replaceRecoveryPrefix('ab');
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(RecoveryWordStack)), initialCard);
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('vault.recovery.input.actionSlot')),
          )
          .height,
      54,
    );
    editor.controller.replaceRecoveryPrefix('zzzz');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: false);
    await tester.pump();
    editor.onSubmitted!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final shakingCard = tester.getRect(find.byType(RecoveryWordStack));
    expect(shakingCard.left, isNot(initialCard.left));
    expect(shakingCard.top, initialCard.top);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(RecoveryWordStack)), initialCard);
    expect(find.text('Choose a matching word or keep typing.'), findsOneWidget);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    editor.controller.replaceRecoveryPrefix('');
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[i]);
      field.onSubmitted!();
      await tester.pumpAndSettle();
    }
    await capture('few-words');
    final review = tester.getRect(
      find.byKey(const ValueKey('vault.recovery.input.viewEntered')),
    );
    final dock = tester.getRect(
      find.byKey(const ValueKey('vault.recovery.input.actionSlot')),
    );
    expect(review.bottom, lessThanOrEqualTo(dock.top - 4));
    await tester.tapAt(Offset(review.center.dx, review.bottom - 1));
    await tester.pumpAndSettle();
    expect(find.text('Entered words'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final previous = tester.getSize(
      find.byKey(const ValueKey('vault.recovery.input.previous')),
    );
    for (var i = 3; i < 24; i++) {
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[i]);
      field.onSubmitted!();
      await tester.pumpAndSettle();
    }
    // The old complete state contains no word paint. Never capture a new live
    // last-word card without the separate, explicitly concealed capture build.
    if (find
        .byKey(const ValueKey('vault.recovery.input.completedCard'))
        .evaluate()
        .isEmpty) {
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pumpAndSettle();
      await capture('word-24');
    }
    expect(previous, const Size(54, 54));
    expect(find.text('Previous word'), findsNothing);
    expect(find.byType(RecoveryWordStack), findsOneWidget);
    expect(find.bySemanticsLabel('Word 24 of 24'), findsOneWidget);
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('vault.recovery.input.actionSlot')),
          )
          .height,
      54,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('vault.recovery.input.status')))
          .height,
      24,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('vault.recovery.input.reviewRow')))
          .height,
      44,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('suggestions reach the screen edge and remain tappable there', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: '375-light',
      size: const Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    ), safeArea: true);
    tester.view.viewInsets = const FakeViewPadding(bottom: 291);
    addTearDown(tester.view.resetViewInsets);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/keyboard_toolbar'),
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.keplr.vizor.vault/keyboard_toolbar'),
        null,
      ),
    );
    final (flow, _) = await input.restoreFlow();
    addTearDown(flow.dispose);
    await input.mount(tester, flow, input.InputActor());
    await tester.pumpAndSettle();
    final editor = tester.widget<VaultSecretTextField>(
      find.byType(VaultSecretTextField),
    );
    editor.controller.replaceRecoveryPrefix('a');
    await tester.pumpAndSettle();
    final candidate = tester.getRect(
      find.bySemanticsLabel('Word suggestion 4'),
    );
    expect(candidate.left, lessThan(375));
    expect(candidate.right, greaterThan(351));
    await tester.tapAt(
      Offset((candidate.right - 1).clamp(352.0, 374.0), candidate.center.dy),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Word 2 of 24'), findsOneWidget);
    expect(editor.controller.length, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
