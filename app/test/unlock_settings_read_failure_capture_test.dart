import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const baseline = bool.fromEnvironment('VAULT_CAPTURE_BASELINE');
  setUpAll(loadCaptureFonts);

  for (final viewport in captureViewports.take(2)) {
    testWidgets(
      'unlock metadata read failure remains actionable ${viewport.name}',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        configureCaptureViewport(tester, viewport, safeArea: true);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        rig.vault.onReadUnlockSettings = () async =>
            throw const NativeFailure('vault_unavailable');
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              debugShowCheckedModeBanner: false,
              home: ProductShell(controller: rig.app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.settingsUnlockMethod));
        await tester.pumpAndSettle();

        final biometrics = vaultControl(VaultSemanticIds.settingsBiometrics);
        expect(biometrics, findsOneWidget);
        boundary.currentContext!.findRenderObject()!.markNeedsPaint();
        await tester.pump();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'unlock-settings-read-failure',
          viewport: viewport,
          primaryControls: const ['Biometrics'],
          evidence: const {
            'fixture': 'public synthetic unlock metadata read failure',
          },
        );
        if (baseline) {
          expect(
            find.descendant(
              of: biometrics,
              matching: find.text('An extra check after your PIN or password.'),
            ),
            findsOneWidget,
          );
          expect(
            tester.widget<Semantics>(biometrics).properties.enabled,
            isFalse,
          );
          expect(
            tester.widget<Semantics>(biometrics).properties.toggled,
            isFalse,
          );
        } else {
          expect(
            find.descendant(
              of: biometrics,
              matching: find.text('Couldn’t load. Tap to retry.'),
            ),
            findsOneWidget,
          );
          expect(
            tester.widget<Semantics>(biometrics).properties.enabled,
            isTrue,
          );
          expect(
            tester.widget<Semantics>(biometrics).properties.toggled,
            isNull,
          );
        }
      },
    );
  }
}
