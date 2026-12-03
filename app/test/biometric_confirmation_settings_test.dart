import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/biometric_confirmation.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

BiometricConfirmation confirmation({
  bool enable = true,
  String name = 'Face ID',
  String character = 'b',
}) => BiometricConfirmation(
  id: List.filled(64, character).join(),
  enable: enable,
  biometricName: name,
);

VaultUnlockSettings settings(bool enabled, {String name = 'Face ID'}) =>
    VaultUnlockSettings(
      usesPassword: false,
      biometricName: name,
      biometricEnabled: enabled,
      biometricAvailable: true,
    );

void main() {
  setUpAll(loadCaptureFonts);

  Future<RetirementRig> opened() async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    return rig;
  }

  Future<GlobalKey> mount(
    WidgetTester tester,
    RetirementRig rig,
    CaptureViewport viewport,
  ) async {
    configureCaptureViewport(tester, viewport, safeArea: true);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: ProductShell(controller: rig.app),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlock), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    return boundary;
  }

  Future<void> toggle(WidgetTester tester) async {
    final row = vaultControl(VaultSemanticIds.settingsBiometrics);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  bool toggled(WidgetTester tester) => tester
      .widget<Semantics>(vaultControl(VaultSemanticIds.settingsBiometrics))
      .properties
      .toggled!;

  for (final enable in [true, false]) {
    for (final viewport in <CaptureViewport>[
      (
        name: '320-light',
        size: const Size(320, 740),
        textScale: 1,
        brightness: Brightness.light,
      ),
      ...captureViewports,
    ]) {
      testWidgets('Settings confirmation $enable ${viewport.name}', (
        tester,
      ) async {
        final rig = await opened();
        rig.vault.unlockSettings = settings(!enable);
        final request = confirmation(enable: enable);
        addTearDown(request.dispose);
        final authorized = Completer<void>();
        final configured = Completer<void>();
        bool? accepted;
        rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
          await authorized.future;
          accepted = await handler!(request);
          await configured.future;
          rig.vault.unlockSettings = settings(enable);
        };
        final boundary = await mount(tester, rig, viewport);
        await toggle(tester);
        expect(rig.app.busy, isTrue);
        expect(rig.app.nativePresentationCovered, isTrue);
        expect(find.text(request.title), findsNothing);
        authorized.complete();
        await tester.pumpAndSettle();
        expect(rig.app.nativePresentationCovered, isFalse);
        expect(find.text(request.title), findsOneWidget);
        expect(toggled(tester), !enable);
        expect(find.text('Change PIN'), findsOneWidget);
        expect(find.text('Extra security'), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'settings-face-id-${enable ? 'on' : 'off'}',
          viewport: viewport,
          primaryControls: [request.action, 'Cancel'],
          evidence: {
            'route': 'Settings > Unlock method',
            'nativeChoice': enable ? 'enable' : 'disable',
            'committedSwitch': !enable,
            'nativeAuthorization': 'admitted synthetic native callback',
          },
        );
        await tester.ensureVisible(find.text(request.action));
        await tester.tap(find.text(request.action));
        await tester.pumpAndSettle();
        expect(accepted, isTrue);
        expect(rig.app.nativePresentationCovered, isTrue);
        expect(toggled(tester), !enable);
        configured.complete();
        await tester.pumpAndSettle();
        expect(toggled(tester), enable);
        expect(rig.app.busy, isFalse);
        expect(rig.app.nativePresentationCovered, isFalse);
      });
    }
  }

  for (final enable in [true, false]) {
    testWidgets(
      'native Touch ID choice overrides stale Flutter switch $enable',
      (tester) async {
        final rig = await opened();
        // Native metadata changed since this page read its committed switch.
        rig.vault.unlockSettings = settings(enable, name: 'Touch ID');
        final request = confirmation(enable: enable, name: 'Touch ID');
        addTearDown(request.dispose);
        bool? accepted;
        rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
          accepted = await handler!(request);
          // Authoritative readback can retain the previous value.
        };
        final viewport = captureViewports.firstWhere(
          (v) => v.brightness == Brightness.light && v.textScale == 1,
        );
        final boundary = await mount(tester, rig, viewport);
        await toggle(tester);
        expect(find.text(request.title), findsOneWidget);
        expect(toggled(tester), enable);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'settings-touch-id-${enable ? 'on' : 'off'}',
          viewport: viewport,
          primaryControls: [request.action, 'Cancel'],
          evidence: {
            'route': 'Settings > Unlock method',
            'nativeChoice': enable ? 'enable' : 'disable',
            'staleCommittedSwitch': enable,
          },
        );
        await tester.tap(find.text(request.action));
        await tester.pumpAndSettle();
        expect(accepted, isTrue);
        expect(toggled(tester), enable);
      },
    );
  }

  test(
    'public confirmation keeps exact owner and blocks duplicate changes',
    () async {
      final rig = await opened();
      final request = confirmation();
      addTearDown(request.dispose);
      final answer = Completer<bool>();
      var calls = 0;
      rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
        calls++;
        await handler!(request);
      };
      final pending = rig.app.configureVaultBiometrics(
        confirm: (_) => answer.future,
      );
      expect(rig.app.busy, isTrue);
      expect(rig.app.nativePresentationCovered, isFalse);
      await rig.app.configureVaultBiometrics();
      expect(calls, 1);
      expect(await rig.app.readVaultUnlockSettings(), isNull);
      answer.complete(false);
      await pending;
      expect(request.isCurrent, isTrue);
      expect(rig.app.busy, isFalse);
    },
  );

  for (final retirement in ['background', 'native replacement']) {
    testWidgets('$retirement removes exact pending confirmation', (
      tester,
    ) async {
      final rig = await opened();
      rig.vault.unlockSettings = settings(false);
      final request = confirmation();
      addTearDown(request.dispose);
      bool? accepted;
      rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
        accepted = await handler!(request);
      };
      await mount(tester, rig, captureViewports.first);
      await toggle(tester);
      expect(find.text(request.title), findsOneWidget);
      if (retirement == 'background') {
        rig.app.onLifecycle(AppLifecycleState.paused);
      } else {
        rig.walletSelections.retire(1);
      }
      await tester.pumpAndSettle();
      expect(request.isCurrent, isFalse);
      expect(find.text(request.title), findsNothing);
      expect(accepted, isFalse);
    });
  }

  testWidgets('native terminal completion removes pending sheet', (
    tester,
  ) async {
    final rig = await opened();
    rig.vault.unlockSettings = settings(false);
    final request = confirmation();
    addTearDown(request.dispose);
    final nativeCompletion = Completer<void>();
    late Future<bool> publicUI;
    rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
      publicUI = handler!(request);
      await nativeCompletion.future;
    };
    await mount(tester, rig, captureViewports.first);
    await toggle(tester);
    expect(find.text(request.title), findsOneWidget);
    nativeCompletion.complete();
    await tester.pumpAndSettle();
    expect(await publicUI, isFalse);
    expect(request.isCurrent, isFalse);
    expect(find.text(request.title), findsNothing);
    expect(rig.app.busy, isFalse);
    expect(toggled(tester), isFalse);
  });

  test(
    'disposal invalidates pending public cue before late completion',
    () async {
      final rig = RetirementRig();
      var disposed = false;
      addTearDown(() async {
        if (!disposed) await rig.dispose();
      });
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      final request = confirmation();
      addTearDown(request.dispose);
      rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
        expect(await handler!(request), isFalse);
      };
      final pending = rig.app.configureVaultBiometrics(
        confirm: (request) => request.cancelled,
      );
      expect(request.isCurrent, isTrue);
      await rig.dispose();
      disposed = true;
      expect(request.isCurrent, isFalse);
      await pending;
    },
  );

  test(
    'late public UI cannot remove successor native or public cover',
    () async {
      final rig = await opened();
      final first = confirmation();
      final second = confirmation(character: 'c');
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final oldAnswer = Completer<bool>();
      late Future<bool> oldUI;
      rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
        oldUI = handler!(first);
      };
      await rig.app.configureVaultBiometrics(confirm: (_) => oldAnswer.future);
      expect(first.isCurrent, isFalse);
      final authorized = Completer<void>();
      final newAnswer = Completer<bool>();
      rig.vault.onConfigureBiometricsWithConfirmation = (handler) async {
        await authorized.future;
        await handler!(second);
      };
      final pending = rig.app.configureVaultBiometrics(
        confirm: (_) => newAnswer.future,
      );
      expect(rig.app.nativePresentationCovered, isTrue);
      authorized.complete();
      await settle();
      expect(rig.app.nativePresentationCovered, isFalse);
      oldAnswer.complete(true);
      await oldUI;
      expect(rig.app.busy, isTrue);
      expect(rig.app.nativePresentationCovered, isFalse);
      expect(second.isCurrent, isTrue);
      newAnswer.complete(false);
      await pending;
      expect(rig.app.busy, isFalse);
    },
  );
}
