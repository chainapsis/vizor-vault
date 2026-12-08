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
  setUpAll(loadCaptureFonts);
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
}
