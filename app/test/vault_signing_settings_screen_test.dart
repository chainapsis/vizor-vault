import 'dart:async';
import 'dart:ui' as ui;
import 'dart:ui' show CheckedState;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/motion/reveal.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/settings/screens/vault_signing_settings_screen.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _pin = VaultSigningSettings(
  usesPassword: false,
  biometricName: 'Face ID',
  biometricEnabled: true,
  biometricAvailable: true,
  policy: VaultSigningPolicy.credential,
);
const _both = VaultSigningSettings(
  usesPassword: false,
  biometricName: 'Face ID',
  biometricEnabled: true,
  biometricAvailable: true,
  policy: VaultSigningPolicy.credentialThenBiometrics,
);

void main() {
  setUpAll(loadCaptureFonts);

  Future<(RetirementRig, GlobalKey)> mount(
    WidgetTester tester, {
    VaultSigningSettings settings = _pin,
    CaptureViewport? viewport,
    TextDirection direction = TextDirection.ltr,
    Future<VaultSigningSettings> Function()? read,
    TargetPlatform? platform,
    bool reduced = true,
  }) async {
    final view = viewport ?? remainingScreenViewports.first;
    configureCaptureViewport(tester, view, safeArea: true);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    rig.vault
      ..signingSettings = settings
      ..onReadSigningSettings = read;
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(view.brightness).copyWith(platform: platform),
          builder: (context, child) =>
              Directionality(textDirection: direction, child: child!),
          home: ProductShell(controller: rig.app),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (rig, boundary);
  }

  Future<void> open(WidgetTester tester) async {
    final row = vaultControl(VaultSemanticIds.settingsSigning);
    await Scrollable.ensureVisible(tester.element(row), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  bool checked(WidgetTester tester, String id) =>
      tester.widget<Semantics>(vaultControl(id)).properties.checked!;

  Future<void> chooseBoth(WidgetTester tester) async {
    final choice = vaultControl(VaultSemanticIds.settingsSigningBiometrics);
    await tester.ensureVisible(choice);
    await tester.pumpAndSettle();
    await tester.tap(choice);
    await tester.pump();
  }

  Finder bodyReveal() => find
      .descendant(
        of: find.byType(VaultSigningSettingsScreen),
        matching: find.byType(Reveal),
      )
      .first;

  double bodyOpacity(WidgetTester tester) => tester
      .widget<FadeTransition>(
        find
            .descendant(of: bodyReveal(), matching: find.byType(FadeTransition))
            .first,
      )
      .opacity
      .value;

  testWidgets(
    'split signing settings retain the pane through Unlock and Save',
    (tester) async {
      tester.view.displayFeatures = const [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(420, 0, 24, 800),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
      addTearDown(tester.view.resetDisplayFeatures);
      final (rig, _) = await mount(
        tester,
        viewport: const (
          name: 'fold',
          size: Size(864, 800),
          textScale: 1.0,
          brightness: Brightness.light,
        ),
        settings: const VaultSigningSettings(
          usesPassword: false,
          biometricName: 'Face ID',
          biometricEnabled: false,
          biometricAvailable: true,
          policy: VaultSigningPolicy.credential,
        ),
      );
      await open(tester);
      final save = vaultControl(VaultSemanticIds.settingsSigningSave);
      final link = vaultControl(VaultSemanticIds.settingsSigningUnlockMethod);
      final credential = vaultControl(
        VaultSemanticIds.settingsSigningCredential,
      );
      final both = vaultControl(VaultSemanticIds.settingsSigningBiometrics);
      for (final target in [
        find.byType(BackChevron),
        find.text('Ask before signing'),
        credential,
        both,
        link,
        save,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      final bounds = tester.getRect(save);
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.text('Unlock method'), findsOneWidget);
      rig.vault.signingSettings = _pin;
      await tester.tap(find.byType(BackChevron));
      await tester.pumpAndSettle();
      expect(tester.getRect(save), bounds);
      expect(link, findsNothing);
      final reply = Completer<VaultSigningConfigurationOutcome>();
      rig.vault.onConfigureSigningSettings = (_) => reply.future;
      await chooseBoth(tester);
      await tester.tap(save);
      await tester.pump();
      for (final target in [credential, both, save]) {
        expect(tester.widget<Semantics>(target).properties.enabled, isFalse);
      }
      await tester.tapAt(bounds.center);
      await tester.pump();
      expect(rig.vault.signingSettingsChanges, [
        VaultSigningPolicy.credentialThenBiometrics,
      ]);
      rig.app.onLifecycle(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
      expect(save, findsNothing);
      expect(credential, findsNothing);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      reply.complete(VaultSigningConfigurationOutcome.configured);
      await tester.pumpAndSettle();
      expect(tester.getRect(save), bounds);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(vaultControl(VaultSemanticIds.settingsSigning), findsOneWidget);
    },
  );

  testWidgets(
    'Save is enabled only when the selected signing policy differs from the applied policy',
    (tester) async {
      final (rig, _) = await mount(tester);
      rig.vault.onConfigureSigningSettings = (_) async {
        rig.vault.signingSettings = _both;
        return VaultSigningConfigurationOutcome.configured;
      };
      await open(tester);
      bool saveEnabled() => tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.settingsSigningSave))
          .properties
          .enabled!;
      expect(saveEnabled(), isFalse);
      await chooseBoth(tester);
      expect(saveEnabled(), isTrue);
      await tester.tap(
        vaultControl(VaultSemanticIds.settingsSigningCredential),
      );
      await tester.pump();
      expect(saveEnabled(), isFalse);
      await chooseBoth(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
      await tester.pumpAndSettle();
      expect(
        rig.vault.signingSettings.policy,
        VaultSigningPolicy.credentialThenBiometrics,
      );
      expect(saveEnabled(), isFalse);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'signing body enters once and stays visible after updates reduced=$reduced',
      (tester) async {
        final pending = Completer<VaultSigningSettings>();
        final viewport = (
          name: reduced ? '375-reduced' : '375-standard',
          size: const Size(375, 812),
          textScale: 1.0,
          brightness: Brightness.light,
        );
        final (rig, boundary) = await mount(
          tester,
          viewport: viewport,
          read: () => pending.future,
          reduced: reduced,
        );
        final row = vaultControl(VaultSemanticIds.settingsSigning);
        await Scrollable.ensureVisible(tester.element(row), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final entryOpacity = bodyOpacity(tester);
        final translation = tester
            .widget<Transform>(
              find
                  .descendant(
                    of: bodyReveal(),
                    matching: find.byType(Transform),
                  )
                  .first,
            )
            .transform
            .storage[13];

        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'signing-entry-090ms',
          viewport: viewport,
          primaryControls: const ['Save'],
        );
        expect(entryOpacity, reduced ? 1 : inExclusiveRange(0, 1));
        expect(translation, reduced ? 0 : greaterThan(0));
        await tester.pumpAndSettle();
        final body = tester.element(bodyReveal());
        expect(bodyOpacity(tester), 1);

        pending.complete(_pin);
        for (var frame = 0; frame < 10; frame++) {
          await tester.pump();
          if (vaultControl(VaultSemanticIds.settingsSigningBiometrics)
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        expect(
          vaultControl(VaultSemanticIds.settingsSigningBiometrics),
          findsOneWidget,
        );
        expect(tester.element(bodyReveal()), same(body));
        expect(
          bodyOpacity(tester),
          1,
          reason: 'Metadata does not replay entry.',
        );
        await chooseBoth(tester);
        expect(
          bodyOpacity(tester),
          1,
          reason: 'Draft changes do not replay entry.',
        );
        expect(rig.vault.signingSettingsChanges, isEmpty);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'signing-entry-settled',
          viewport: viewport,
          primaryControls: const ['Save'],
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('cached signing body enters with its choices', (tester) async {
    const viewport = (
      name: '375-cached',
      size: Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    final (_, boundary) = await mount(
      tester,
      viewport: viewport,
      reduced: false,
    );
    final row = vaultControl(VaultSemanticIds.settingsSigning);
    await Scrollable.ensureVisible(tester.element(row), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final opacity = bodyOpacity(tester);
    expect(
      vaultControl(VaultSemanticIds.settingsSigningCredential),
      findsOneWidget,
    );
    await captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: 'signing-entry-090ms',
      viewport: viewport,
      primaryControls: const ['Save'],
    );
    await tester.pumpAndSettle();
    await captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: 'signing-entry-settled',
      viewport: viewport,
      primaryControls: const ['Save'],
    );
    expect(opacity, inExclusiveRange(0, 1));
    expect(bodyOpacity(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signing body does not replay after Unlock method returns', (
    tester,
  ) async {
    const disabled = VaultSigningSettings(
      usesPassword: false,
      biometricName: 'Face ID',
      biometricEnabled: false,
      biometricAvailable: true,
      policy: VaultSigningPolicy.credential,
    );
    final (rig, _) = await mount(tester, settings: disabled);
    await open(tester);
    final body = tester.element(bodyReveal());
    final link = vaultControl(VaultSemanticIds.settingsSigningUnlockMethod);
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.text('Unlock method'), findsOneWidget);
    final reads = rig.vault.signingSettingsReads;
    await tester.tap(find.byType(BackChevron));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(tester.element(bodyReveal()), same(body));
    expect(bodyOpacity(tester), 1);
    await tester.pumpAndSettle();
    expect(rig.vault.signingSettingsReads, greaterThan(reads));
    expect(rig.vault.signingSettingsChanges, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${platform.name} signing settings keeps centered cover through readback ${brightness.name}',
        (tester) async {
          final view = (
            name: '${platform.name}-375-${brightness.name}',
            size: const Size(375, 812),
            textScale: 1.0,
            brightness: brightness,
          );
          final reply = Completer<VaultSigningConfigurationOutcome>();
          final readback = Completer<VaultSigningSettings>();
          var hold = false;
          final (rig, boundary) = await mount(
            tester,
            viewport: view,
            platform: platform,
            read: () => hold ? readback.future : Future.value(_pin),
          );
          rig.vault.onConfigureSigningSettings = (_) => reply.future;
          await open(tester);
          await chooseBoth(tester);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'signing-settings-origin',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public fixture only; no OS biometric prompt evidence',
            },
          );
          hold = true;
          await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.resumed);
          reply.complete(VaultSigningConfigurationOutcome.configured);
          await tester.pumpAndSettle();
          final cover = find.byType(WalletEntryPublicScreen);
          expect(cover, findsOneWidget);
          final mark = find.descendant(of: cover, matching: find.byType(Image));
          expect(tester.getSize(mark), const Size(88, 88));
          expect(tester.getRect(mark).center, tester.getRect(cover).center);
          expect(
            find.descendant(of: cover, matching: find.byType(Text)),
            findsNothing,
          );
          expect(
            vaultControl(VaultSemanticIds.settingsSigningSave),
            findsNothing,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'signing-settings-readback-cover',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public fixture held readback after synthetic inactivity; no OS prompt evidence',
            },
          );
          readback.complete(_both);
          await tester.pumpAndSettle();
          expect(find.byType(WalletEntryPublicScreen), findsNothing);
          expect(
            checked(tester, VaultSemanticIds.settingsSigningBiometrics),
            isTrue,
          );
        },
      );
    }
    final biometricName = platform == TargetPlatform.iOS
        ? 'Face ID'
        : 'Fingerprint';
    for (final usesPassword in [false, true]) {
      for (final enable in [false, true]) {
        testWidgets(
          '${platform.name} disabled signing choice opens Unlock method and returns ${enable ? 'enabled' : 'unchanged'} password=$usesPassword',
          (tester) async {
            final disabled = VaultSigningSettings(
              usesPassword: usesPassword,
              biometricName: biometricName,
              biometricEnabled: false,
              biometricAvailable: true,
              policy: VaultSigningPolicy.credential,
            );
            final (rig, _) = await mount(
              tester,
              settings: disabled,
              platform: platform,
            );
            rig.vault.unlockSettings = VaultUnlockSettings(
              usesPassword: usesPassword,
              biometricName: biometricName,
              biometricEnabled: false,
              biometricAvailable: true,
            );
            var enrollments = 0, credentialChanges = 0;
            rig.vault.onChangePasscode = (_) async {
              credentialChanges++;
              return PasscodeChangeOutcome.cancelled;
            };
            rig.vault.onConfigureBiometrics = () async {
              enrollments++;
              if (!enable) return;
              rig.vault.unlockSettings = VaultUnlockSettings(
                usesPassword: usesPassword,
                biometricName: biometricName,
                biometricEnabled: true,
                biometricAvailable: true,
              );
              rig.vault.signingSettings = VaultSigningSettings(
                usesPassword: usesPassword,
                biometricName: biometricName,
                biometricEnabled: true,
                biometricAvailable: true,
                policy: VaultSigningPolicy.credential,
              );
            };
            await open(tester);
            final link = vaultControl(
              VaultSemanticIds.settingsSigningUnlockMethod,
            );
            expect(link, findsOneWidget);
            expect(tester.widget<Semantics>(link).properties.enabled, isTrue);
            expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
            expect(
              find.text('$biometricName is off for this vault.'),
              findsOneWidget,
            );
            await tester.ensureVisible(link);
            await tester.pumpAndSettle();
            await tester.tap(link);
            await tester.pumpAndSettle();
            expect(find.text('Unlock method'), findsOneWidget);
            expect(enrollments, 0, reason: 'The link only navigates.');
            expect(credentialChanges, 0);
            expect(rig.vault.signingSettingsChanges, isEmpty);
            final biometric = vaultControl(VaultSemanticIds.settingsBiometrics);
            await tester.ensureVisible(biometric);
            await tester.tap(biometric);
            await tester.pumpAndSettle();
            expect(enrollments, 1);
            expect(credentialChanges, 0);
            final reads = rig.vault.signingSettingsReads;
            await tester.tap(find.byType(BackChevron));
            await tester.pumpAndSettle();
            expect(find.text('Ask before signing'), findsOneWidget);
            expect(rig.vault.signingSettingsReads, greaterThan(reads));
            expect(
              checked(tester, VaultSemanticIds.settingsSigningCredential),
              isTrue,
            );
            expect(
              checked(tester, VaultSemanticIds.settingsSigningBiometrics),
              isFalse,
            );
            expect(
              tester
                  .widget<Semantics>(
                    vaultControl(VaultSemanticIds.settingsSigningBiometrics),
                  )
                  .properties
                  .enabled,
              enable,
            );
            expect(link, enable ? findsNothing : findsOneWidget);
            expect(rig.vault.signingSettingsChanges, isEmpty);
            expect(
              enrollments,
              1,
              reason: 'Returning never replays the toggle.',
            );
            await tester.tap(find.byType(BackChevron));
            await tester.pumpAndSettle();
            expect(
              vaultControl(VaultSemanticIds.settingsSigning),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      '${platform.name} unchanged Save leaves the Unlock link available',
      (tester) async {
        final disabled = VaultSigningSettings(
          usesPassword: false,
          biometricName: biometricName,
          biometricEnabled: false,
          biometricAvailable: true,
          policy: VaultSigningPolicy.credential,
        );
        final (rig, _) = await mount(
          tester,
          settings: disabled,
          platform: platform,
        );
        await open(tester);
        expect(
          tester
              .widget<Semantics>(
                vaultControl(VaultSemanticIds.settingsSigningSave),
              )
              .properties
              .enabled,
          isFalse,
        );
        expect(rig.vault.signingSettingsChanges, isEmpty);
        final link = vaultControl(VaultSemanticIds.settingsSigningUnlockMethod);
        expect(tester.widget<Semantics>(link).properties.enabled, isTrue);
        await tester.ensureVisible(link);
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(find.text('Unlock method'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${platform.name} linked Unlock route retires with its wallet',
      (tester) async {
        final disabled = VaultSigningSettings(
          usesPassword: false,
          biometricName: biometricName,
          biometricEnabled: false,
          biometricAvailable: true,
          policy: VaultSigningPolicy.credential,
        );
        final (rig, _) = await mount(
          tester,
          settings: disabled,
          platform: platform,
        );
        await open(tester);
        final link = vaultControl(VaultSemanticIds.settingsSigningUnlockMethod);
        await tester.ensureVisible(link);
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(find.text('Unlock method'), findsOneWidget);
        final reads = rig.vault.signingSettingsReads;
        rig.walletSelections.retire(99);
        await tester.pumpAndSettle();
        expect(
          vaultControl(VaultSemanticIds.settingsSigningUnlockMethod),
          findsNothing,
        );
        expect(
          vaultControl(VaultSemanticIds.settingsSigningSave),
          findsNothing,
        );
        expect(rig.vault.signingSettingsReads, reads);
        expect(rig.vault.signingSettingsChanges, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final brightness in Brightness.values) {
    testWidgets('signing Unlock link wraps at 320pt 200% ${brightness.name}', (
      tester,
    ) async {
      const disabled = VaultSigningSettings(
        usesPassword: false,
        biometricName: 'Face ID',
        biometricEnabled: false,
        biometricAvailable: true,
        policy: VaultSigningPolicy.credential,
      );
      final viewport = (
        name: '320-200-${brightness.name}',
        size: const Size(320, 740),
        textScale: 2.0,
        brightness: brightness,
      );
      final (_, boundary) = await mount(
        tester,
        settings: disabled,
        viewport: viewport,
      );
      await open(tester);
      final link = vaultControl(VaultSemanticIds.settingsSigningUnlockMethod);
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      expect(link.hitTestable(), findsOneWidget);
      final text = tester.widget<Text>(find.text('Turn on in Unlock method'));
      expect(text.maxLines, isNull);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(tester.getSize(link).width, lessThanOrEqualTo(272));
      expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'signing-unlock-link',
        viewport: viewport,
        primaryControls: const ['Save'],
      );
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.text('Unlock method'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final settings in [
    _pin,
    _both,
    const VaultSigningSettings(
      usesPassword: false,
      biometricName: 'Face ID',
      biometricEnabled: false,
      biometricAvailable: true,
      policy: VaultSigningPolicy.credential,
    ),
    const VaultSigningSettings(
      usesPassword: true,
      biometricName: 'Fingerprint',
      biometricEnabled: true,
      biometricAvailable: true,
      policy: VaultSigningPolicy.credentialThenBiometrics,
    ),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in TextDirection.values) {
        for (final brightness in Brightness.values) {
          final viewport = (
            name:
                '375-${scale == 1 ? '100' : '200'}-${direction.name}-${brightness.name}',
            size: const Size(375, 812),
            textScale: scale,
            brightness: brightness,
          );
          testWidgets(
            'signing settings ${settings.policyLabel} ${settings.biometricEnabled} ${viewport.name}',
            (tester) async {
              final (rig, boundary) = await mount(
                tester,
                settings: settings,
                viewport: viewport,
                direction: direction,
              );
              final row = vaultControl(VaultSemanticIds.settingsSigning);
              await Scrollable.ensureVisible(
                tester.element(row),
                alignment: .5,
              );
              await tester.pumpAndSettle();
              final value = find.descendant(
                of: row,
                matching: find.text(settings.policyLabel),
              );
              expect(value, findsOneWidget);
              expect(
                find.descendant(
                  of: row,
                  matching: find.text('Ask before signing'),
                ),
                findsOneWidget,
              );
              if (settings == _both &&
                  scale == 1 &&
                  direction == TextDirection.ltr) {
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: 'signing-settings-saved-both',
                  viewport: viewport,
                  primaryControls: const ['Ask before signing'],
                );
              }
              await tester.tap(row);
              await tester.pumpAndSettle();
              final first = vaultControl(
                VaultSemanticIds.settingsSigningCredential,
              );
              final second = vaultControl(
                VaultSemanticIds.settingsSigningBiometrics,
              );
              expect(first, findsOneWidget);
              expect(second, findsOneWidget);
              expect(
                checked(tester, VaultSemanticIds.settingsSigningCredential),
                settings.policy == VaultSigningPolicy.credential,
              );
              expect(
                checked(tester, VaultSemanticIds.settingsSigningBiometrics),
                settings.policy == VaultSigningPolicy.credentialThenBiometrics,
              );
              expect(tester.getSize(first).width, closeTo(327, .01));
              expect(tester.getSize(first).height, greaterThanOrEqualTo(100));
              expect(tester.getSize(second).height, greaterThanOrEqualTo(100));
              final save = vaultControl(VaultSemanticIds.settingsSigningSave);
              expect(save.hitTestable(), findsOneWidget);
              expect(tester.getSize(save).height, greaterThanOrEqualTo(54));
              if (!settings.biometricEnabled) {
                expect(
                  tester.widget<Semantics>(second).properties.enabled,
                  isFalse,
                );
                final reason = find.text(
                  '${settings.biometricName} is off for this vault.',
                );
                await tester.ensureVisible(reason);
                await tester.pumpAndSettle();
                expect(reason.hitTestable(), findsOneWidget);
                expect(
                  find.ancestor(
                    of: reason,
                    matching: find.byWidgetPredicate(
                      (widget) => widget is Opacity && widget.opacity < 1,
                    ),
                  ),
                  findsNothing,
                );
                expect(
                  tester.widget<Text>(reason).style!.color,
                  tester.element(reason).colors.inkSecondary,
                );
              }
              if (scale == 1 &&
                  direction == TextDirection.ltr &&
                  settings != _both &&
                  !settings.usesPassword) {
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: settings.biometricEnabled
                      ? 'signing-settings-on'
                      : 'signing-settings-off',
                  viewport: viewport,
                  primaryControls: const ['Save'],
                );
              }
              expect(rig.vault.signingSettingsChanges, isEmpty);
              expect(tester.takeException(), isNull);
            },
          );
        }
      }
    }
  }

  testWidgets('Settings reloads the confirmed policy on signing page return', (
    tester,
  ) async {
    final pending = Completer<VaultSigningSettings>();
    final (rig, _) = await mount(tester, read: () => pending.future);
    final row = vaultControl(VaultSemanticIds.settingsSigning);
    Finder summary(String label) =>
        find.descendant(of: row, matching: find.text(label));
    expect(summary(ShellCopy.loading), findsOneWidget);
    pending.complete(_pin);
    await tester.pumpAndSettle();
    expect(summary('PIN'), findsOneWidget);
    await open(tester);
    rig.vault.onReadSigningSettings = () async => _both;
    await tester.tap(find.byType(BackChevron));
    await tester.pumpAndSettle();
    expect(summary('PIN, then Face ID'), findsOneWidget);
    expect(rig.vault.signingSettingsChanges, isEmpty);
  });

  testWidgets('draft choice never authenticates or changes the saved summary', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final (rig, _) = await mount(tester);
      await open(tester);
      expect(
        tester
            .getSemantics(
              vaultControl(VaultSemanticIds.settingsSigningCredential),
            )
            .getSemanticsData()
            .flagsCollection
            .isInMutuallyExclusiveGroup,
        isTrue,
      );
      await chooseBoth(tester);
      expect(
        checked(tester, VaultSemanticIds.settingsSigningBiometrics),
        isTrue,
      );
      expect(rig.vault.signingSettingsChanges, isEmpty);
      expect(rig.vault.signingSettings.policy, VaultSigningPolicy.credential);
      expect(
        tester
            .getSemantics(
              vaultControl(VaultSemanticIds.settingsSigningBiometrics),
            )
            .getSemanticsData()
            .flagsCollection
            .isChecked,
        CheckedState.isTrue,
      );
      await tester.tap(find.byType(BackChevron));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: vaultControl(VaultSemanticIds.settingsSigning),
          matching: find.text('PIN'),
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
  });

  for (final cancelled in [false, true]) {
    testWidgets(
      'Save ${cancelled ? 'cancelled' : 'configured'} uses native readback',
      (tester) async {
        final (rig, _) = await mount(tester);
        final pending = Completer<VaultSigningConfigurationOutcome>();
        rig.vault.onConfigureSigningSettings = (_) => pending.future;
        await open(tester);
        await chooseBoth(tester);
        final save = vaultControl(VaultSemanticIds.settingsSigningSave);
        await tester.tap(save);
        await tester.pump();
        expect(rig.vault.signingSettingsChanges, [
          VaultSigningPolicy.credentialThenBiometrics,
        ]);
        expect(tester.widget<Semantics>(save).properties.enabled, isFalse);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byType(VaultSigningSettingsScreen), findsOneWidget);
        await tester.tapAt(tester.getCenter(save));
        expect(rig.vault.signingSettingsChanges, hasLength(1));
        if (!cancelled) rig.vault.signingSettings = _both;
        pending.complete(
          cancelled
              ? VaultSigningConfigurationOutcome.cancelled
              : VaultSigningConfigurationOutcome.configured,
        );
        await tester.pumpAndSettle();
        expect(
          checked(tester, VaultSemanticIds.settingsSigningBiometrics),
          !cancelled,
        );
        await tester.tap(find.byType(BackChevron));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: vaultControl(VaultSemanticIds.settingsSigning),
            matching: find.text(cancelled ? 'PIN' : 'PIN, then Face ID'),
          ),
          findsOneWidget,
        );
      },
    );
  }

  for (final failed in [false, true]) {
    testWidgets(
      'native Save ${failed ? 'failure' : 'success'} after lifecycle return settles Settings',
      (tester) async {
        final (rig, _) = await mount(tester);
        final epoch = rig.app.walletPresentationEpoch;
        final pending = Completer<VaultSigningConfigurationOutcome>();
        rig.vault.onConfigureSigningSettings = (_) => pending.future;
        await open(tester);
        await chooseBoth(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
        await tester.pump();
        expect(rig.app.busy, isTrue);
        rig.app.onLifecycle(AppLifecycleState.inactive);
        await tester.pump();
        expect(rig.app.nativePresentationCovered, isTrue);
        expect(rig.app.walletPresentationEpoch, epoch);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pump();
        expect(rig.app.busy, isTrue);
        expect(rig.vault.signingSettingsChanges, hasLength(1));
        if (failed) {
          pending.completeError(const NativeFailure('vault_denied'));
        } else {
          rig.vault.signingSettings = _both;
          pending.complete(VaultSigningConfigurationOutcome.configured);
        }
        await tester.pumpAndSettle();
        expect(rig.app.busy, isFalse);
        expect(rig.app.nativePresentationCovered, isFalse);
        expect(rig.app.canManageWalletSecurity, isTrue);
        expect(rig.app.walletPresentationEpoch, epoch);
        expect(
          checked(tester, VaultSemanticIds.settingsSigningBiometrics),
          !failed,
        );
        final toast = find.byKey(const ValueKey('vault-toast-card'));
        if (failed) {
          expect(toast, findsOneWidget);
          expect(
            find.descendant(
              of: toast,
              matching: find.text(
                AppCopy.message(AppMessage.vaultSigningPolicyChangeFailed),
              ),
            ),
            findsOneWidget,
          );
        } else {
          expect(toast, findsNothing);
        }
        await tester.tap(find.byType(BackChevron));
        await tester.pumpAndSettle();
        final row = vaultControl(VaultSemanticIds.settingsSigning);
        expect(
          find.descendant(
            of: row,
            matching: find.text(failed ? 'PIN' : 'PIN, then Face ID'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row, matching: find.text(ShellCopy.loading)),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final failed in [false, true]) {
    for (final config in [
      (returnToRow: false, brightness: Brightness.light),
      (returnToRow: false, brightness: Brightness.dark),
      (returnToRow: true, brightness: Brightness.dark),
    ]) {
      final returnToRow = config.returnToRow;
      final viewport = (
        name: '393-${config.brightness.name}',
        size: const Size(393, 852),
        textScale: 1.0,
        brightness: config.brightness,
      );
      testWidgets(
        'inactive terminal Save ${failed ? 'failure' : 'success'} restores ${returnToRow ? 'Settings row' : 'child page'} on resume ${config.brightness.name}',
        (tester) async {
          final (rig, boundary) = await mount(tester, viewport: viewport);
          final pending = Completer<VaultSigningConfigurationOutcome>();
          rig.vault.onConfigureSigningSettings = (_) => pending.future;
          await open(tester);
          await chooseBoth(tester);
          final epoch = rig.app.walletPresentationEpoch;
          await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
          await tester.pump();
          rig.app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          expect(rig.app.nativePresentationCovered, isTrue);
          // Native has settled before the Dart foreground callback. No test
          // refresh/read/reopen is supplied to repair the result afterward.
          if (failed) {
            pending.completeError(const NativeFailure('vault_denied'));
          } else {
            rig.vault.signingSettings = _both;
            pending.complete(VaultSigningConfigurationOutcome.configured);
          }
          await tester.pumpAndSettle();
          expect(rig.app.nativePresentationCovered, isFalse);
          expect(rig.app.walletPresentationEpoch, epoch);
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(rig.app.busy, isFalse);
          expect(rig.app.canManageWalletSecurity, isTrue);
          expect(rig.vault.signingSettingsChanges, hasLength(1));
          expect(rig.app.walletPresentationEpoch, epoch);
          if (returnToRow) {
            await tester.tap(find.byType(BackChevron));
            await tester.pumpAndSettle();
            final row = vaultControl(VaultSemanticIds.settingsSigning);
            expect(
              find.descendant(
                of: row,
                matching: find.text(failed ? 'PIN' : 'PIN, then Face ID'),
              ),
              findsOneWidget,
            );
          } else {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario:
                  'signing-inactive-terminal-${failed ? 'failure' : 'success'}',
              viewport: viewport,
              primaryControls: const ['Ask before signing', 'Save'],
            );
            if (failed) {
              expect(
                find.byKey(const ValueKey('vault-toast-card')),
                findsOneWidget,
                reason:
                    'The existing terminal failure notice must survive transient inactivity; retry forms: ${vaultControl(VaultSemanticIds.settingsSigningRetry).evaluate().length}.',
              );
            }
            expect(
              vaultControl(VaultSemanticIds.settingsSigningBiometrics),
              findsOneWidget,
              reason:
                  'A settled native setting must be read after resume instead of leaving only the retry form; retry forms: ${vaultControl(VaultSemanticIds.settingsSigningRetry).evaluate().length}.',
            );
            expect(
              checked(tester, VaultSemanticIds.settingsSigningBiometrics),
              !failed,
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final wireCancelled in [false, true]) {
    testWidgets(
      'inactive terminal Save ${wireCancelled ? 'vault_cancelled' : 'enum cancelled'} restores quiet authoritative choices',
      (tester) async {
        final (rig, _) = await mount(tester);
        final pending = Completer<VaultSigningConfigurationOutcome>();
        rig.vault.onConfigureSigningSettings = (_) => pending.future;
        await open(tester);
        await chooseBoth(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
        await tester.pump();
        rig.app.onLifecycle(AppLifecycleState.inactive);
        await tester.pump();
        if (wireCancelled) {
          pending.completeError(const NativeFailure('vault_cancelled'));
        } else {
          pending.complete(VaultSigningConfigurationOutcome.cancelled);
        }
        await tester.pumpAndSettle();
        expect(rig.app.walletSecurityMessage, isNull);
        expect(rig.app.nativePresentationCovered, isFalse);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(rig.app.busy, isFalse);
        expect(
          checked(tester, VaultSemanticIds.settingsSigningCredential),
          isTrue,
        );
        expect(
          checked(tester, VaultSemanticIds.settingsSigningBiometrics),
          isFalse,
        );
        expect(
          vaultControl(VaultSemanticIds.settingsSigningRetry),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('vault-toast-card')), findsNothing);
        expect(rig.vault.signingSettingsChanges, [
          VaultSigningPolicy.credentialThenBiometrics,
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final retireWallet in [false, true]) {
    testWidgets(
      'inactive terminal Save deferred read is retired by ${retireWallet ? 'wallet replacement' : 'page disposal'}',
      (tester) async {
        final (rig, _) = await mount(tester);
        final pending = Completer<VaultSigningConfigurationOutcome>();
        rig.vault.onConfigureSigningSettings = (_) => pending.future;
        await open(tester);
        await chooseBoth(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
        await tester.pump();
        rig.app.onLifecycle(AppLifecycleState.inactive);
        await tester.pump();
        rig.vault.signingSettings = _both;
        pending.complete(VaultSigningConfigurationOutcome.configured);
        await tester.pumpAndSettle();
        final reads = rig.vault.signingSettingsReads;
        final epoch = rig.app.walletPresentationEpoch;
        if (retireWallet) {
          rig.walletSelections.retire(99);
          await tester.pumpAndSettle();
          expect(rig.app.walletPresentationEpoch, isNot(epoch));
        } else {
          await tester.pumpWidget(const SizedBox.shrink());
        }
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(rig.vault.signingSettingsReads, reads);
        expect(rig.vault.signingSettingsChanges, hasLength(1));
        expect(
          vaultControl(VaultSemanticIds.settingsSigningBiometrics),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final interrupted in [true, false]) {
    testWidgets(
      'deferred Save recovery read ${interrupted ? 'retries after second inactive return' : 'active failure stays retryable without a loop'}',
      (tester) async {
        final (rig, _) = await mount(tester);
        final pendingSave = Completer<VaultSigningConfigurationOutcome>();
        rig.vault.onConfigureSigningSettings = (_) => pendingSave.future;
        await open(tester);
        await chooseBoth(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
        await tester.pump();
        rig.app.onLifecycle(AppLifecycleState.inactive);
        await tester.pump();
        rig.vault.signingSettings = _both;
        pendingSave.complete(VaultSigningConfigurationOutcome.configured);
        await tester.pumpAndSettle();
        final epoch = rig.app.walletPresentationEpoch;
        final heldReads = <Completer<VaultSigningSettings>>[];
        // Hold every public read; parent/child listener ordering is not assumed.
        rig.vault.onReadSigningSettings = () {
          final read = Completer<VaultSigningSettings>();
          heldReads.add(read);
          return read.future;
        };
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(heldReads, isNotEmpty);
        if (interrupted) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          for (final read in heldReads) {
            read.complete(_both);
          }
          await tester.pumpAndSettle();
          // Only the next genuine resume may trigger another strict public read.
          rig.vault.onReadSigningSettings = () async => _both;
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.settingsSigningBiometrics),
            findsOneWidget,
            reason:
                'The same child must recover after its deferred read was interrupted twice; retry forms: ${vaultControl(VaultSemanticIds.settingsSigningRetry).evaluate().length}.',
          );
          expect(
            checked(tester, VaultSemanticIds.settingsSigningBiometrics),
            isTrue,
          );
          expect(
            vaultControl(VaultSemanticIds.settingsSigningRetry),
            findsNothing,
          );
        } else {
          for (final read in heldReads) {
            read.completeError(
              const NativeFailure('invalid_vault_signing_settings'),
            );
          }
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.settingsSigningRetry),
            findsOneWidget,
          );
          expect(
            vaultControl(VaultSemanticIds.settingsSigningBiometrics),
            findsNothing,
          );
          final reads = rig.vault.signingSettingsReads;
          await tester.pump(const Duration(seconds: 1));
          expect(rig.vault.signingSettingsReads, reads);
          expect(
            vaultControl(VaultSemanticIds.settingsSigningRetry),
            findsOneWidget,
          );
        }
        expect(rig.app.walletPresentationEpoch, epoch);
        expect(rig.app.busy, isFalse);
        expect(rig.vault.signingSettingsChanges, [
          VaultSigningPolicy.credentialThenBiometrics,
        ]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('denied Save preserves the authoritative selection', (
    tester,
  ) async {
    final (rig, _) = await mount(tester);
    rig.vault.onConfigureSigningSettings = (_) async =>
        throw const NativeFailure('vault_denied');
    await open(tester);
    await chooseBoth(tester);
    await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
    await tester.pumpAndSettle();
    expect(checked(tester, VaultSemanticIds.settingsSigningCredential), isTrue);
    expect(rig.vault.signingSettings.policy, VaultSigningPolicy.credential);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unreadable metadata has no invented choice and retries', (
    tester,
  ) async {
    var failed = true;
    await mount(
      tester,
      read: () async {
        if (failed) throw const NativeFailure('invalid_vault_signing_settings');
        return _both;
      },
    );
    await open(tester);
    expect(
      vaultControl(VaultSemanticIds.settingsSigningCredential),
      findsNothing,
    );
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.settingsSigningSave))
          .properties
          .enabled,
      isFalse,
    );
    failed = false;
    await tester.tap(vaultControl(VaultSemanticIds.settingsSigningRetry));
    await tester.pumpAndSettle();
    expect(checked(tester, VaultSemanticIds.settingsSigningBiometrics), isTrue);
  });

  testWidgets('initial read interrupted by inactivity retries on resume', (
    tester,
  ) async {
    final pending = Completer<VaultSigningSettings>();
    final (rig, _) = await mount(tester, read: () => pending.future);
    await open(tester);
    rig.app.onLifecycle(AppLifecycleState.inactive);
    await tester.pump();
    rig.vault.onReadSigningSettings = () async => _both;
    pending.completeError(const NativeFailure('vault_inactive'));
    await tester.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.settingsSigningRetry), findsNothing);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(checked(tester, VaultSemanticIds.settingsSigningBiometrics), isTrue);
  });

  testWidgets('pending native read has no default choice or Save authority', (
    tester,
  ) async {
    final pending = Completer<VaultSigningSettings>();
    await mount(tester, read: () => pending.future);
    await open(tester);
    expect(
      vaultControl(VaultSemanticIds.settingsSigningCredential),
      findsNothing,
    );
    expect(
      vaultControl(VaultSemanticIds.settingsSigningBiometrics),
      findsNothing,
    );
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.settingsSigningSave))
          .properties
          .enabled,
      isFalse,
    );
    pending.complete(_both);
    await tester.pumpAndSettle();
    expect(checked(tester, VaultSemanticIds.settingsSigningBiometrics), isTrue);
  });

  testWidgets('late initial read preserves a locally chosen draft', (
    tester,
  ) async {
    final (rig, _) = await mount(tester);
    final pending = Completer<VaultSigningSettings>();
    rig.vault.onReadSigningSettings = () => pending.future;
    await open(tester);
    await chooseBoth(tester);
    pending.complete(_pin);
    await tester.pumpAndSettle();
    expect(checked(tester, VaultSemanticIds.settingsSigningBiometrics), isTrue);
    expect(rig.vault.signingSettingsChanges, isEmpty);
  });

  testWidgets('retired wallet cannot publish late Save into Settings', (
    tester,
  ) async {
    final (rig, _) = await mount(tester);
    final pending = Completer<VaultSigningConfigurationOutcome>();
    rig.vault.onConfigureSigningSettings = (_) => pending.future;
    await open(tester);
    await chooseBoth(tester);
    await tester.tap(vaultControl(VaultSemanticIds.settingsSigningSave));
    await tester.pump();
    final reads = rig.vault.signingSettingsReads;
    rig.walletSelections.retire(1);
    await tester.pumpAndSettle();
    pending.complete(VaultSigningConfigurationOutcome.configured);
    await tester.pumpAndSettle();
    expect(rig.vault.signingSettingsReads, reads);
    expect(vaultControl(VaultSemanticIds.settingsSigning), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Unlock return refreshes the authoritative signing summary', (
    tester,
  ) async {
    final (rig, _) = await mount(tester, settings: _both);
    rig.vault.unlockSettings = const VaultUnlockSettings(
      usesPassword: false,
      biometricName: 'Face ID',
      biometricEnabled: true,
      biometricAvailable: true,
    );
    rig.vault.onConfigureBiometrics = () async {
      rig.vault.signingSettings = const VaultSigningSettings(
        usesPassword: false,
        biometricName: 'Face ID',
        biometricEnabled: false,
        biometricAvailable: true,
        policy: VaultSigningPolicy.credential,
      );
    };
    final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlock), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    final biometric = vaultControl(VaultSemanticIds.settingsBiometrics);
    await tester.ensureVisible(biometric);
    await tester.pumpAndSettle();
    await tester.tap(biometric);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackChevron));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: vaultControl(VaultSemanticIds.settingsSigning),
        matching: find.text('PIN'),
      ),
      findsOneWidget,
    );
    expect(rig.vault.signingSettingsChanges, isEmpty);
  });
}
