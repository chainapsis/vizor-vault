import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    testWidgets('unavailable entry authentication at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      vault.onInspect = () =>
          Future.error(const NativeFailure('vault_unavailable'));
      final app = AppController(signer, vaultService: vault);
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(viewport.brightness),
          home: RepaintBoundary(
            key: boundary,
            child: ProductShell(controller: app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("Can't unlock vault"), findsOneWidget);
      expect(find.text('Unlock vault').hitTestable(), findsOneWidget);
      expect(find.textContaining('Inspect'), findsNothing);
      expect(find.text('Remove wallet from this phone'), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'returning-vault-auth-unavailable',
        viewport: viewport,
        primaryControls: ['Unlock vault'],
        evidence: const {
          'fixture': 'synthetic native authentication unavailable',
          'nativeOSAuthenticationExecuted': false,
        },
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets(
      'returning iOS vault cancellation, retry and foreground navigation at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport);
        final signer = SealController(CustodyObservationNative());
        final vault = MemoryVaultService();
        vault.onInventory = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'unavailable',
          'inspectionCode': 'IOS-K03',
        });
        vault.onInspect = () async => throw const NativeFailure('vault_denied');
        final app = AppController(signer, vaultService: vault);
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: RepaintBoundary(
              key: boundary,
              child: ProductShell(controller: app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Vault locked'), findsOneWidget);
        expect(find.text('Unlock vault').hitTestable(), findsOneWidget);
        expect(find.text('Trouble unlocking?').hitTestable(), findsOneWidget);
        expect(find.text('Review recovery steps'), findsNothing);
        expect(find.text('Remove wallet from this phone'), findsNothing);
        expect(find.textContaining('Inspect'), findsNothing);
        expect(find.textContaining('Storage inspection code'), findsNothing);
        expect(vault.authenticatedInspections, 1);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'returning-vault-locked',
          viewport: viewport,
          primaryControls: ['Unlock vault'],
          evidence: const {
            'fixture': 'synthetic iOS metadata authentication requirement',
            'nativeOSAuthenticationExecuted': false,
          },
        );
        await tester.tap(find.text('Unlock vault'));
        await tester.pumpAndSettle();
        expect(find.text('Vault locked'), findsOneWidget);
        expect(find.text('Unlock vault').hitTestable(), findsOneWidget);
        expect(vault.authenticatedInspections, 2);
        expect(find.text('Sign a payment'), findsNothing);

        vault.onInspect = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
        });
        await tester.tap(find.text('Unlock vault'));
        await tester.pumpAndSettle();
        expect(find.text('Scan request').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Security'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Scan request').hitTestable(), findsOneWidget);
        expect(vault.authenticatedInspections, 3);
        expect(vault.inspections, 1);

        vault.onInspect = () async => throw const NativeFailure('vault_denied');
        app.onLifecycle(AppLifecycleState.paused);
        app.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.text('Vault locked'), findsOneWidget);
        expect(find.text('Scan request'), findsNothing);
        expect(vault.authenticatedInspections, 4);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
